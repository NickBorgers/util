# Collects read-only evidence for the model. Writes only to the evidence folder.
# Runs on Windows PowerShell 5.1. Keep this file ASCII: 5.1 misreads UTF-8 without a BOM.
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'evidence.ps1')
$out = Join-Path $PSScriptRoot 'evidence'
$full = Join-Path $out 'full'
New-Item -ItemType Directory -Force -Path $full | Out-Null
$index = New-Object System.Collections.Generic.List[string]
$all = @{}
$sigCache = @{}
$report = Join-Path $PSScriptRoot 'report.ps1'

function Section([string]$File, [string]$About, [scriptblock]$Body) {
    Write-Host "  $About"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $status = 'ok'
    # Fill the list as results arrive, so a failure halfway keeps what came before it.
    $items = New-Object System.Collections.Generic.List[object]
    try { & $Body 2>&1 | ForEach-Object { $items.Add($_) } }
    catch { $status = 'failed'; $items.Add($_) }
    $problems = @($items | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
    if ($problems.Count -and $status -eq 'ok') { $status = 'partial' }
    $lines = Render $items
    if (-not $lines.Count) { $lines = @('(nothing found)') }
    $all[$File] = $lines   # in memory only: the flag rules need the real text
    $lines = @($lines | ForEach-Object { Hide-Secrets $_ })
    $short = Compress-Evidence $File $lines
    [IO.File]::WriteAllLines((Join-Path $full $File), [string[]]$lines)
    [IO.File]::WriteAllLines((Join-Path $out $File), [string[]]$short)
    $note = if ($status -eq 'ok') { '' } else { " [$($status.ToUpper()): $($problems.Count) errors, so do not treat gaps as clean]" }
    $index.Add("$File - $About$note")
    $first = ($problems | Select-Object -First 3 | ForEach-Object { Hide-Secrets "$_" }) -join ' | '
    & $report "collect-$File" $status "$($clock.ElapsedMilliseconds) ms, $(($lines | Measure-Object Length -Sum).Sum) chars, $(($short | Measure-Object Length -Sum).Sum) filtered, $($problems.Count) errors. $first"
}

function Signer([string]$Path) {
    if (-not $Path) { return 'no path' }
    if (-not $sigCache.ContainsKey($Path)) {
        try {
            $s = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
            $name = if ($s.SignerCertificate) { $s.SignerCertificate.GetNameInfo('SimpleName', $false) } else { '-' }
            $kind = if ($s.Status -eq 'Valid' -and $s.SignerCertificate.Subject -match 'O=Microsoft Corporation') { 'Microsoft-signed' } else { $s.Status }
            $sigCache[$Path] = "${kind}: $name"
        } catch { $sigCache[$Path] = 'unreadable: -' }
    }
    $sigCache[$Path]
}

# The site a file was downloaded from. Only the host name, not the page.
function Origin([string]$Path) {
    $z = Get-Content -LiteralPath $Path -Stream Zone.Identifier -ErrorAction SilentlyContinue
    $u = $z | Where-Object { $_ -match '^HostUrl=https?://([^/]+)' } | Select-Object -First 1
    if ($u) { " | from $($u -replace '^HostUrl=https?://([^/]+).*', '$1')" }
}

function UserHives {
    Get-ChildItem Registry::HKEY_USERS | Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' }
}

# Every value of a registry key, one line each. A missing key is normal and prints nothing.
function Values([string]$Key, [string]$Label) {
    $k = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue
    if ($k) { foreach ($v in $k.GetValueNames()) { "$Label : $v = $($k.GetValue($v))" } }
}

function UserDirs { Get-ChildItem "$env:SystemDrive\Users" -Directory -Force | Where-Object { $_.Name -notin 'All Users', 'Default', 'Default User' } }

Write-Host 'Collecting evidence. This changes nothing and can take several minutes.'
# Ask Windows not to sleep until this script ends. It changes no setting. Closing the lid still sleeps.
try {
    $power = Add-Type -Name Power -Namespace PcTriage -PassThru -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
    if ($power::SetThreadExecutionState([uint32]2147483649) -eq 0) { throw 'Windows refused' }
} catch { Write-Host '  Could not keep the PC awake. Do not let it sleep.'; & $report 'keep-awake' 'failed' "$_" }

Section '01-system.txt' 'Windows version, updates, accounts and administrators' {
    Get-CimInstance Win32_OperatingSystem | Format-List Caption, Version, InstallDate, LastBootUpTime
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Format-List EditionID, DisplayVersion, CurrentBuild, UBR
    Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 10 | Format-Table HotFixID, InstalledOn
    Get-LocalUser | Format-Table Name, Enabled, LastLogon, PasswordLastSet, Description
    'Administrators:'; net localgroup (Get-LocalGroup -SID 'S-1-5-32-544').Name
}
Section '02-defender.txt' 'Defender state, exclusions and detection history' {
    Get-MpComputerStatus | Format-List AMRunningMode, AntivirusEnabled, RealTimeProtectionEnabled, IsTamperProtected, AntivirusSignatureLastUpdated, QuickScanEndTime, FullScanEndTime
    $pref = Get-MpPreference
    $pref | Format-List Disable*, PUAProtection, MAPSReporting
    # One line each: Format-List shows only the first four values of a list.
    foreach ($k in 'ExclusionPath', 'ExclusionProcess', 'ExclusionExtension') { $pref.$k | Where-Object { $_ } | ForEach-Object { "${k}: $_" } }
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' | Format-List SmartScreenEnabled
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' | Format-List EnableLUA, ConsentPromptBehaviorAdmin
    Get-MpThreat | Format-List ThreatName, IsActive, Resources
    Get-MpThreatDetection | Format-List InitialDetectionTime, ProcessName, Resources, ActionSuccess
    'Registered antivirus:'; Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct | Format-Table displayName, productState
}
Section '03-processes.txt' 'Running processes: start time, parent, signer, path and command line' {
    $procs = @{}; Get-CimInstance Win32_Process | ForEach-Object { $procs[[int]$_.ProcessId] = $_ }
    foreach ($p in ($procs.Values | Sort-Object ProcessId)) {
        $start = if ($p.CreationDate) { $p.CreationDate.ToString('s') } else { '-' }
        "[$($p.ProcessId)] $($p.Name) | start $start | parent $($procs[[int]$p.ParentProcessId].Name) [$($p.ParentProcessId)] | $(Signer $p.ExecutablePath) | $($p.ExecutablePath) | $($p.CommandLine)"
    }
}
Section '04-network.txt' 'Network connections and listeners with owning process' {
    $procs = @{}; Get-CimInstance Win32_Process | ForEach-Object { $procs[[int]$_.ProcessId] = $_ }
    Get-NetTCPConnection | Where-Object { $_.State -in 'Established', 'Listen', 'SynSent' } | Sort-Object State, OwningProcess | ForEach-Object {
        $p = $procs[[int]$_.OwningProcess]
        "$($_.State) $($_.LocalAddress):$($_.LocalPort) -> $($_.RemoteAddress):$($_.RemotePort) | $($p.Name) [$($_.OwningProcess)] | $($p.ExecutablePath)"
    }
}
Section '05-autoruns.txt' 'Everything that starts by itself, Microsoft-signed entries hidden (Sysinternals Autoruns)' {
    $exe = Get-ChildItem (Join-Path $PSScriptRoot 'sysinternals') -Filter 'autorunsc*.exe' | Select-Object -First 1
    if (-not $exe) { throw 'Autoruns is missing from the kit' }
    $sig = Get-AuthenticodeSignature -LiteralPath $exe.FullName
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw "Autoruns signature is not valid Microsoft: $($sig.Status)" }
    $raw = Join-Path $out 'autoruns.raw'
    $p = Start-Process $exe.FullName -ArgumentList '-accepteula', '-nobanner', '-a', '*', '-ct', '-h', '-s', '-m', '*' -RedirectStandardOutput $raw -NoNewWindow -PassThru
    if (-not $p.WaitForExit(600000)) { $p.Kill(); 'STOPPED AFTER 10 MINUTES: this list is incomplete' }
    # Autoruns writes UTF-16 when redirected. Check instead of assuming.
    $bytes = [IO.File]::ReadAllBytes($raw)
    $utf16 = $bytes.Length -gt 3 -and ($bytes[1] -eq 0 -or ($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE))
    $text = if ($utf16) { [Text.Encoding]::Unicode.GetString($bytes) } else { [Text.Encoding]::UTF8.GetString($bytes) }
    $text -split "`r?`n"
    Remove-Item -LiteralPath $raw
}
Section '06-tasks.txt' 'Scheduled tasks outside \Microsoft\, plus Microsoft-folder tasks that run a script host' {
    Get-ScheduledTask | ForEach-Object {
        $t = $_
        $run = ($t.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join ' ; '
        if ($t.TaskPath -notlike '\Microsoft\*' -or $run -match 'powershell|pwsh|cmd|mshta|script|rundll32|regsvr32|curl|https?:|\\Users\\|ProgramData|Temp') {
            "$($t.TaskPath)$($t.TaskName) | $($t.State) | as $($t.Principal.UserId) | created $($t.Date) by $($t.Author) | $run"
        }
    }
}
Section '07-services.txt' 'Services and drivers whose file is not signed by Microsoft' {
    foreach ($class in 'Win32_Service', 'Win32_SystemDriver') {
        Get-CimInstance $class | ForEach-Object {
            $path = $_.PathName -replace '^\\\?\?\\', '' -replace '^\\SystemRoot', $env:SystemRoot
            if ($path -match '^\s*"([^"]+)"' -or $path -match '^(.+?\.(exe|sys|dll))') { $file = $Matches[1] } else { $file = $path }
            $signer = Signer $file
            if ($signer -notmatch '^Microsoft-signed') { "$($_.Name) | $($_.State) | $($_.StartMode) | $signer | $($_.PathName)" }
        }
    }
    # svchost.exe is signed by Microsoft whatever DLL it loads, so check the DLL itself.
    Get-ChildItem HKLM:\SYSTEM\CurrentControlSet\Services | ForEach-Object {
        $dll = (Get-ItemProperty "$($_.PSPath)\Parameters" -Name ServiceDll -ErrorAction SilentlyContinue).ServiceDll
        if ($dll) { $signer = Signer $dll; if ($signer -notmatch '^Microsoft-signed') { "ServiceDll $($_.PSChildName) | $signer | $dll" } }
    }
}
Section '08-wmi.txt' 'WMI event subscriptions, a hidden way to start programs' {
    foreach ($c in '__EventFilter', '__EventConsumer', '__FilterToConsumerBinding') {
        Get-CimInstance -Namespace root/subscription -ClassName $c | ForEach-Object {
            $o = $_
            "$($o.CimClass.CimClassName) | " + (($o.CimInstanceProperties | Where-Object { $_.Value -and $_.Name -notin 'CreatorSID', 'MachineName' } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' | ')
        }
    }
    'Normal on every PC: the filter and NTEventLogEventConsumer named "SCM Event Log".'
}
Section '09-programs.txt' 'Installed programs, newest first' {
    $keys = @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    $keys += UserHives | ForEach-Object { "Registry::$($_.Name)\Software\Microsoft\Windows\CurrentVersion\Uninstall\*" }
    Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object DisplayName | Sort-Object InstallDate -Descending |
        ForEach-Object { "$($_.InstallDate) | $($_.DisplayName) $($_.DisplayVersion) | $($_.Publisher) | $($_.InstallLocation)" }
}
Section '10-remote-access.txt' 'Traces of remote-access tools, and Remote Desktop state' {
    $names = 'anydesk|teamviewer|screenconnect|connectwise|ultraviewer|rustdesk|logmein|gotoassist|splashtop|\batera|supremo|aeroadmin|ammyy|netsupport|remote ?utilities|rutserv|vnc|zoho ?assist|dwagent|dwservice|meshagent|mesh agent|tacticalrmm|ninjarmm|action1|simplehelp|quick ?assist|bomgar|beyondtrust|chrome remote|todesk|hoptodesk|sunlogin|awesun|parsec|nomachine|radmin|pulseway|syncro|kaseya|datto|level\.io|getscreen|iperius|ngrok|cloudflared|fleetdeck|itarian'
    Get-CimInstance Win32_Process | Where-Object { "$($_.Name) $($_.ExecutablePath)" -match $names } | ForEach-Object { "process: $($_.Name) | $($_.ExecutablePath)" }
    Get-CimInstance Win32_Service | Where-Object { "$($_.Name) $($_.DisplayName) $($_.PathName)" -match $names } | ForEach-Object { "service: $($_.Name) | $($_.State) | $($_.PathName)" }
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData)
    $roots += UserDirs | ForEach-Object { "$($_.FullName)\AppData\Local"; "$($_.FullName)\AppData\Roaming"; "$($_.FullName)\Downloads"; "$($_.FullName)\Desktop"; "$($_.FullName)\OneDrive\Desktop" }
    Get-ChildItem $roots -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $names } | ForEach-Object { "folder: $($_.CreationTime.ToString('s')) | $($_.FullName)" }
    'Remote Assistance (1 means allowed; 1 is the Windows default):'
    Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Remote Assistance' -ErrorAction SilentlyContinue | Format-List fAllowToGetHelp
    'Remote Desktop (fDenyTSConnections 1 means off):'
    Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server' | Format-List fDenyTSConnections
}
Section '11-network-settings.txt' 'Proxy, DNS, hosts file and firewall state' {
    UserHives | ForEach-Object { $_.PSChildName; Get-ItemProperty "Registry::$($_.Name)\Software\Microsoft\Windows\CurrentVersion\Internet Settings" | Format-List ProxyEnable, ProxyServer, AutoConfigURL }
    netsh winhttp show proxy
    Get-DnsClientServerAddress | Where-Object ServerAddresses | Format-Table InterfaceAlias, ServerAddresses
    Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" | Where-Object { $_ -match '^\s*[^#\s]' } | ForEach-Object { "hosts: $_" }
    Get-NetFirewallProfile | Format-Table Name, Enabled, DefaultInboundAction
}
Section '12-root-certificates.txt' 'Trusted root certificates, newest first' {
    Get-ChildItem Cert:\LocalMachine\Root, Cert:\CurrentUser\Root | Sort-Object NotBefore -Descending | ForEach-Object { "$($_.NotBefore.ToString('yyyy-MM-dd')) | $($_.Subject) | $($_.Thumbprint)" } | Select-Object -Unique
}
Section '13-browser-extensions.txt' 'Browser extensions, and browser policies' {
    $bases = 'Google\Chrome\User Data', 'Microsoft\Edge\User Data', 'BraveSoftware\Brave-Browser\User Data'
    foreach ($u in UserDirs) {
        foreach ($b in $bases) {
            Get-ChildItem "$($u.FullName)\AppData\Local\$b\*\Extensions\*\*\manifest.json" -ErrorAction SilentlyContinue | ForEach-Object {
                $m = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                "$($_.CreationTime.ToString('yyyy-MM-dd')) | $($m.name) $($m.version) | permissions: $(($m.permissions + $m.host_permissions) -join ',') | $($_.DirectoryName)"
            }
        }
        Get-ChildItem "$($u.FullName)\AppData\Roaming\Mozilla\Firefox\Profiles\*\extensions.json" -ErrorAction SilentlyContinue | ForEach-Object {
            (Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json).addons | Where-Object { $_.location -notmatch 'builtin|system' } | ForEach-Object { "Firefox | $($_.defaultLocale.name) $($_.version) | $($_.id) | $($_.sourceURI)" }
        }
    }
    'Policies (a home PC normally has none):'
    $policy = @('HKLM:\Software\Policies\Google', 'HKLM:\Software\Policies\Microsoft\Edge', 'HKLM:\Software\Policies\BraveSoftware', 'HKLM:\Software\Policies\Mozilla')
    $policy += UserHives | ForEach-Object { "Registry::$($_.Name)\Software\Policies\Google"; "Registry::$($_.Name)\Software\Policies\Microsoft\Edge" }
    foreach ($p in $policy) {
        if (Test-Path $p) {
            @(Get-Item $p) + @(Get-ChildItem $p -Recurse) | ForEach-Object { $k = $_; foreach ($v in $k.GetValueNames()) { "$($k.Name) : $v = $($k.GetValue($v) -join ' ; ')" } }
        }
    }
}
Section '14-recent-executables.txt' 'Programs and scripts from the last 90 days in user-writable folders' {
    $roots = @($env:ProgramData, "$env:SystemDrive\Users\Public", "$env:SystemRoot\Temp")
    $roots += UserDirs | ForEach-Object { "$($_.FullName)\AppData"; "$($_.FullName)\Downloads"; "$($_.FullName)\Desktop"; "$($_.FullName)\OneDrive\Desktop" }
    $since = (Get-Date).AddDays(-90)
    $programs = '.exe', '.scr', '.msi', '.ps1', '.com', '.pif', '.cpl'
    $types = $programs + '.dll', '.bat', '.cmd', '.vbs', '.js', '.hta', '.iso', '.img', '.vhd', '.msix', '.appinstaller', '.jar', '.wsf', '.vbe', '.jse'
    $found = @(Find-Files $roots $types 60 2>&1)
    $found | Where-Object { $_ -isnot [IO.FileInfo] }
    $files = $found | Where-Object { $_ -is [IO.FileInfo] -and $_.CreationTime -gt $since -and -not ($_.Extension -eq '.js' -and $_.FullName -match '\\(Extensions|Cache|Code Cache|node_modules)\\') }
    # Signature checks are slow, so check programs before libraries, newest first, until time runs out.
    $clock = [Diagnostics.Stopwatch]::StartNew(); $skipped = 0
    foreach ($f in ($files | Sort-Object @{ Expression = { $_.Extension -notin $programs } }, @{ Expression = 'CreationTime'; Descending = $true })) {
        $signer = '-'
        if ($f.Extension -in '.exe', '.dll', '.scr', '.msi', '.ps1', '.cpl') {
            # 0x401000: the content is only in OneDrive. Reading it would download it.
            if ([int]$f.Attributes -band 0x401000) { $signer = 'not checked: only in the cloud' }
            elseif ($f.Length -gt 300MB) { $signer = 'not checked: very large' }
            elseif ($clock.Elapsed.TotalSeconds -ge 90) { $signer = 'not checked: time limit'; $skipped++ }
            else { $signer = Signer $f.FullName }
        }
        if ($signer -notmatch '^Microsoft-signed') {
            $from = if ($signer -notmatch '^(Valid|not checked)') { Origin $f.FullName }
            "$($f.CreationTime.ToString('yyyy-MM-dd HH:mm')) | $($f.Length) | $signer | $($f.FullName)$from"
        }
    }
    if ($skipped) { Write-Error "Time limit of 90 s: $skipped of $(@($files).Count) files have no signature check. They are listed as 'not checked'." }
}
Section '15-typed-commands.txt' 'Run dialog, File Explorer address bar and PowerShell history (fake CAPTCHA scams paste commands here)' {
    UserHives | ForEach-Object {
        foreach ($k in 'RunMRU', 'TypedPaths') { Values "Registry::$($_.Name)\Software\Microsoft\Windows\CurrentVersion\Explorer\$k" "$k $($_.PSChildName)" }
    }
    foreach ($u in UserDirs) {
        $h = "$($u.FullName)\AppData\Roaming\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt"
        if (Test-Path -LiteralPath $h) { "PowerShell history $($u.Name)"; Get-Content -LiteralPath $h -Tail 200 }
    }
}
Section '16-events.txt' 'New services, Defender events, suspicious PowerShell and remote logons' {
    # Windows also marks this kit's own scripts as suspicious, so leave those out and say how many.
    $mine = 0; $shown = 0
    function Events($About, $Filter, $Max, $Length = 700) {
        "== $About"
        Get-WinEvent -FilterHashtable $Filter -MaxEvents $Max -ErrorAction SilentlyContinue | ForEach-Object {
            $m = $_.Message -replace '\s+', ' '
            "$($_.TimeCreated.ToString('s')) [$($_.Id)] $($m.Substring(0, [Math]::Min($Length, $m.Length)))"
        }
    }
    Events 'Services installed' @{ LogName = 'System'; Id = 7045 } 60
    Events 'Defender detections and settings changes' @{ LogName = 'Microsoft-Windows-Windows Defender/Operational'; Id = 1015, 1116, 1117, 1118, 1119, 5001, 5007, 5010, 5012, 5013 } 80
    '== PowerShell flagged as suspicious'
    foreach ($e in Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-PowerShell/Operational'; Id = 4104; Level = 3 } -MaxEvents 300 -ErrorAction SilentlyContinue) {
        # The fifth property is the script's path, which Windows fills in.
        if ("$($e.Properties[4].Value)".StartsWith("$PSScriptRoot\", 'OrdinalIgnoreCase')) { $mine++; continue }
        if (++$shown -gt 30) { continue }
        $m = $e.Message -replace '\s+', ' '
        "$($e.TimeCreated.ToString('s')) [4104] $($m.Substring(0, [Math]::Min(3000, $m.Length)))"
    }
    if ($mine) { "($mine events from this kit's own scripts left out)" }
    if ($shown -gt 30) { "($($shown - 30) more events not shown)" }
    Events 'Remote Desktop sessions' @{ LogName = 'Microsoft-Windows-TerminalServices-LocalSessionManager/Operational'; Id = 21, 25 } 30
    Events 'Accounts created or added to a group' @{ LogName = 'Security'; Id = 4720, 4732 } 30
    Events 'Security log cleared' @{ LogName = 'Security'; Id = 1102 } 10
    Events 'Other logs cleared' @{ LogName = 'System'; Id = 104 } 10
}
Section '17-autostart-registry.txt' 'Raw Run keys, Startup folders, logon programs and program hijacks, Microsoft entries included' {
    $cv = 'Software\Microsoft\Windows\CurrentVersion'
    $hives = @('HKEY_LOCAL_MACHINE') + @(UserHives | ForEach-Object { $_.Name })
    foreach ($h in $hives) {
        foreach ($k in "$cv\Run", "$cv\RunOnce", "$cv\Policies\Explorer\Run", 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce') { Values "Registry::$h\$k" "$h\$k" }
        $w = Get-ItemProperty "Registry::$h\Software\Microsoft\Windows NT\CurrentVersion\Winlogon" -ErrorAction SilentlyContinue
        foreach ($v in 'Shell', 'Userinit') { if ($w.$v) { "$h\Winlogon : $v = $($w.$v)" } }
        $script = (Get-ItemProperty "Registry::$h\Environment" -ErrorAction SilentlyContinue).UserInitMprLogonScript
        if ($script) { "$h\Environment : UserInitMprLogonScript = $script" }
    }
    Get-ChildItem 'HKLM:\Software\Microsoft\Windows NT\CurrentVersion\Image File Execution Options' | ForEach-Object { $d = $_.GetValue('Debugger'); if ($d) { "IFEO $($_.PSChildName) -> $d" } }
    $startup = @("$env:ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp") + @(UserDirs | ForEach-Object { "$($_.FullName)\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup" })
    Get-ChildItem $startup -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object { "Startup folder | $($_.CreationTime.ToString('s')) | $($_.Name) | in $($_.DirectoryName)" }
}
Section '18-ran-recently.txt' 'Programs run in the last 45 days from outside Windows and Program Files, even if since deleted (BAM; undocumented by Microsoft)' {
    $since = (Get-Date).AddDays(-45)
    $rows = Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services\bam\State\UserSettings' | ForEach-Object {
        foreach ($n in $_.GetValueNames()) {
            $v = $_.GetValue($n)
            if ($n -match '\\' -and $n -notmatch '\\(Windows|Program Files|Program Files \(x86\))\\' -and $v -is [byte[]] -and $v.Length -ge 8) {
                $t = [DateTime]::FromFileTime([BitConverter]::ToInt64($v, 0))
                if ($t -gt $since) { "$($t.ToString('s')) | $n" }
            }
        }
    }
    $rows | Sort-Object -Descending -Unique
}
Section '19-powershell-launches.txt' 'How PowerShell was started, newest first (one line per different command)' {
    Get-WinEvent -FilterHashtable @{ LogName = 'Windows PowerShell'; Id = 400 } -MaxEvents 500 -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.Message -match 'HostApplication=(?<h>[^\r\n]+)') { [pscustomobject]@{ When = $_.TimeCreated.ToString('s'); Cmd = $Matches.h } }
    } | Group-Object Cmd | ForEach-Object { "$($_.Group[0].When) | $($_.Count) times | $($_.Name)" }
}
Section '20-browser-settings.txt' 'Where extensions came from, sites allowed to send notifications, and start pages' {
    foreach ($u in UserDirs) {
        foreach ($b in 'Google\Chrome', 'Microsoft\Edge', 'BraveSoftware\Brave-Browser') {
            Get-ChildItem "$($u.FullName)\AppData\Local\$b\User Data\*\Preferences", "$($u.FullName)\AppData\Local\$b\User Data\*\Secure Preferences" -ErrorAction SilentlyContinue | ForEach-Object {
                $where = "$($u.Name) $b $($_.Directory.Name)"
                try { $j = [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json } catch { "COULD NOT READ $where $($_.Exception.Message)"; return }
                if ($j.extensions.settings) {
                    foreach ($x in $j.extensions.settings.PSObject.Properties) {
                        $e = $x.Value
                        # Extensions built into the browser sit in the browser's own folder.
                        if ($e.path -and "$($e.path)" -notmatch '\\(Application|resources)\\') { "$where | extension $($x.Name) | $($e.manifest.name) | webstore=$($e.from_webstore) | location=$($e.location) | $($e.path)" }
                    }
                }
                $sites = $j.profile.content_settings.exceptions.notifications
                if ($sites) { foreach ($x in $sites.PSObject.Properties) { if ($x.Value.setting -eq 1) { "$where | notifications allowed: $($x.Name)" } } }
                if ($j.session.startup_urls) { "$where | opens at start: $($j.session.startup_urls -join ' ')" }
                if ($j.homepage) { "$where | home page: $($j.homepage)" }
            }
        }
    }
}
Section '21-shortcuts.txt' 'Startup shortcuts, and shortcuts that pass arguments to a browser or script tool' {
    $sh = New-Object -ComObject WScript.Shell
    $dirs = @("$env:ProgramData\Microsoft\Windows\Start Menu", "$env:SystemDrive\Users\Public\Desktop")
    $dirs += UserDirs | ForEach-Object { "$($_.FullName)\Desktop"; "$($_.FullName)\OneDrive\Desktop"; "$($_.FullName)\Downloads"; "$($_.FullName)\AppData\Roaming\Microsoft\Windows\Start Menu"; "$($_.FullName)\AppData\Roaming\Microsoft\Internet Explorer\Quick Launch" }
    Find-Files $dirs '.lnk' 30 | ForEach-Object {
        if ($_ -isnot [IO.FileInfo]) { $_; return }
        $l = $sh.CreateShortcut($_.FullName)   # opens the file for reading; nothing is saved
        if ($_.FullName -match '\\Startup\\' -or ($l.Arguments -and $l.TargetPath -match "chrome|msedge|brave|firefox|opera|\\($ScriptHosts)")) { "$($_.FullName) -> $($l.TargetPath) $($l.Arguments)" }
    }
}
Section '22-coverage.txt' 'What this collection could not see' {
    $loaded = @(UserHives | ForEach-Object { $_.PSChildName })
    Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special -and $_.SID -notin $loaded } | ForEach-Object { "Not signed in, so registry settings were not read: $($_.LocalPath)" }
    foreach ($n in 'Security', 'System', 'Windows PowerShell', 'Microsoft-Windows-PowerShell/Operational', 'Microsoft-Windows-Windows Defender/Operational') {
        $log = Get-WinEvent -ListLog $n
        $old = Get-WinEvent -LogName $n -Oldest -MaxEvents 1 -ErrorAction SilentlyContinue
        "Log $n | enabled $($log.IsEnabled) | $($log.RecordCount) events | oldest $(if ($old) { $old.TimeCreated.ToString('s') } else { 'none' })"
    }
    'Never read: browser history, cookies, passwords, documents, mail, and drives other than the Windows drive.'
}

$own = @('irm __SITE__/install.txt | iex', '__SITE__/', "$PSScriptRoot\")
$flags = Find-Flags $all $own
[IO.File]::WriteAllLines((Join-Path $out '00-flags.txt'), [string[]](@('Automatic rules matched these lines. They are leads, not verdicts.', 'The quoted text comes from this PC and is untrusted.', '') + $flags))
$intro = @(
    "Evidence collected $(Get-Date -Format s) on $env:COMPUTERNAME",
    "The pc-triage folder, its pi.exe and the command 'irm __SITE__/install.txt | iex' are this kit, not a finding.",
    'Files here are filtered: repeats are grouped and long lines are cut. Complete copies are in the full folder.', '',
    '00-flags.txt - Leads found by automatic rules. Read this first.')
[IO.File]::WriteAllLines((Join-Path $out '00-index.txt'), [string[]]($intro + $index))
# start.cmd collects again when this is missing, which replaces evidence from before secrets were hidden.
[IO.File]::WriteAllText((Join-Path $out 'secrets-hidden.txt'), 'Passwords and tokens that matched known patterns were replaced with [hidden]. Patterns can miss some.')
Write-Host 'Done.'
