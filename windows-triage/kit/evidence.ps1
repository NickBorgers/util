# Turns collected objects into evidence files, and flags what to look at first.
# Each section is written twice: complete in evidence\full, and filtered in evidence.
# Filtering only groups repeats and cuts long lines, and it says so wherever it does.
# Passwords and tokens are hidden in both. Flag rules run on the text before that. Keep this file ASCII, for PowerShell 5.1.

$MaxLine = 500

function Render($Items) {
    $lines = New-Object System.Collections.Generic.List[string]
    $objects = New-Object System.Collections.Generic.List[object]
    $flush = {
        if ($objects.Count) {
            foreach ($l in (($objects | Out-String -Width 4000) -split "`r?`n")) { if ($l.Trim()) { $lines.Add($l.TrimEnd()) } }
            $objects.Clear()
        }
    }
    foreach ($i in $Items) {
        if ($i -is [string] -or $i -is [Management.Automation.ErrorRecord]) {
            . $flush
            # One item is one line, so text on the PC cannot forge extra evidence lines.
            $s = ("$i" -replace '[\r\n]+', ' \n ').TrimEnd()
            if ($i -is [Management.Automation.ErrorRecord]) { $s = "COLLECTION ERROR: $s" }
            if ($s) { $lines.Add($s) }
        } elseif ($null -ne $i) { $objects.Add($i) }
    }
    . $flush
    , $lines.ToArray()
}

# Lists files with these extensions, and stops after a time limit. Much faster than
# Get-ChildItem -Recurse -Include. Does not follow links, so it cannot loop.
function Find-Files([string[]]$Roots, [string[]]$Extensions, [int]$Seconds) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $want = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
    foreach ($e in $Extensions) { [void]$want.Add($e) }
    $todo = New-Object System.Collections.Generic.Queue[IO.DirectoryInfo]
    foreach ($r in $Roots) { if ($r -and [IO.Directory]::Exists($r)) { $todo.Enqueue([IO.DirectoryInfo]$r) } }
    $unread = 0
    while ($todo.Count) {
        if ($clock.Elapsed.TotalSeconds -ge $Seconds) { Write-Error "Time limit of $Seconds s: at least $($todo.Count) folders were not searched. Next was $($todo.Peek().FullName)"; break }
        try { $entries = $todo.Dequeue().GetFileSystemInfos() } catch { $unread++; continue }
        foreach ($e in $entries) {
            if ($e -is [IO.DirectoryInfo]) {
                # OneDrive folders also carry the ReparsePoint mark, but have no LinkType.
                if (-not ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $e.LinkType) { $todo.Enqueue($e) }
            } elseif ($want.Contains($e.Extension)) { $e }
        }
    }
    if ($unread) { "($unread folders could not be read)" }
}

$ScriptHosts = 'powershell|pwsh|cmd|mshta|wscript|cscript|rundll32|regsvr32|msiexec|curl|certutil|bitsadmin|msbuild|installutil|python|node|wmic|conhost|autoit'

# Each returns a grouping key for a line, or nothing when the line must always be shown.
$GroupKeys = @{
    '03-processes.txt'          = {
        param($l)
        if ($l -match '^\[\d+\] (?<n>[^|]+) \| start [^|]* \| parent (?<p>[^|]*?) \[\d+\] \| (?<s>(Microsoft-signed|Valid): [^|]*) \| (?<x>[^|]*) \| (?<c>.*)$') {
            $m = $Matches
            if ($m.n -notmatch "^($ScriptHosts)" -and $m.c -notmatch '--(remote-debugging|load-extension|disable-extensions-except|proxy-server)') { "$($m.n)|$($m.p)|$($m.s)|$($m.x)" }
        }
    }
    '04-network.txt'            = {
        param($l)
        if ($l -match '^(?<s>\w+) \S+ -> (?<r>\S+) \| (?<n>[^|]*?) \[\d+\] \| (?<x>.*)$' -and $Matches.s -ne 'Listen') { "$($Matches.r)|$($Matches.n)|$($Matches.x)" }
    }
    '14-recent-executables.txt' = {
        param($l)
        if ($l -match '^[^|]+ \| \d+ \| (?<s>[^|]*) \| (?<d>.*)\\[^\\|]+?(?<e>\.\w+)( \| from .*)?$') {
            $m = $Matches
            if ($m.s -match '^Valid: ' -or $m.e -in '.dll', '.js') { "$($m.s)|$($m.d)|$($m.e)" }
        }
    }
    '16-events.txt'             = {
        param($l)
        if ($l -match '^\S+ \[(?<i>\d+)\] (?<t>.*)$' -and $Matches.i -in '5007', '21', '25') { "$($Matches.i)|" + ($Matches.t -replace '\d+', '#') }
    }
}

