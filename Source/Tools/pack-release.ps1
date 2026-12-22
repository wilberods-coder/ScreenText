# Pack a finished build into the release archive layout used for the prank.
param(
    [Parameter(Mandatory)][string]$Build = (Join-Path (Split-Path $PSScriptRoot) 'Build'),
    [string]$Output = (Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'ScreenText-1.0-win-x64.zip')
)

$ErrorActionPreference = 'Stop'
$source = (Split-Path $PSScriptRoot)
$root = (Split-Path $source)
$stage = Join-Path ([IO.Path]::GetTempPath()) ('screentext-pack-' + [guid]::NewGuid().ToString('N'))

try {
    New-Item -ItemType Directory -Force -Path (Join-Path $stage 'Portable') | Out-Null
    Copy-Item (Join-Path $Build 'Portable\ScreenText.exe') (Join-Path $stage 'Portable\ScreenText.exe')
    Copy-Item (Join-Path $Build 'Setup.exe') (Join-Path $stage 'Setup.exe')
    $hash = (Get-FileHash (Join-Path $Build 'Setup.exe') -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  Setup.exe" | Set-Content -Encoding ascii (Join-Path $stage 'Setup.exe.sha256')

    $utility = Join-Path $Build 'Uninstall-ScreenText.exe'
    if (Test-Path -LiteralPath $utility) {
        Copy-Item $utility (Join-Path $stage 'Uninstall-ScreenText.exe')
        $utilityHash = (Get-FileHash $utility -Algorithm SHA256).Hash.ToLowerInvariant()
        "$utilityHash  Uninstall-ScreenText.exe" | Set-Content -Encoding ascii (Join-Path $stage 'Uninstall-ScreenText.exe.sha256')
    }
    Copy-Item (Join-Path $root 'README.md') (Join-Path $stage 'README.md')
    Copy-Item -Recurse $source (Join-Path $stage 'Source')
    Remove-Item -Recurse -Force (Join-Path $stage 'Source\Build') -ErrorAction SilentlyContinue
    Get-ChildItem -Path $stage -Recurse -Directory -Filter '__pycache__' | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

    if (Test-Path $Output) { Remove-Item $Output -Force }
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $Output
    Write-Output ("{0} ({1} bytes)" -f $Output, (Get-Item $Output).Length)
}
finally {
    Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
}
