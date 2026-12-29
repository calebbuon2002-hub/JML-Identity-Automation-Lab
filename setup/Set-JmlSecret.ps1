# Stores the Okta API token encrypted on this server.  Run elevated:  .\Set-JmlSecret.ps1
param([string]$Name = 'okta-token', [string]$Base = (Split-Path $PSScriptRoot))
. "$Base\lib\Common.ps1"; Initialize-Jml -ConfigPath "$Base\config\jml.config.json"
$s = Read-Host "Paste value for $Name" -AsSecureString
Set-JmlSecret $Name ([Net.NetworkCredential]::new('', $s).Password)
'Saved.'