# The patterns in secrets.json are shared with agent/extensions/report.ts. Group k stays, s is hidden.
# In Windows PowerShell 5.1 ConvertFrom-Json emits an array as one object, so unroll it.
$SecretPatterns = @(foreach ($p in (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'secrets.json') -Raw | ConvertFrom-Json)) { foreach ($q in $p) { New-Object regex($q, 'IgnoreCase') } })
if (-not $SecretPatterns.Count) { throw 'secrets.json has no patterns' }

function Hide-Secrets([string]$Text) {
    foreach ($r in $SecretPatterns) {
        $Text = $r.Replace($Text, [Text.RegularExpressions.MatchEvaluator] {
                param($m)
                # Malware could dress up a command as a password, so keep anything that looks like one.
                if ($m.Groups['s'].Value -match $Fetch) { $m.Value } else { "$($m.Groups['k'].Value)[hidden]" }
            })
    }
    $Text
}

function Compress-Evidence([string]$File, [string[]]$Lines) {
    $key = $GroupKeys[$File]
    $keys = @(); $count = @{}
    if ($key) {
        $keys = foreach ($l in $Lines) { $k = & $key $l; if ($k) { "$k" } else { '' } }
        $keys = @($keys)
        foreach ($k in $keys) { if ($k) { $count[$k] = 1 + $count[$k] } }
    }
    $seen = @{}; $grouped = 0; $cut = 0
    $result = New-Object System.Collections.Generic.List[string]
    for ($n = 0; $n -lt $Lines.Count; $n++) {
        $l = $Lines[$n]
        $k = if ($keys.Count) { $keys[$n] } else { '' }
        $more = ''
        if ($k -and $count[$k] -gt 3) {
            $seen[$k] = 1 + $seen[$k]
            if ($seen[$k] -gt 2) { $grouped++; continue }
            if ($seen[$k] -eq 2) { $more = "   (+$($count[$k] - 2) more like this)" }
        }
        # Keep the end as well as the start: padding is used to push a command out of view.
        if ($l.Length -gt $MaxLine) {
            $cut++
            $l = "$($l.Substring(0, 330)) ...[$($l.Length - 450) characters cut]... $($l.Substring($l.Length - 120))"
        }
        $result.Add("$l$more")
    }
    if ($grouped -or $cut) { $result.Insert(0, "[Filtered: $grouped repeated lines grouped, $cut long lines shortened. Complete: full\$File]") }
    , $result.ToArray()
}

