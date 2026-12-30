$ErrorActionPreference = "Stop"

$RootDir = $PSScriptRoot
$LocalDir = Join-Path $RootDir "local"
$EnvFile = Join-Path $RootDir ".env"
$ConfigFile = Join-Path $LocalDir "config.yaml"
$SecretFile = Join-Path $LocalDir "secret.txt"
$DaemonScript = Join-Path $RootDir "daemon\gw-daemon.ps1"

New-Item -ItemType Directory -Force -Path $LocalDir | Out-Null

function Find-Python {
    if (Get-Command py -ErrorAction SilentlyContinue) { return @("py", "-3") }
    if (Get-Command python3 -ErrorAction SilentlyContinue) { return @("python3") }
    if (Get-Command python -ErrorAction SilentlyContinue) { return @("python") }
    throw "Python 3 not found. Install via 'winget install Python.Python.3.12' and re-run .\setup.ps1"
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

Write-Host "==> [1/4] Checking mihomo installation..."
& $DaemonScript install

Write-Host "==> [2/4] Loading .env subscription config..."
$envMap = @{}
if (Test-Path $EnvFile) {
    foreach ($line in Get-Content $EnvFile) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith("#")) { continue }
        $idx = $trimmed.IndexOf("=")
        if ($idx -gt 0) {
            $k = $trimmed.Substring(0, $idx).Trim()
            $v = $trimmed.Substring($idx + 1).Trim().Trim('"').Trim("'")
            $envMap[$k] = $v
        }
    }
}

$SubUrl = $envMap["SUB_URL"]
$ModuleUrl = $envMap["MODULE_URL"]
$InsecureTls = $envMap["INSECURE_TLS"]

if (-not $SubUrl) {
    Write-Host ""
    Write-Host "No .env found. Enter your subscription details (saved locally in gitignored .env):"
    $SubUrl = Read-Host "Subscription URL (Shadowrocket txt link)"
    $ModuleUrl = Read-Host "Module URL (optional Shadowrocket .module link, press Enter to skip)"
    $insecureAns = Read-Host "Skip TLS cert verification if using an IP-based HTTPS URL? [y/N]"
    $InsecureTls = if ($insecureAns -match "^[Yy]$") { "1" } else { "0" }

    @"
# Local-only subscription config (gitignored; never commit this file)
SUB_URL="$SubUrl"
MODULE_URL="$ModuleUrl"
INSECURE_TLS="$InsecureTls"
"@ | Set-Content -Path $EnvFile -Encoding UTF8
    Write-Host "Saved to $EnvFile (gitignored)."
}

$convArgs = @(
    (Join-Path $RootDir "daemon\convert_sub.py"),
    "--url", $SubUrl,
    "--output", $ConfigFile,
    "--secret-file", $SecretFile
)
if ($ModuleUrl) {
    $convArgs += @("--module-url", $ModuleUrl)
}
if ($InsecureTls -eq "1") {
    $convArgs += "--insecure"
}

Write-Host "==> [3/4] Fetching subscription and generating local\config.yaml..."
Invoke-Python $convArgs

Write-Host "==> [4/4] Building Chrome & Firefox extensions and starting mihomo..."
Invoke-Python @((Join-Path $RootDir "scripts\build_extension.py"))
& $DaemonScript restart

$secret = (Get-Content $SecretFile -Raw).Trim()

Write-Host ""
Write-Host "============================================================"
Write-Host " Setup Complete!"
Write-Host "============================================================"
Write-Host " Daemon Proxy:   127.0.0.1:7890 (SOCKS5/HTTP)"
Write-Host " Controller URL: http://127.0.0.1:9090"
Write-Host " API Secret:     $secret"
Write-Host ""
Write-Host " Next steps:"
Write-Host "  1. Chrome:  chrome://extensions -> Developer mode -> Load unpacked -> $RootDir\dist\chrome"
Write-Host "  2. Firefox: about:debugging#/runtime/this-firefox -> Load Temporary Add-on -> $RootDir\dist\firefox\manifest.json"
Write-Host "  3. Click the extension icon -> Settings -> paste the API Secret above -> Save & Connect"
Write-Host ""
Write-Host " Optional: run '.\daemon\gw-daemon.ps1 install-autostart' to start mihomo on Windows login."
Write-Host "============================================================"
