$ErrorActionPreference = 'Stop'
$url = 'http://localhost:51168'

function Open-Frontend {
    Write-Host "Opening the application: $url"
    try {
        Start-Process $url
    } catch {
        Write-Host "Could not open the browser. Open $url manually."
    }
}

& "$PSScriptRoot\check_frontend.ps1"
if ($LASTEXITCODE -eq 10) {
    Open-Frontend
    exit 0
}
if ($LASTEXITCODE -ne 0) {
    Write-Host 'Port 51168 is unavailable. Close any previous frontend run before retrying.'
    exit 1
}

$flutter = Get-Command flutter -ErrorAction SilentlyContinue
if (-not $flutter) {
    Write-Host 'Flutter was not found. Add Flutter to PATH and try again.'
    exit 1
}

Set-Location -LiteralPath (Join-Path $PSScriptRoot '..\frontend')
Write-Host 'Starting Flutter web server. Keep this window open while using the application.'
$browserOpened = $false
& $flutter run -d web-server --web-hostname localhost --web-port=51168 --no-web-resources-cdn | ForEach-Object {
    Write-Host $_
    if (-not $browserOpened -and $_ -match 'is being served at http://localhost:51168/?\s*$') {
        $browserOpened = $true
        Open-Frontend
    }
}
exit $LASTEXITCODE
