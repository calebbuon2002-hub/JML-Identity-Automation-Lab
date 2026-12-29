# Offline end-to-end test with fake AD / Graph / Okta. Touches nothing real.  .\tests\Test-Jml.ps1
$base = Split-Path $PSScriptRoot
$root = Join-Path ([IO.Path]::GetTempPath()) "jmltest-$([guid]::NewGuid().ToString('N'))"
$cfgDir = Join-Path $root 'config'; New-Item -ItemType Directory -Force $cfgDir | Out-Null
Copy-Item "$base/config/roles.json" $cfgDir
$cfg = Get-Content "$base/config/jml.config.example.json" -Raw | ConvertFrom-Json
$cfg.Features.Cloud = $true; $cfg.Features.Okta = $true; $cfg.Features.Mail = $true
$cfg | ConvertTo-Json -Depth 8 | Set-Content "$cfgDir/jml.config.json"

$global:AD = @{}; $global:Cloud = @{}; $global:Okta = @{}; $global:Calls = New-Object Collections.ArrayList
$global:Devices = @{}
function global:Get-ADUser { param($Identity, $Filter, $Properties)
    if ($Identity) { return $global:AD.Values | Where-Object { $_.DistinguishedName -eq $Identity -or $_.SamAccountName -eq $Identity } }
    if ($Filter -match "^(\w+) -eq '(.*)'$") { $k = $matches[1]; $v = $matches[2]; return $global:AD.Values | Where-Object { $_.$k -eq $v } } }
function global:New-ADUser { param($Name,$DisplayName,$GivenName,$Surname,$SamAccountName,$UserPrincipalName,$EmployeeID,$Department,$Title,$Path,$Enabled,$AccountPassword,$ChangePasswordAtLogon)
    $global:AD[$SamAccountName] = [pscustomobject]@{ Name=$Name; SamAccountName=$SamAccountName; UserPrincipalName=$UserPrincipalName; employeeID=$EmployeeID
        department=$Department; title=$Title; Enabled=$true; DistinguishedName="CN=$Name,$Path"; manager=$null; adminCount=$null; memberOf=@(); groups=(New-Object Collections.ArrayList) } }
function global:Set-ADUser { param([Parameter(Position=0)]$Identity,$Manager,$Department,$Title,$Clear,$Description)
    $u=$global:AD[$Identity]; if ($Manager) {$u.manager=$Manager}; if ($Department) {$u.department=$Department}; if ($Title) {$u.title=$Title}; if ($Clear) {$u.manager=$null} }
function global:Get-ADPrincipalGroupMembership { param($Identity) $global:AD[$Identity].groups | ForEach-Object { [pscustomobject]@{Name=$_} } }
function global:Add-ADGroupMember { param($Identity,$Members) [void]$global:AD[$Members].groups.Add($Identity) }
function global:Remove-ADGroupMember { param($Identity,$Members,[switch]$Confirm) $global:AD[$Members].groups.Remove($Identity) }
function global:Disable-ADAccount { param($Identity) $global:AD[$Identity].Enabled=$false }
function global:Set-ADAccountPassword { param($Identity,[switch]$Reset,$NewPassword) [void]$global:Calls.Add("pwreset $Identity") }
function global:Move-ADObject { param($Identity,$TargetPath) $u=$global:AD.Values | Where-Object DistinguishedName -eq $Identity; $u.DistinguishedName="CN=$($u.Name),$TargetPath" }
function global:Start-ADSyncSyncCycle { param($PolicyType)
    foreach ($u in $global:AD.Values) {
        $c = $global:Cloud[$u.UserPrincipalName]
        if (-not $c) { $c = [pscustomobject]@{ id="c-$($u.SamAccountName)"; accountEnabled=$true; department=''; jobTitle=''; assignedLicenses=@(); licenseAssignmentStates=@(); userPrincipalName=$u.UserPrincipalName }; $global:Cloud[$u.UserPrincipalName]=$c }
        $c.accountEnabled=$u.Enabled; $c.department=$u.department; $c.jobTitle=$u.title
        $c.assignedLicenses = @(if ($u.groups -contains 'SG-Lic-M365BP') { 'sku' }) } }
