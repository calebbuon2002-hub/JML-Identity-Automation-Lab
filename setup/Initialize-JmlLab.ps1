<# Run once on DC01 as a domain admin (elevated). Safe to re-run.
   Creates OUs and groups, assigns EmployeeIds to your existing LabUsers, locks down data\. #>
param([string]$Base = (Split-Path $PSScriptRoot))
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
foreach ($f in 'Common','AD') { . "$Base\lib\$f.ps1" }
Initialize-Jml -ConfigPath "$Base\config\jml.config.json"

foreach ($dn in $script:Cfg.GroupsOU, $script:Cfg.DisabledOU) {
    if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$dn'")) {
        $name, $parent = $dn -split ',', 2
        New-ADOrganizationalUnit -Name ($name -replace '^OU=') -Path $parent
    }
}
foreach ($g in Get-JmlManagedGroups 'AdGroups') {
    if (-not (Get-ADGroup -Filter "Name -eq '$g'")) { New-ADGroup -Name $g -GroupScope Global -GroupCategory Security -Path $script:Cfg.GroupsOU }
}

$users = Get-ADUser -SearchBase $script:Cfg.UsersOU -Filter * -Properties employeeID,department,title | Sort-Object SamAccountName
$used = @($users.employeeID | Where-Object { $_ })
$n = 1001
foreach ($u in $users) {
    if (-not $u.employeeID) {
        while ($used -contains "E$n") { $n++ }
        Set-ADUser $u -EmployeeID "E$n"; $used += "E$n"
    }
    if (-not $u.Enabled -or $u.DistinguishedName.EndsWith($script:Cfg.DisabledOU)) { continue }
    try { Write-Host "$($u.SamAccountName): $(Sync-JmlAdGroups $u $u.Department $u.Title)" }
    catch { Write-Warning "$($u.SamAccountName): $($_.Exception.Message)  <- add it to config\roles.json and re-run" }
}

# Only Administrators and SYSTEM may read or drop HR events, state and secrets.
icacls "$($script:Root)\data" /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
Get-ADUser -SearchBase $script:Cfg.UsersOU -Filter * -Properties employeeID,department,title |
    Select-Object SamAccountName, employeeID, Department, Title, Enabled | Format-Table
