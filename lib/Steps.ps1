# Each step returns a text detail when done, or $null to mean "not yet, try again next run".
# Steps must be safe to run twice.
function New-JmlStep {
    param([string]$Name, [scriptblock]$Do, [string[]]$After = @(), [string]$Needs = '', [string]$Phase = 'Main')
    [pscustomobject]@{ Name = $Name; Do = $Do; After = $After; Needs = $Needs; Phase = $Phase }
}

function Get-JmlUpn { param($Job)
    if (Get-JmlProp $Job 'Upn') { return $Job.Upn }
    $u = Get-JmlAdUser $Job.Data.EmployeeId
    if (-not $u) { throw "No AD account with EmployeeId $($Job.Data.EmployeeId)" }
    Set-JmlProp $Job 'Upn' $u.UserPrincipalName
    Set-JmlProp $Job 'Sam' $u.SamAccountName
    return $u.UserPrincipalName
}

function Get-JmlManagerMail { param($Job)
    $id = Get-JmlProp $Job.Data 'ManagerId'
    if ($id) { $m = Get-JmlAdUser $id; if ($m) { return $m.UserPrincipalName } }
    return (Get-JmlProp $Job 'ManagerUpn')
}

function Get-JmlSteps {
    param([string]$Type)
    switch ($Type) {
    'Hire' { @(
        New-JmlStep 'AdAccount' { param($j)
            $d = $j.Data
            $u = Get-JmlAdUser $d.EmployeeId
            if ($u -and (Get-JmlProp $j 'CreatedSam') -ne $u.SamAccountName) { throw "PROTECTED: EmployeeId $($d.EmployeeId) already belongs to $($u.SamAccountName) (rehire or duplicate needs a human)" }
            Get-JmlRoleGroups $d.Department $d.Title 'AdGroups' | Out-Null   # fail before creating anything
            if (-not $u) {
                $sam = New-JmlSamAccountName $d.FirstName $d.LastName
                $pw = New-JmlPassword
                Set-JmlProp $j 'CreatedSam' $sam; Save-JmlJob $j
                Set-JmlSecret "initial-$sam" $pw
                $name = "$($d.FirstName) $($d.LastName)"
                if (Get-ADUser -Filter "Name -eq '$($name.Replace("'","''"))'") { $name = "$name ($sam)" }
                New-ADUser -Name $name -DisplayName "$($d.FirstName) $($d.LastName)" -GivenName $d.FirstName -Surname $d.LastName `
                    -SamAccountName $sam -UserPrincipalName "$sam@$($script:Cfg.UpnSuffix)" -EmployeeID $d.EmployeeId `
                    -Department $d.Department -Title $d.Title -Path $script:Cfg.UsersOU -Enabled $true `
                    -AccountPassword (ConvertTo-SecureString $pw -AsPlainText -Force) -ChangePasswordAtLogon $true
                $u = Get-JmlAdUser $d.EmployeeId
            }
            if (Get-JmlProp $d 'ManagerId') {
                $m = Get-JmlAdUser $d.ManagerId
                if ($m) { Set-ADUser $u.SamAccountName -Manager $m.DistinguishedName }
            }
            Set-JmlProp $j 'Upn' $u.UserPrincipalName; Set-JmlProp $j 'Sam' $u.SamAccountName
            Request-JmlSync
            "created $($u.SamAccountName)"
        }
        New-JmlStep 'AdGroups' -After 'AdAccount' { param($j)
            $r = Sync-JmlAdGroups (Get-JmlAdUser $j.Data.EmployeeId) $j.Data.Department $j.Data.Title
            Request-JmlSync; $r
        }
        New-JmlStep 'CloudUser' -After 'AdGroups' -Needs 'Cloud' { param($j)
            $c = Get-JmlCloudUser $j.Upn
            if (-not $c) { Request-JmlSync; return $null }
            Invoke-JmlGraph -Method PATCH -Uri "users/$($c.id)" -Body @{ usageLocation = $script:Cfg.UsageLocation } | Out-Null
            "synced to Entra ($($c.id))"
        }
        New-JmlStep 'CloudLicense' -After 'CloudUser' -Needs 'Cloud' { param($j)
            $c = Get-JmlCloudUser $j.Upn
            if (@($c.assignedLicenses).Count -gt 0) { "licensed" }
        }
        New-JmlStep 'OktaOnboard' -After 'AdAccount' -Needs 'Okta' { param($j)
            $o = Get-JmlOktaUser $j.Upn
            if (-not $o) {
                $o = Invoke-JmlOkta -Method POST -Path 'users?activate=false' -Body @{ profile = @{
                    firstName = $j.Data.FirstName; lastName = $j.Data.LastName; email = $j.Upn; login = $j.Upn
                    department = $j.Data.Department; title = $j.Data.Title; employeeNumber = $j.Data.EmployeeId } }
            }
            $g = Sync-JmlOktaGroups $o.id $j.Data.Department $j.Data.Title
            $status = $o.status
            if ($status -eq 'STAGED') {
                # Activation email goes to the user's mailbox, so wait for the license first.
                if ($script:Cfg.Features.Cloud -and $script:Cfg.Okta.SendActivationEmail -and -not (Get-JmlProp $j.Steps 'CloudLicense')) { return $null }
                $send = "$([bool]$script:Cfg.Okta.SendActivationEmail)".ToLower()
                Invoke-JmlOkta -Method POST -Path "users/$($o.id)/lifecycle/activate?sendEmail=$send" | Out-Null
            }
            "activated; $g"
        }
        New-JmlStep 'Welcome' -After 'AdGroups','CloudLicense','OktaOnboard' { param($j)
            $d = $j.Data
            $body = "Welcome $($d.FirstName)!`r`n`r`nYour sign-in name is $($j.Upn).`r`nDepartment: $($d.Department)  Title: $($d.Title)`r`nIT will give your manager your temporary password separately. You will change it at first sign-in."
            Send-JmlNotice -To $j.Upn, (Get-JmlManagerMail $j) -Subject "Welcome to the team, $($d.FirstName)" -Body $body -EventId $j.EventId
            'welcome sent'
        }
    ) }

    'Change' { @(
        New-JmlStep 'AdUpdate' { param($j)
            $u = Get-JmlAdUser $j.Data.EmployeeId
            if (-not $u) { throw "No AD account with EmployeeId $($j.Data.EmployeeId)" }
            Assert-JmlManageable $u
            if (-not $u.Enabled) { throw "PROTECTED: $($u.SamAccountName) is disabled; a Change will not be applied" }
            # Blank fields in the HR record mean "unchanged".
            $dept  = if ($j.Data.Department) { $j.Data.Department } else { $u.Department }
            $title = if ($j.Data.Title) { $j.Data.Title } else { $u.Title }
            Get-JmlRoleGroups $dept $title 'AdGroups' | Out-Null
            Set-ADUser $u.SamAccountName -Department $dept -Title $title
            if ($j.Data.ManagerId) { $m = Get-JmlAdUser $j.Data.ManagerId; if ($m) { Set-ADUser $u.SamAccountName -Manager $m.DistinguishedName } }
            Set-JmlProp $j 'Upn' $u.UserPrincipalName; Set-JmlProp $j 'Sam' $u.SamAccountName
            Set-JmlProp $j 'Dept' $dept; Set-JmlProp $j 'NewTitle' $title
            Request-JmlSync
            "$($u.Department)/$($u.Title) -> $dept/$title"
        }
        New-JmlStep 'AdGroups' -After 'AdUpdate' { param($j)
            $r = Sync-JmlAdGroups (Get-JmlAdUser $j.Data.EmployeeId) $j.Dept $j.NewTitle
            Request-JmlSync; $r
        }
        New-JmlStep 'CloudVerify' -After 'AdGroups' -Needs 'Cloud' { param($j)
            $c = Get-JmlCloudUser $j.Upn
            if ($c -and $c.department -eq $j.Dept -and $c.jobTitle -eq $j.NewTitle) { 'Entra matches' } else { Request-JmlSync; $null }
        }
        New-JmlStep 'OktaUpdate' -After 'AdUpdate' -Needs 'Okta' { param($j)
            $o = Get-JmlOktaUser $j.Upn
            if (-not $o) { return 'no Okta account' }
            Invoke-JmlOkta -Method POST -Path "users/$($o.id)" -Body @{ profile = @{ department = $j.Dept; title = $j.NewTitle } } | Out-Null
            Sync-JmlOktaGroups $o.id $j.Dept $j.NewTitle
        }
        New-JmlStep 'Notify' -After 'AdGroups','CloudVerify','OktaUpdate' { param($j)
            Send-JmlNotice -To (Get-JmlManagerMail $j) -Subject "Access updated for $($j.Sam)" -Body "$($j.Sam) is now $($j.NewTitle) in $($j.Dept). Group access has been updated." -EventId $j.EventId
            'sent'
        }
    ) }

    'Terminate' { @(
        # ---- Contain: cut access fast. These are independent so one outage cannot block the rest.
        New-JmlStep 'AdDisable' -Phase 'Contain' { param($j)
            $u = Get-JmlAdUser $j.Data.EmployeeId
            if (-not $u) { throw "No AD account with EmployeeId $($j.Data.EmployeeId)" }
            Assert-JmlManageable $u
            Set-JmlProp $j 'Upn' $u.UserPrincipalName; Set-JmlProp $j 'Sam' $u.SamAccountName
            if ($u.manager) { Set-JmlProp $j 'ManagerUpn' (Get-ADUser $u.manager).UserPrincipalName }
            # Snapshot for audit and for undoing a mistake.
            Set-JmlProp $j 'Before' @{ Groups = @(Get-JmlUserGroupNames $u); DN = $u.DistinguishedName; Enabled = [bool]$u.Enabled }
            Save-JmlJob $j
            Disable-ADAccount -Identity $u.SamAccountName
            Request-JmlSync
            "disabled $($u.SamAccountName)"
        }
        New-JmlStep 'AdResetPassword' -Phase 'Contain' -After 'AdDisable' { param($j)
            foreach ($i in 1,2) { Set-ADAccountPassword -Identity $j.Sam -Reset -NewPassword (ConvertTo-SecureString (New-JmlPassword) -AsPlainText -Force) }
            'reset twice'
        }
        New-JmlStep 'CloudBlock' -Phase 'Contain' -After 'AdDisable' -Needs 'Cloud' { param($j)
            $c = Get-JmlCloudUser $j.Upn
            if (-not $c) { return 'no cloud account' }
            Invoke-JmlGraph -Method PATCH -Uri "users/$($c.id)" -Body @{ accountEnabled = $false } | Out-Null
            'sign-in blocked'
        }
        New-JmlStep 'CloudRevoke' -Phase 'Contain' -After 'CloudBlock' -Needs 'Cloud' { param($j)
            $c = Get-JmlCloudUser $j.Upn
            if ($c) { Invoke-JmlGraph -Method POST -Uri "users/$($c.id)/revokeSignInSessions" -Body @{} | Out-Null }
            'refresh tokens revoked'
        }
        New-JmlStep 'OktaDeactivate' -Phase 'Contain' -After 'AdDisable' -Needs 'Okta' { param($j)
            $o = Get-JmlOktaUser $j.Upn
            if (-not $o) { return 'no Okta account' }
            if ($o.status -ne 'DEPROVISIONED') {
                Invoke-JmlOkta -Method DELETE -Path "users/$($o.id)/sessions?oauthTokens=true" | Out-Null
                Invoke-JmlOkta -Method POST -Path "users/$($o.id)/lifecycle/deactivate?sendEmail=false" | Out-Null
            }
            'sessions cleared, deactivated'
        }
        # ---- Complete: reverse the grants.
        New-JmlStep 'Devices' -Phase 'Complete' -After 'CloudBlock' -Needs 'Cloud' { param($j)
            $action = $script:Cfg.Leaver.DeviceAction
            if ($action -eq 'None') { return 'device action disabled in config' }
            $devices = @(Get-JmlManagedDevices $j.Upn)
            $held = @($devices | Where-Object { $script:Cfg.Leaver.ProtectedDevices -contains $_.deviceName })
            $done = @(Get-JmlProp $j 'DevicesSent')
            foreach ($d in $devices) {
                if ($held.deviceName -contains $d.deviceName -or $done -contains $d.id) { continue }
                $verb = if ($action -eq 'Wipe') { 'wipe' } else { 'retire' }
                Invoke-JmlGraph -Method POST -Uri "deviceManagement/managedDevices/$($d.id)/$verb" -Body @{} | Out-Null
                $done += $d.id
                Set-JmlProp $j 'DevicesSent' $done; Save-JmlJob $j
            }
            if ($held.Count) {
                if (-not (Get-JmlProp $j 'HeldAlerted')) {
                    Send-JmlAlert "Protected device(s) not touched: $($held.deviceName -join ', '). Check for a local admin, then remove from ProtectedDevices." $j.EventId
                    Set-JmlProp $j 'HeldAlerted' $true
                }
                return $null
            }
            "$action sent to $($devices.Count) device(s); offline devices act at next check-in"
        }
        New-JmlStep 'AdRemoveRoleGroups' -Phase 'Complete' -After 'AdDisable' { param($j)
            $gone = @(Get-JmlUserGroupNames (Get-JmlAdUser $j.Data.EmployeeId) | Where-Object { $_ -notlike 'SG-Lic-*' })
            foreach ($g in $gone) { Remove-ADGroupMember -Identity $g -Members $j.Sam -Confirm:$false }
            Request-JmlSync; "removed: $($gone -join ', ')"
        }
        # License comes off only after the device command is queued.
        New-JmlStep 'AdRemoveLicenseGroups' -Phase 'Complete' -After 'AdDisable','Devices' { param($j)
            $gone = @(Get-JmlUserGroupNames (Get-JmlAdUser $j.Data.EmployeeId))
            foreach ($g in $gone) { Remove-ADGroupMember -Identity $g -Members $j.Sam -Confirm:$false }
            Request-JmlSync; "removed: $($gone -join ', ')"
        }
        New-JmlStep 'AdMoveToDisabled' -Phase 'Complete' -After 'AdDisable','AdResetPassword','AdRemoveRoleGroups' { param($j)
            $u = Get-JmlAdUser $j.Data.EmployeeId
            Set-ADUser $j.Sam -Clear manager -Description "Terminated $((Get-Date).ToString('yyyy-MM-dd')) by JML $($j.EventId)"
            if (-not $u.DistinguishedName.EndsWith($script:Cfg.DisabledOU, [StringComparison]::OrdinalIgnoreCase)) {
                Move-ADObject -Identity $u.DistinguishedName -TargetPath $script:Cfg.DisabledOU
            }
            Request-JmlSync; 'moved'
        }
        New-JmlStep 'CloudStripAccess' -Phase 'Complete' -After 'CloudBlock','Devices' -Needs 'Cloud' { param($j)
            $c = Get-JmlCloudUser $j.Upn
            if (-not $c) { return 'no cloud account' }
            $groups = @((Invoke-JmlGraph -Uri "users/$($c.id)/memberOf/microsoft.graph.group?`$select=id,displayName,onPremisesSyncEnabled,groupTypes").value)
            foreach ($g in $groups) {
                if ($g.onPremisesSyncEnabled -or $g.groupTypes -contains 'DynamicMembership') { continue }
                try { Invoke-JmlGraph -Method DELETE -Uri "groups/$($g.id)/members/$($c.id)/`$ref" -AllowNotFound | Out-Null }
                catch { Send-JmlAlert "Remove '$($g.displayName)' by hand: $($_.Exception.Message)" $j.EventId }
            }
            $direct = @($c.licenseAssignmentStates | Where-Object { $_ -and -not $_.assignedByGroup } | ForEach-Object { $_.skuId } | Select-Object -Unique)
            if ($direct.Count) { Invoke-JmlGraph -Method POST -Uri "users/$($c.id)/assignLicense" -Body @{ addLicenses = @(); removeLicenses = $direct } | Out-Null }
            "cloud groups removed; $($direct.Count) direct license(s) removed"
        }
        New-JmlStep 'Verify' -Phase 'Complete' -After 'AdResetPassword','CloudRevoke','OktaDeactivate','AdRemoveLicenseGroups','AdMoveToDisabled','CloudStripAccess' { param($j)
            $u = Get-JmlAdUser $j.Data.EmployeeId
            if ($u.Enabled -or @(Get-JmlUserGroupNames $u).Count) { throw 'AD account is still enabled or still has groups' }
            if ($script:Cfg.Features.Cloud) {
                $c = Get-JmlCloudUser $j.Upn
                if ($c -and ($c.accountEnabled -or @($c.assignedLicenses).Count)) { Request-JmlSync; return $null }
            }
            if ($script:Cfg.Features.Okta) {
                $o = Get-JmlOktaUser $j.Upn
                if ($o -and $o.status -ne 'DEPROVISIONED') { throw "Okta status is $($o.status)" }
            }
            Send-JmlNotice -To (Get-JmlProp $j 'ManagerUpn'), $script:Cfg.Mail.Admin -Subject "Offboarding complete: $($j.Sam)" -Body "All access for $($j.Sam) has been removed and verified." -EventId $j.EventId
            'verified'
        }
    ) }
    }
}