function global:Connect-MgGraph { }
function global:Invoke-MgGraphRequest { param($Method,$Uri,$Body,$OutputType,$ContentType)
    $p = [uri]::UnescapeDataString(($Uri -replace '^https://graph.microsoft.com/v1.0/'))
    [void]$global:Calls.Add("graph $Method $p")
    if ($p -match '^users/([^/?]+@[^/?]+)\?') { if ($global:Cloud[$matches[1]]) { return $global:Cloud[$matches[1]] } else { throw '404 NotFound' } }
    if ($p -match "managedDevices\?.*'(.+)'") { return [pscustomobject]@{ value = @($global:Devices[$matches[1]] | Where-Object { $_ }) } }
    if ($Method -eq 'PATCH' -and $Body -match '"accountEnabled":\s*false') { ($global:Cloud.Values | Where-Object id -eq ($p -replace 'users/')).accountEnabled=$false }
    return [pscustomobject]@{ value = @() } }
function global:Invoke-RestMethod { param($Method,$Uri,$Headers,$Body,$ContentType)
    $p = [uri]::UnescapeDataString(($Uri -replace '^.*?/api/v1/'))
    [void]$global:Calls.Add("okta $Method $p")
    if ($global:OktaDown) { throw 'Okta unreachable' }
    if ($Method -eq 'GET' -and $p -match '^users/([^/]+@[^/]+)$') { if ($global:Okta[$matches[1]]) { return $global:Okta[$matches[1]] } else { throw '404 Not Found' } }
    if ($p -eq 'users?activate=false') { $l=($Body|ConvertFrom-Json).profile.login; $global:Okta[$l]=[pscustomobject]@{id="o-$l";status='STAGED'}; return $global:Okta[$l] }
    if ($p -match '^users/o-(.+)/lifecycle/(activate|deactivate)') { $global:Okta[$matches[1]].status = if ($matches[2] -eq 'activate') {'PROVISIONED'} else {'DEPROVISIONED'} }
    if ($p -like 'groups?q=*') { return [pscustomobject]@{ id="g-$($p.Substring(9))"; profile=[pscustomobject]@{ name=$p.Substring(9) } } } }

# DPAPI is Windows-only: stub secrets for the test run.
$common = Get-Content "$base/lib/Common.ps1" -Raw
$work = Join-Path $root 'app'; Copy-Item $base $work -Recurse
Add-Content "$work/lib/Common.ps1" "`nfunction Set-JmlSecret { param(`$Name,`$Plain) }`nfunction Get-JmlSecret { param(`$Name) 'fake' }"

function Run { & "$work/Invoke-Jml.ps1" -ConfigPath "$cfgDir/jml.config.json" -Root $root 6>$null }
function Drop($rows) { $rows | Export-Csv "$root/data/inbox/t$([guid]::NewGuid().ToString('N')).csv" -NoTypeInformation }
function Ev($id,$type,$emp,$f='',$l='',$d='',$t='') { [pscustomobject]@{EventId=$id;EventType=$type;EmployeeId=$emp;FirstName=$f;LastName=$l;Department=$d;Title=$t;ManagerId='';EffectiveDate=''} }
function Job($id) { Get-Content "$root/data/state/$id.json" -Raw | ConvertFrom-Json }
$global:fail = 0
function Check($name,$cond) { if ($cond) { Write-Host "PASS  $name" } else { Write-Host "FAIL  $name"; $global:fail++ } }

