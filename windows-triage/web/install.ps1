# Served as text. Run it with:  irm __SITE__/install.txt | iex
# Installs only into "Program Files\pc-triage". That folder needs administrator rights to
# write, so malware running as the normal user cannot swap the files we run elevated.
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $site = '__SITE__'
    $api = '__BASE_URL__'
    $sums = @{ x64 = '__SHA_X64__'; arm64 = '__SHA_ARM64__' }
    $run = [guid]::NewGuid().ToString('N').Substring(0, 8)

    # Sends step names and errors to the site, so a failure can be debugged from elsewhere.
    function Report([string]$Step, [string]$Status, [string]$Detail = '') {
        try {
            $json = @{ run = $run; step = $Step; status = $Status; detail = $Detail } | ConvertTo-Json -Compress
            $null = Invoke-WebRequest "$site/report" -Method Post -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 5 -UseBasicParsing
        } catch { Write-Verbose "Status report not sent: $_" }
    }

    $step = 'install-start'
    try {
        Report $step 'ok' "$([Environment]::OSVersion.Version), PowerShell $($PSVersionTable.PSVersion), language mode $($ExecutionContext.SessionState.LanguageMode)"

        $step = 'install-admin'
        $me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            Report $step 'stopped' 'not running as administrator'
            Write-Host 'Open Terminal (Admin) or PowerShell as administrator, then run this again.' -ForegroundColor Yellow
            return
        }

        $step = 'install-cpu'
        # Ask the CPU, because PROCESSOR_ARCHITECTURE is wrong in an emulated shell.
        $arch = switch ((Get-CimInstance Win32_Processor | Select-Object -First 1).Architecture) { 9 { 'x64' } 12 { 'arm64' } default { throw 'This needs 64-bit Windows.' } }

        $step = 'install-model-check'
        Write-Host 'Checking the model endpoint...'
        $models = (Invoke-RestMethod "$api/models" -TimeoutSec 15).data.id -join ', '
        Write-Host "  Models: $models"

        $step = 'install-folder'
        $dir = Join-Path $env:ProgramFiles 'pc-triage'
        # Safe to run again: it replaces the program files and keeps evidence and chats.
        # Windows locks a running pi.exe, so stop before touching anything.
        if (Get-Process -Name pi -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dir\*" }) {
            Report $step 'stopped' 'pi is running'
            Write-Host 'Pi is still running from an earlier install. Quit it, then run this again.' -ForegroundColor Yellow
            return
        }
        New-Item -ItemType Directory -Force -Path $dir | Out-Null

        $step = 'install-download'
        $zip = Join-Path $dir 'kit.zip'
        Write-Host "Downloading the $arch kit..."
        Invoke-WebRequest "$site/pc-triage-$arch.zip" -OutFile $zip -UseBasicParsing
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $sums[$arch]) { throw 'The download is damaged: its checksum does not match.' }

        $step = 'install-extract'
        foreach ($old in 'pi', 'sysinternals', 'agent\extensions') {
            if (Test-Path -LiteralPath "$dir\$old") { Remove-Item -LiteralPath "$dir\$old" -Recurse -Force }
        }
        Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
        Remove-Item -LiteralPath $zip
        [IO.File]::WriteAllText("$dir\run-id.txt", $run)
        if (Test-Path -LiteralPath "$dir\evidence\secrets-hidden.txt") { Write-Host "Using the evidence already collected. To collect it again, delete $dir\evidence and run this again." }
        Report 'install-done' 'ok' "$arch kit, models: $models"
    } catch {
        Report $step 'failed' "$_"
        Write-Host "Setup failed at ${step}: $_" -ForegroundColor Red
        return
    }

    Write-Host "Installed in $dir (run $run). To start it again later, run start.cmd there as administrator."
    & "$dir\start.cmd"
}
