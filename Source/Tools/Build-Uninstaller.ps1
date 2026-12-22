# Build the standalone removal utility.
param(
    [string]$Destination = (Join-Path (Split-Path $PSScriptRoot) 'Build-Uninstaller')
)

$ErrorActionPreference = 'Stop'
$source = Split-Path $PSScriptRoot
$compiler = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { throw 'The Windows .NET Framework 4 compiler is required.' }

New-Item -ItemType Directory -Force -Path $Destination | Out-Null
$app = Join-Path $Destination 'Uninstall-ScreenText.exe'
& $compiler /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll `
    "/win32icon:$(Join-Path $source 'App\ScreenText.ico')" `
    "/win32manifest:$(Join-Path $source 'Uninstaller\Uninstaller.manifest')" `
    "/out:$app" (Join-Path $source 'Uninstaller\Uninstaller.cs')
if ($LASTEXITCODE -ne 0) { throw "The compiler failed with exit code $LASTEXITCODE." }

$hash = (Get-FileHash $app -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  Uninstall-ScreenText.exe" | Set-Content -Encoding ascii "$app.sha256"
Write-Output "Utility: $app"
