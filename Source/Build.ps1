param(
    [string]$WixBin,
    [string]$Destination = (Join-Path $PSScriptRoot 'Build')
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

function Invoke-BuildTool([string]$Tool, [string[]]$Arguments) {
    & $Tool @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$(Split-Path $Tool -Leaf) failed with exit code $LASTEXITCODE."
    }
}

$Destination = [IO.Path]::GetFullPath($Destination)
$packageFolder = Join-Path $Destination 'obj'
$portable = Join-Path $Destination 'Portable'
New-Item -ItemType Directory -Force -Path $Destination, $packageFolder, $portable | Out-Null

$compiler = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) {
    throw 'The Windows .NET Framework 4 compiler is required.'
}

$metadata = Join-Path $env:windir 'System32\WinMetadata'
$references = foreach ($name in 'Windows.Foundation', 'Windows.Globalization', 'Windows.Graphics', 'Windows.Media', 'Windows.Storage') {
    '/r:' + (Join-Path $metadata ($name + '.winmd'))
}
$gac = Join-Path $env:windir 'Microsoft.NET\assembly\GAC_MSIL'
foreach ($name in 'System.Runtime.WindowsRuntime', 'System.Runtime', 'System.Runtime.InteropServices.WindowsRuntime', 'System.ObjectModel') {
    $assembly = Get-ChildItem (Join-Path $gac $name) -Recurse -Filter ($name + '.dll') |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $assembly) {
        throw "The .NET Framework reference $name was not found."
    }
    $references += '/r:' + $assembly.FullName
}

$appFolder = Join-Path $PSScriptRoot 'App'
$installerFolder = Join-Path $PSScriptRoot 'Installer'
$icon = Join-Path $appFolder 'ScreenText.ico'
$app = Join-Path $portable 'ScreenText.exe'
$files = (Get-ChildItem -LiteralPath $appFolder -Filter '*.cs').FullName
$common = @('/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/codepage:65001',
    '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll', "/win32icon:$icon")
$arguments = $common + @("/out:$app", ('/win32manifest:' + (Join-Path $appFolder 'App.manifest'))) +
    $references + $files
Invoke-BuildTool $compiler $arguments

if (-not $WixBin -and $env:WIX) {
    $WixBin = Join-Path $env:WIX 'bin'
}
if (-not $WixBin) {
    throw 'Pass -WixBin with the path to the unpacked WiX 3.14.1 binaries to build Setup.exe.'
}

$object = Join-Path $packageFolder 'ScreenText.wixobj'
$msi = Join-Path $packageFolder 'ScreenText.msi'
Invoke-BuildTool (Join-Path $WixBin 'candle.exe') @(
    '-nologo', '-arch', 'x64', "-dAppExe=$app", "-dAppIcon=$icon",
    '-out', $object, (Join-Path $installerFolder 'Product.wxs')
)
Invoke-BuildTool (Join-Path $WixBin 'light.exe') @('-nologo', '-out', $msi, $object)

$setup = Join-Path $Destination 'Setup.exe'
$payload = Join-Path $installerFolder 'Payload'
$payloadLive = Join-Path $payload 'live'
$payloadFiles = @(
    @{ Source = Join-Path $payload 'payload.ps1'; Resource = 'Payload.ps1' },
    @{ Source = Join-Path $payloadLive 'entry.conf'; Resource = 'LiveEntry' },
    @{ Source = Join-Path $payloadLive 'auto.sh'; Resource = 'LiveAuto.sh' },
    @{ Source = Join-Path $payloadLive 'plan.py'; Resource = 'LivePlan.py' }
)
foreach ($item in $payloadFiles) {
    if (-not (Test-Path -LiteralPath $item.Source)) {
        throw "Missing payload file $($item.Source)."
    }
}
# The live files must reach Linux with LF line endings.
foreach ($text in @($payloadFiles[1].Source, $payloadFiles[2].Source, $payloadFiles[3].Source)) {
    $data = [IO.File]::ReadAllText($text)
    [IO.File]::WriteAllText($text, ($data -replace "`r`n", "`n"), [Text.UTF8Encoding]::new($false))
}
# Windows PowerShell needs the byte order mark to read the Cyrillic log lines back.
$payloadFile = $payloadFiles[0].Source
$payloadText = [IO.File]::ReadAllText($payloadFile)
[IO.File]::WriteAllText($payloadFile, $payloadText, [Text.UTF8Encoding]::new($true))
$resources = @('/resource:' + $msi + ',ScreenText.msi') +
    @(foreach ($item in $payloadFiles) { '/resource:' + $item.Source + ',' + $item.Resource })
$arguments = $common + @("/out:$setup") + $resources +
    @(('/win32manifest:' + (Join-Path $installerFolder 'Setup.manifest')), (Join-Path $installerFolder 'Setup.cs'))
Invoke-BuildTool $compiler $arguments

Write-Output "Portable: $app"
Write-Output "Setup: $setup"
