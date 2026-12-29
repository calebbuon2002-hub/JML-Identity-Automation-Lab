# Microsoft Graph via REST; only the Microsoft.Graph.Authentication module is needed.
function Connect-JmlGraph {
    if (-not $script:Cfg.Features.Cloud) { return }
    Connect-MgGraph -TenantId $script:Cfg.Graph.TenantId -ClientId $script:Cfg.Graph.ClientId -CertificateThumbprint $script:Cfg.Graph.CertThumbprint -NoWelcome
}

function Invoke-JmlGraph {
    param([string]$Method = 'GET', [string]$Uri, $Body, [switch]$AllowNotFound)
    $p = @{ Method = $Method; Uri = "https://graph.microsoft.com/v1.0/$Uri"; OutputType = 'PSObject' }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 8); $p.ContentType = 'application/json' }
    try { return Invoke-MgGraphRequest @p }
    catch {
        if ($AllowNotFound -and "$_" -match '404|NotFound|ResourceNotFound') { return $null }
        throw
    }
}

function Get-JmlCloudUser { param([string]$Upn)
    Invoke-JmlGraph -Uri "users/$([uri]::EscapeDataString($Upn))?`$select=id,accountEnabled,department,jobTitle,assignedLicenses,licenseAssignmentStates,userPrincipalName" -AllowNotFound
}

function Get-JmlManagedDevices { param([string]$Upn)
    $filter = [uri]::EscapeDataString("userPrincipalName eq '$($Upn.Replace("'","''"))'")
    @((Invoke-JmlGraph -Uri "deviceManagement/managedDevices?`$filter=$filter").value)
}

function Send-JmlMail { param([string[]]$To, [string]$Subject, [string]$Body)
    $msg = @{ message = @{ subject = $Subject; body = @{ contentType = 'Text'; content = $Body }
              toRecipients = @($To | ForEach-Object { @{ emailAddress = @{ address = $_ } } }) } }
    Invoke-JmlGraph -Method POST -Uri "users/$($script:Cfg.Mail.Sender)/sendMail" -Body $msg | Out-Null
}