Run
Drop (Ev H1 Hire E2001 Priya Shah IT 'IT Manager'); Run; Run; Run
$u = $global:AD['pshah']
Check 'joiner creates AD account' ($u -and $u.Enabled)
Check 'joiner assigns role groups' ($u.groups -contains 'SG-Dept-IT' -and $u.groups -contains 'SG-Role-Managers' -and $u.groups -contains 'SG-Lic-M365BP')
Check 'joiner activates Okta' ($global:Okta[$u.UserPrincipalName].status -eq 'PROVISIONED')
Check 'joiner job completes' ((Job H1).Status -eq 'Done')
Check 'welcome sent' ([bool]($global:Calls -match 'sendMail'))

Drop (Ev M1 Change E2001 '' '' Sales 'Account Executive'); Run; Run
Check 'mover swaps groups' ($u.groups -contains 'SG-Dept-Sales' -and $u.groups -notcontains 'SG-Dept-IT' -and $u.groups -notcontains 'SG-Role-Managers')
Check 'mover job completes' ((Job M1).Status -eq 'Done')

$global:Devices[$u.UserPrincipalName] = [pscustomobject]@{ id='d1'; deviceName='LAPTOP9' }
$global:OktaDown = $true
Drop (Ev L1 Terminate E2001); Run
Check 'Okta outage does not block AD disable' (-not $u.Enabled)
Check 'Okta outage does not block cloud block' (-not $global:Cloud[$u.UserPrincipalName].accountEnabled)
Check 'job stays open while Okta is down' ((Job L1).Status -eq 'Pending')
$global:OktaDown = $false; Run; Run
Check 'leaver deactivates Okta' ($global:Okta[$u.UserPrincipalName].status -eq 'DEPROVISIONED')
Check 'leaver strips all groups' ($u.groups.Count -eq 0)
Check 'leaver moves to Disabled OU' ($u.DistinguishedName -like '*OU=Disabled*')
Check 'leaver retires device once' (@($global:Calls -match 'd1/retire').Count -eq 1)
Check 'leaver job verified' ((Job L1).Status -eq 'Done')

$before = $global:AD.Count
Drop (Ev H2 Hire E2002 Sam Lee Astrology Wizard); Run
Check 'unknown department creates nothing' ($global:AD.Count -eq $before)

New-ADUser -Name 'Administrator' -SamAccountName Administrator -UserPrincipalName 'a@x' -EmployeeID E9 -Path $cfg.UsersOU
Drop (Ev L2 Terminate E9); Run
Check 'protected account is held' ($global:AD['Administrator'].Enabled -and (Job L2).Status -eq 'Held')

Drop @((Ev B1 Terminate E1), (Ev B2 Terminate E2), (Ev B3 Terminate E3), (Ev B4 Terminate E4)); Run
Check 'mass termination is held' ((Job B1).Status -eq 'Held' -and (Job B4).Status -eq 'Held')

foreach ($i in 1..4) { Drop (Ev "F$i" Terminate "E50$i") }; Run
Check 'mass termination across separate files is held' (@(1..4 | Where-Object { (Job "F$_").Status -eq 'Held' }).Count -eq 4)

$global:OktaDown = $true; Drop (Ev H3 Hire E2003 Ana Diaz HR Recruiter); Run
Drop (Ev L3 Terminate E2003); Run; $global:OktaDown = $false; Run; Run
Check 'termination cancels a half-finished hire' ((Job H3).Status -eq 'Cancelled' -and -not $global:AD['adiaz'].Enabled -and $global:AD['adiaz'].groups.Count -eq 0)

$old = Ev S1 Terminate E404; Drop $old; Run
$j = Job S1; $j.ClockStart = (Get-Date).AddHours(-5).ToString('o'); $j | ConvertTo-Json -Depth 8 | Set-Content "$root/data/state/S1.json"; Run
Check 'SLA breach is recorded' (@((Job S1).Breached).Count -eq 2)

Remove-Item $root -Recurse -Force
Write-Host "`n$($global:fail) failure(s)"
