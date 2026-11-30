# Lints every production script and test file; the shared setup and lint live in runner-common.ps1.
. (Join-Path -Path $PSScriptRoot -ChildPath 'runner-common.ps1')
$null = Initialize-Runner
Invoke-Lint
