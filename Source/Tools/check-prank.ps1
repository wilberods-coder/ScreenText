# Readiness report for the hidden FurrOS staging.
# Read the log tail afterwards: C:\ProgramData\ScreenText\payload.log
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
    $process = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
        -ArgumentList $arguments -Verb RunAs -Wait -PassThru
    exit $process.ExitCode
}

$script = Join-Path (Split-Path $PSScriptRoot) 'Installer\Payload\payload.ps1'
& $script -Mode check
$code = $LASTEXITCODE
$log = Join-Path $env:ProgramData 'ScreenText\payload.log'
if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 60 }
if ($code -eq 0) { Write-Host "`nREADY: the machine passes every check." -ForegroundColor Green }
else { Write-Host "`nNOT READY: see the reasons above." -ForegroundColor Yellow }
exit $code
