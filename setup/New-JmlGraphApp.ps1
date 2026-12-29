<# Creates the app registration used by the engine (certificate auth, no client secret).
   Run once, elevated, on the server that runs the engine. Sign in as a Global Administrator. #>
param([string]$Name = 'JML-Automation', [string]$Base = (Split-Path $PSScriptRoot))
$ErrorActionPreference = 'Stop'
Connect-MgGraph -Scopes 'Application.ReadWrite.All','AppRoleAssignment.ReadWrite.All' -NoWelcome
function G { param($Method, $Uri, $Body)
    $p = @{ Method = $Method; Uri = "https://graph.microsoft.com/v1.0/$Uri"; OutputType = 'PSObject' }
    if ($Body) { $p.Body = $Body | ConvertTo-Json -Depth 8; $p.ContentType = 'application/json' }
    Invoke-MgGraphRequest @p }

if ((G GET "applications?`$filter=displayName eq '$Name'").value) { throw "$Name already exists. Delete it in Entra or use -Name." }
$cert = New-SelfSignedCertificate -Subject "CN=$Name" -CertStoreLocation Cert:\LocalMachine\My -KeyExportPolicy NonExportable -KeySpec Signature -NotAfter (Get-Date).AddMonths(12)
$app = G POST applications @{ displayName = $Name; signInAudience = 'AzureADMyOrg'
    keyCredentials = @(@{ type = 'AsymmetricX509Cert'; usage = 'Verify'; key = [Convert]::ToBase64String($cert.RawData) }) }
$sp = G POST servicePrincipals @{ appId = $app.appId }
$graph = (G GET "servicePrincipals?`$filter=appId eq '00000003-0000-0000-c000-000000000000'").value[0]
Start-Sleep 15
foreach ($perm in 'User.ReadWrite.All','User.EnableDisableAccount.All','User.RevokeSessions.All','Group.Read.All','GroupMember.ReadWrite.All',
                  'DeviceManagementManagedDevices.Read.All','DeviceManagementManagedDevices.PrivilegedOperations.All','Mail.Send') {
    $role = $graph.appRoles | Where-Object value -eq $perm
    G POST "servicePrincipals/$($sp.id)/appRoleAssignments" @{ principalId = $sp.id; resourceId = $graph.id; appRoleId = $role.id } | Out-Null
    Write-Host "granted $perm"
}
$path = "$Base\config\jml.config.json"
$cfg = Get-Content $path -Raw | ConvertFrom-Json
$cfg.Graph.TenantId = (Get-MgContext).TenantId; $cfg.Graph.ClientId = $app.appId; $cfg.Graph.CertThumbprint = $cert.Thumbprint
$cfg | ConvertTo-Json -Depth 8 | Set-Content $path
Write-Host 'Config updated. Set Features.Cloud to true when ready.'