# Rules find leads, not verdicts. SERIOUS is rarely innocent on a home PC. CHECK often is.
$UserPath = '\\(Users|ProgramData|Temp|PerfLogs)\\'
$Fetch = '(https?://|\\\\\d+\.\d+\.\d+\.\d+|\biex\b|Invoke-Expression|\birm\b|\biwr\b|DownloadString|DownloadFile|FromBase64String|\s-e(nc\w*|c)?\s+[A-Za-z0-9+/=]{24}|\s-w\w*\s+(h\w*|1)\b)'
$FlagRules = @(
    @('SERIOUS', 'Command that downloads, decodes or hides, typed or launched', '^(15|19)-', "($ScriptHosts)\b.*$Fetch|(\birm\b|\biwr\b|\bcurl\b|DownloadString|https?://).*\|\s*(iex|Invoke-Expression)\b|\biex\b.*(irm|iwr|https?://|DownloadString)"),
    @('SERIOUS', 'Script tool running now that downloads, decodes or hides', '^03-', "^\[\d+\] (powershell|pwsh|cmd|mshta|wscript|cscript|rundll32|regsvr32|curl|certutil|bitsadmin)\.exe .*$Fetch"),
    @('SERIOUS', 'Automatic start that downloads, decodes or hides', '^(05|06|07|08|17|21)-', "\b($ScriptHosts)(\.exe)?\b.*$Fetch"),
    @('SERIOUS', 'Windows logon program was replaced', '^17-', '\\Winlogon : (Shell = (?!explorer\.exe\s*$)|Userinit = (?!C:\\Windows\\system32\\userinit\.exe,?\s*$)).+'),
    @('SERIOUS', 'WMI event consumer that starts a program or script', '^08-', '(CommandLine|ActiveScript)EventConsumer \|'),
    @('SERIOUS', 'Defender told to ignore a drive or a user-writable folder', '^02-', '^ExclusionPath: ([A-Z]:\\?\s*$|.*\\(Users|ProgramData|Temp)(\\|\s*$))'),
    @('SERIOUS', 'Program changed after it was signed', '^(03|07|14)-', '\| HashMismatch: '),
    @('SERIOUS', 'Browser started with remote control or a loaded extension', '^(03|21)-', '--(remote-debugging-(port|pipe)|load-extension|disable-extensions-except)'),
    @('SERIOUS', 'Cryptocurrency miner', '^(03|05|06|07|17)-', 'stratum\+|--donate-level|xmrig|nicehash|nbminer|phoenixminer'),
    @('SERIOUS', 'Unsigned program running from a user-writable folder', '^03-', "\| (NotSigned|NotTrusted|UnknownError): [^|]*\| [^|]*$UserPath"),
    @('CHECK', 'Real-time protection is off (normal with another antivirus)', '^02-', '^(RealTimeProtectionEnabled|AntivirusEnabled|IsTamperProtected)\s*: False'),
    @('CHECK', 'Other Defender exclusion', '^02-', '^Exclusion(Path|Process|Extension): '),
    @('CHECK', 'Defender detected something', '^(02|16)-', '^ThreatName\s*: \S|^\S+ \[(1015|1116|1118|1119)\] '),
    @('CHECK', 'Starts by itself from a user-writable folder', '^(06|07|17)-', $UserPath),
    @('CHECK', 'Starts by itself and is not signed', '^05-', '\(Not verified\)'),
    @('CHECK', 'Program that hijacks the start of another program', '^17-', '^IFEO '),
    @('CHECK', 'Remote-access tool', '^10-', '^(process|service|folder|program): '),
    @('CHECK', 'Sells or shares the internet connection', '^(03|05|07|09)-', 'honeygain|iproyal|pawns\.app|packetstream|peer2profit|earnapp|traffmonetizer|repocket|proxyrack|bright ?data|infatica'),
    @('CHECK', 'Proxy or proxy script is set', '^11-', '^\s*(ProxyEnable\s*: 1|AutoConfigURL\s*: \S)'),
    @('CHECK', 'Hosts file entry', '^11-', '^hosts: '),
    @('CHECK', 'Extension forced by policy', '^13-', 'ExtensionInstallForcelist|ExtensionSettings|3rdparty'),
    @('CHECK', 'Extension not from the web store', '^20-', 'webstore=False'),
    @('CHECK', 'Website allowed to show notifications (often fake virus alerts)', '^20-', 'notifications allowed: '),
    @('CHECK', 'Browser shortcut opens a site or uses a proxy', '^21-', 'https?://|--proxy'),
    @('CHECK', 'Account created, or added to a group', '^16-', '^\S+ \[(4720|4732)\] '),
    @('CHECK', 'Event log cleared', '^16-', '^\S+ \[(1102|104)\] '),
    @('CHECK', 'PowerShell script that Windows marked suspicious', '^16-', '^\S+ \[4104\] ')
)

# $All maps file name to its complete lines. $Own lists this kit's exact traces.
function Find-Flags($All, [string[]]$Own) {
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($rule in $FlagRules) {
        $level, $title, $files, $pattern = $rule
        $hits = New-Object System.Collections.Generic.List[string]
        foreach ($f in ($All.Keys | Sort-Object)) {
            if ($f -notmatch $files) { continue }
            foreach ($l in $All[$f]) {
                # Remove only the kit's own text, so anything else on the line still counts.
                $t = $l; foreach ($o in $Own) { $t = $t.Replace($o, '[this kit]') }
                if ($t -match $pattern) {
                    $l = Hide-Secrets $l
                    $s = if ($l.Length -gt 300) { "$($l.Substring(0, 200)) ... $($l.Substring($l.Length - 90))" } else { $l }
                    $hits.Add("  ${f}: $s")
                }
            }
        }
        if ($hits.Count) {
            $result.Add("[$level] $title ($($hits.Count))")
            foreach ($h in ($hits | Select-Object -First 12)) { $result.Add($h) }
            if ($hits.Count -gt 12) { $result.Add("  ... and $($hits.Count - 12) more") }
        }
    }
    if (-not $result.Count) { $result.Add('No rule matched. This does not mean the PC is clean.') }
    , $result.ToArray()
}
