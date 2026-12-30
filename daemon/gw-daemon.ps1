param(
    [Parameter(Position = 0)]
    [string]$Command = "help",
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$LocalDir = Join-Path $RootDir "local"
$BinDir = Join-Path $LocalDir "bin"
$LocalBin = Join-Path $BinDir "mihomo.exe"
$ConfigFile = Join-Path $LocalDir "config.yaml"
$SecretFile = Join-Path $LocalDir "secret.txt"
$PidFile = Join-Path $LocalDir "mihomo.pid"
$LogFile = Join-Path $LocalDir "mihomo.log"
$ErrLogFile = Join-Path $LocalDir "mihomo.err.log"
$StartupVbs = Join-Path ([Environment]::GetFolderPath("Startup")) "GWBrowserVPN-mihomo.vbs"

New-Item -ItemType Directory -Force -Path $LocalDir | Out-Null

function Find-Python {
    if (Get-Command py -ErrorAction SilentlyContinue) {
        return @("py", "-3")
    }
    if (Get-Command python3 -ErrorAction SilentlyContinue) {
        return @("python3")
    }
    if (Get-Command python -ErrorAction SilentlyContinue) {
        return @("python")
    }
    throw "Python 3 not found. Install Python 3 via 'winget install Python.Python.3.12' or https://www.python.org/downloads/"
}

function Invoke-Python {
    param([string[]]$PyArgs)
    $py = Find-Python
    $exe = $py[0]
    $prefix = if ($py.Count -gt 1) { $py[1..($py.Count - 1)] } else { @() }
    & $exe @($prefix + $PyArgs)
    if ($LASTEXITCODE -ne 0) {
        throw "Python exited with code $LASTEXITCODE"
    }
}

function Find-Mihomo {
    if (Test-Path $LocalBin) {
        return $LocalBin
    }
    $cmd = Get-Command mihomo.exe -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $cmd2 = Get-Command mihomo -ErrorAction SilentlyContinue
    if ($cmd2) {
        return $cmd2.Source
    }
    return $null
}

function Get-LatestMihomoTag {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $req = [System.Net.HttpWebRequest]::Create("https://github.com/MetaCubeX/mihomo/releases/latest")
    $req.Method = "HEAD"
    $req.AllowAutoRedirect = $true
    $req.UserAgent = "chrome-gw-client"
    $resp = $req.GetResponse()
    try {
        $finalUrl = $resp.ResponseUri.AbsoluteUri
    } finally {
        $resp.Close()
    }
    if ($finalUrl -match "/releases/tag/([^/?#]+)") {
        return $Matches[1]
    }
    throw "Could not determine latest mihomo release tag from $finalUrl"
}

function Cmd-Install {
    $existing = Find-Mihomo
    if ($existing) {
        Write-Host "mihomo is already installed at: $existing"
        return
    }

    New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
    $candidates = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") {
        @("arm64")
    } else {
        @("amd64-compatible", "amd64")
    }

    Write-Host "Resolving latest mihomo release (no GitHub API rate limit)..."
    $tag = Get-LatestMihomoTag
    Write-Host "Latest mihomo version: $tag"

    $zipPath = Join-Path $BinDir "mihomo.zip"
    $extractDir = Join-Path $BinDir "_extract"
    if (Test-Path $extractDir) { Remove-Item -Recurse -Force $extractDir }

    $downloaded = $false
    foreach ($arch in $candidates) {
        $assetName = "mihomo-windows-$arch-$tag.zip"
        $url = "https://github.com/MetaCubeX/mihomo/releases/download/$tag/$assetName"
        Write-Host "Downloading $assetName..."
        try {
            Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing -Headers @{ "User-Agent" = "chrome-gw-client" }
            $downloaded = $true
            break
        } catch {
            Write-Host "  Not found for $arch, trying fallback..."
        }
    }

    if (-not $downloaded) {
        throw "Could not download mihomo $tag for Windows. Download manually from https://github.com/MetaCubeX/mihomo/releases/tag/$tag and place mihomo.exe in $LocalBin"
    }

    Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force

    $exe = Get-ChildItem -Path $extractDir -Filter "*.exe" -Recurse | Select-Object -First 1
    if (-not $exe) {
        throw "No .exe found inside downloaded archive."
    }
    Move-Item -Force -Path $exe.FullName -Destination $LocalBin
    Remove-Item -Force $zipPath
    Remove-Item -Recurse -Force $extractDir

    Write-Host "Installed mihomo -> $LocalBin"
}

