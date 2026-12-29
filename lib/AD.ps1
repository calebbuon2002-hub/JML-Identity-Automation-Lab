function Get-JmlAdUser {
    param([string]$EmployeeId)
    if ($EmployeeId -notmatch '^[A-Za-z0-9-]{1,16}$') { throw "Invalid EmployeeId '$EmployeeId'" }
    $found = @(Get-ADUser -Filter "employeeID -eq '$EmployeeId'" -Properties employeeID,department,title,manager,memberOf,adminCount,mail)
    if ($found.Count -gt 1) { throw "EmployeeId $EmployeeId matches $($found.Count) accounts" }
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

# Never let an HR record touch admin, service or out-of-scope accounts.
function Assert-JmlManageable {
    param($User)
    if ($script:Cfg.Safety.ProtectedAccounts -contains $User.SamAccountName) { throw "PROTECTED: $($User.SamAccountName) is on the protected list" }
    if ((Get-JmlProp $User 'adminCount') -eq 1) { throw "PROTECTED: $($User.SamAccountName) has adminCount=1" }
    if (-not $User.DistinguishedName.EndsWith($script:Cfg.UsersOU, [StringComparison]::OrdinalIgnoreCase)) {
        throw "PROTECTED: $($User.SamAccountName) is outside $($script:Cfg.UsersOU)"
    }
}

function Get-JmlRoleGroups {
    param([string]$Department, [string]$Title, [ValidateSet('AdGroups','OktaGroups')][string]$Kind)
    $dept = Get-JmlProp $script:Roles.Departments $Department
    if (-not $dept) { throw "Department '$Department' is not defined in roles.json" }
    $list = @($script:Roles.Baseline.$Kind) + @($dept.$Kind)
    $t = Get-JmlProp $script:Roles.Titles $Title
    if ($t) { $list += @($t.$Kind) }
    return @($list | Where-Object { $_ } | Select-Object -Unique)
}

function Get-JmlManagedGroups {
    param([ValidateSet('AdGroups','OktaGroups')][string]$Kind)
    $all = @($script:Roles.Baseline.$Kind)
    foreach ($section in $script:Roles.Departments, $script:Roles.Titles) {
        foreach ($p in $section.PSObject.Properties) { $all += @($p.Value.$Kind) }
    }
    return @($all | Where-Object { $_ } | Select-Object -Unique)
}

function Get-JmlUserGroupNames {
    param($User)
    return @(Get-ADPrincipalGroupMembership -Identity $User.SamAccountName | ForEach-Object { $_.Name } | Where-Object { $_ -ne 'Domain Users' })
}

# Makes managed group membership match the role. Unmanaged groups are left alone.
function Sync-JmlAdGroups {
    param($User, [string]$Department, [string]$Title)
    $want = Get-JmlRoleGroups $Department $Title 'AdGroups'
    $managed = Get-JmlManagedGroups 'AdGroups'
    $have = Get-JmlUserGroupNames $User
    $add = @($want | Where-Object { $have -notcontains $_ })
    $remove = @($have | Where-Object { $managed -contains $_ -and $want -notcontains $_ })
    foreach ($g in $add)    { Add-ADGroupMember -Identity $g -Members $User.SamAccountName }
    foreach ($g in $remove) { Remove-ADGroupMember -Identity $g -Members $User.SamAccountName -Confirm:$false }
    return "added: $($add -join ', '); removed: $($remove -join ', ')"
}

function New-JmlSamAccountName {
    param([string]$First, [string]$Last)
    $base = (($First.Substring(0,1) + $Last).Normalize('FormD') -replace '[^a-zA-Z0-9]', '').ToLower()
    if ($base.Length -gt 18) { $base = $base.Substring(0,18) }
    $sam = $base; $i = 1
    while (Get-ADUser -Filter "sAMAccountName -eq '$sam'") { $i++; $sam = "$base$i" }
    return $sam
}

function Start-JmlSync {
    $flag = Join-Path $script:Root 'data/sync.pending'
    if (-not (Test-Path $flag)) { return }
    try {
        Import-Module ADSync -ErrorAction SilentlyContinue
        Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction Stop | Out-Null
        Remove-Item $flag
        Write-JmlLog 'Delta sync started'
    } catch { Write-JmlLog "Delta sync not started (will retry): $($_.Exception.Message)" 'WARN' }
}

function Request-JmlSync { Set-Content (Join-Path $script:Root 'data/sync.pending') (Get-Date).ToString('s') }
