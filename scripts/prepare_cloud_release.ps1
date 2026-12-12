param(
    [Parameter(Mandatory)]
    [string]$Tag,
    [Parameter(Mandatory)]
    [string]$ReleaseDirectory,
    [string]$Python = 'python'
)

$ErrorActionPreference = 'Stop'
if ($Tag -cnotmatch '^v(\d+\.\d+\.\d+)-step-(\d{3})-after-[a-z0-9-]+$') {
    throw 'Specify an annotated after-release tag from the project repository.'
}
$version = $Matches[1]
$step = [int]$Matches[2]
$origin = 'https://github.com/elith-bot/-pos-.git'
$checkout = [IO.Path]::GetFullPath($ReleaseDirectory)
$ref = "refs/tags/$Tag"

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program failed with exit code $LASTEXITCODE." }
}

if (!(Test-Path -LiteralPath (Join-Path $checkout '.git'))) {
    New-Item -ItemType Directory -Path $checkout -Force | Out-Null
    if (Get-ChildItem -LiteralPath $checkout -Force | Select-Object -First 1) {
        throw 'Select an empty release folder.'
    }
    Invoke-Checked git @('init', $checkout)
    Invoke-Checked git @('-C', $checkout, 'config', 'core.autocrlf', 'false')
    Invoke-Checked git @('-C', $checkout, 'remote', 'add', 'origin', $origin)
}
if ((Invoke-Checked git @('-C', $checkout, 'remote', 'get-url', 'origin')) -ne $origin) {
    throw 'The release folder must use the project GitHub origin.'
}
if (Invoke-Checked git @('-C', $checkout, 'status', '--porcelain', '--untracked-files=no')) {
    throw 'The release checkout contains tracked changes.'
}
Invoke-Checked git @('-C', $checkout, 'fetch', '--no-tags', 'origin', "${ref}:$ref")
if ((Invoke-Checked git @('-C', $checkout, 'cat-file', '-t', $ref)) -ne 'tag') {
    throw 'The release tag is not annotated.'
}
Invoke-Checked git @('-C', $checkout, 'checkout', '--detach', "${ref}^{commit}")
$release = Get-Content -LiteralPath (Join-Path $checkout 'VERSION.json') -Raw -Encoding utf8 | ConvertFrom-Json
if ($release.version -ne $version -or $release.step -ne $step) {
    throw 'The source release version and step must match the tag.'
}

Push-Location -LiteralPath $checkout
try {
    Invoke-Checked $Python @('packaging/build_native.py')
    Invoke-Checked $Python @('packaging/build_flutter_admin.py', '--web-only')
} finally {
    Pop-Location
}
