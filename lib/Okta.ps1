function Invoke-JmlOkta {
    param([string]$Method = 'GET', [string]$Path, $Body, [switch]$AllowNotFound)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $p = @{ Method = $Method; Uri = "$($script:Cfg.Okta.OrgUrl)/api/v1/$Path"
            Headers = @{ Authorization = "SSWS $(Get-JmlSecret 'okta-token')"; Accept = 'application/json' } }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 6); $p.ContentType = 'application/json' }
    try { return Invoke-RestMethod @p }
    catch {
        if ($AllowNotFound -and "$_ $($_.Exception.Message)" -match '404|E0000007|Not Found') { return $null }
        throw
    }
}

function Get-JmlOktaUser { param([string]$Login)
    Invoke-JmlOkta -Path "users/$([uri]::EscapeDataString($Login))" -AllowNotFound
}

function Get-JmlOktaGroupId { param([string]$Name)
    $g = @(Invoke-JmlOkta -Path "groups?q=$([uri]::EscapeDataString($Name))") | ForEach-Object { $_ } |
         Where-Object { $_.profile.name -eq $Name } | Select-Object -First 1
    if (-not $g) { $g = Invoke-JmlOkta -Method POST -Path 'groups' -Body @{ profile = @{ name = $Name; description = 'Managed by JML' } } }
    return $g.id
}

function Sync-JmlOktaGroups { param([string]$UserId, [string]$Department, [string]$Title)
    $want = Get-JmlRoleGroups $Department $Title 'OktaGroups'
    $managed = Get-JmlManagedGroups 'OktaGroups'
    $have = @(Invoke-JmlOkta -Path "users/$UserId/groups") | ForEach-Object { $_ } | ForEach-Object { $_.profile.name }
    foreach ($n in $want) { if ($have -notcontains $n) { Invoke-JmlOkta -Method PUT -Path "groups/$(Get-JmlOktaGroupId $n)/users/$UserId" | Out-Null } }
    foreach ($n in $have) { if ($managed -contains $n -and $want -notcontains $n) { Invoke-JmlOkta -Method DELETE -Path "groups/$(Get-JmlOktaGroupId $n)/users/$UserId" | Out-Null } }
    return "groups: $($want -join ', ')"
}