function Cmd-Start {
    $bin = Find-Mihomo
    if (-not $bin) {
        throw "mihomo is not installed. Run: .\daemon\gw-daemon.ps1 install"
    }
    if (-not (Test-Path $ConfigFile)) {
        throw "No config found at $ConfigFile. Run: .\setup.ps1"
    }

    if (Test-Path $PidFile) {
        $existingPid = (Get-Content $PidFile -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
        if ($existingPid -match "^\d+$" -and (Get-Process -Id ([int]$existingPid) -ErrorAction SilentlyContinue)) {
            Write-Host "mihomo is already running (PID $existingPid)."
            return
        }
    }

    $proc = Start-Process -FilePath $bin `
        -ArgumentList @("-d", $LocalDir, "-f", $ConfigFile) `
        -WindowStyle Hidden `
        -RedirectStandardOutput $LogFile `
        -RedirectStandardError $ErrLogFile `
        -PassThru

    Set-Content -Path $PidFile -Value $proc.Id
    Start-Sleep -Milliseconds 600

    if (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue) {
        Write-Host "mihomo started (PID $($proc.Id))."
        Write-Host "  Proxy:      127.0.0.1:7890"
        Write-Host "  Controller: http://127.0.0.1:9090"
        if (Test-Path $SecretFile) {
            Write-Host "  Secret:     $((Get-Content $SecretFile -Raw).Trim())"
        }
    } else {
        Write-Host "mihomo failed to start. Check logs: $LogFile / $ErrLogFile" -ForegroundColor Red
        if (Test-Path $ErrLogFile) { Get-Content $ErrLogFile -Tail 20 }
        if (Test-Path $LogFile) { Get-Content $LogFile -Tail 20 }
        exit 1
    }
}

function Cmd-Stop {
    if (Test-Path $PidFile) {
        $savedPid = (Get-Content $PidFile -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
        if ($savedPid -match "^\d+$") {
            $proc = Get-Process -Id ([int]$savedPid) -ErrorAction SilentlyContinue
            if ($proc) {
                Stop-Process -Id $proc.Id -Force
                Write-Host "Stopped mihomo (PID $($proc.Id))."
            }
        }
        Remove-Item -Force $PidFile -ErrorAction SilentlyContinue
    } else {
        Write-Host "mihomo is not running."
    }
}

function Cmd-Status {
    if (Test-Path $PidFile) {
        $savedPid = (Get-Content $PidFile -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
        if ($savedPid -match "^\d+$" -and (Get-Process -Id ([int]$savedPid) -ErrorAction SilentlyContinue)) {
            Write-Host "Status: RUNNING (PID $savedPid)"
            Write-Host "Proxy:  127.0.0.1:7890"
            Write-Host "API:    http://127.0.0.1:9090"
            if (Test-Path $SecretFile) {
                Write-Host "Secret: $((Get-Content $SecretFile -Raw).Trim())"
            }
            return
        }
    }
    Write-Host "Status: STOPPED"
}

function Cmd-Logs {
    if (Test-Path $LogFile) {
        Get-Content $LogFile -Wait -Tail 50
    } else {
        Write-Host "No log file found at $LogFile"
    }
}

function Cmd-InstallAutostart {
    $bin = Find-Mihomo
    if (-not $bin) {
        throw "mihomo is not installed. Run: .\daemon\gw-daemon.ps1 install"
    }
    # Use a tiny hidden WScript launcher in the user's Startup folder (no admin needed, no flashing console)
    $cmdLine = "`"$bin`" -d `"$LocalDir`" -f `"$ConfigFile`""
    $vbs = "CreateObject(`"WScript.Shell`").Run `"$($cmdLine.Replace('"', '""'))`", 0, False"
    Set-Content -Path $StartupVbs -Value $vbs -Encoding ASCII
    Write-Host "Installed Windows login autostart -> $StartupVbs"
}

function Cmd-UninstallAutostart {
    if (Test-Path $StartupVbs) {
        Remove-Item -Force $StartupVbs
        Write-Host "Removed Windows login autostart: $StartupVbs"
    } else {
        Write-Host "Autostart entry not found."
    }
}

switch ($Command.ToLower()) {
    "install"             { Cmd-Install }
    "start"               { Cmd-Start }
    "stop"                { Cmd-Stop }
    "restart"             { Cmd-Stop; Cmd-Start }
    "status"              { Cmd-Status }
    "logs"                { Cmd-Logs }
    "install-autostart"   { Cmd-InstallAutostart }
    "uninstall-autostart" { Cmd-UninstallAutostart }
    default {
        Write-Host @"
GW Browser VPN Daemon Helper for Windows (mihomo)

Commands:
  .\daemon\gw-daemon.ps1 install               Download mihomo.exe into local\bin\
  .\daemon\gw-daemon.ps1 start | stop | restart | status | logs
  .\daemon\gw-daemon.ps1 install-autostart     Start mihomo silently on Windows login
  .\daemon\gw-daemon.ps1 uninstall-autostart   Remove Windows login autostart
"@
    }
}
