# Shows a new hire's temporary password once, then deletes it.  .\Get-InitialPassword.ps1 -Sam pshah
param([Parameter(Mandatory)][string]$Sam, [string]$Base = (Split-Path $PSScriptRoot))
. "$Base\lib\Common.ps1"; Initialize-Jml -ConfigPath "$Base\config\jml.config.json"
Get-JmlSecret "initial-$Sam"
Remove-Item (Join-Path $script:Dir.secrets "initial-$Sam.bin")
