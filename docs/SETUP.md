# Setup guide

```
New-HrisEvent.ps1 → data\inbox\*.csv → Invoke-Jml.ps1 (every 2 min)
                                        ├─ AD: account, groups, disable, Disabled OU
                                        ├─ Entra Connect delta sync
                                        ├─ Graph: license check, block, revoke, retire, mail
                                        └─ Okta API: create, activate, groups, deactivate
                                      data\state (audit trail)  data\logs  data\outbox
```

## SLA (edit in config\jml.config.json)
| Event | Target | Clock starts |
|---|---|---|
| Leaver: contain (AD disable, password reset, cloud block, token revoke, Okta off) | 15 min | later of effective date or receipt |
| Leaver: complete (groups, licenses, device, Disabled OU, verified) | 4 h | same |
| Mover | 4 h | same |
| Joiner | 2 h | same (the start date; set an earlier EffectiveDate to pre-provision) |

"Contain" means new sign-ins are blocked. Access tokens already issued can live about an hour,
and apps with their own session cookies can outlast that. Offline devices act at next check-in:
the report shows the retire/wipe as *sent*, not completed. Check Intune for completion.

## Before you start
1. **Snapshot DC01 and TestClient01.**
2. **TestClient01 is protected on purpose.** Retiring an Entra joined Windows device unjoins it, so without a
   local admin you can be locked out. Create one, save the BitLocker recovery key, confirm the Intune device
   name matches `ProtectedDevices`, and only then remove it from the list. Don't test leavers on bmartinez.
3. **Okta Integrator Free Plan allows 10 active users.** It asks for a business email at sign-up.
4. **Entra Connect version:** check it in Programs and Features. Microsoft's deadline and minimum version have
   moved recently; upgrade to 2.6.84.0 or later before April 7, 2027.
5. **Trial:** check Billing > Your products for the end date and whether recurring billing is on.

## Phase 1: AD only (no cloud calls; Features are all false)
```powershell
# copy the JML folder to C:\JML, then in elevated Windows PowerShell 5.1:
cd C:\JML
copy config\jml.config.example.json config\jml.config.json   # then edit it for your domain and tenant
Get-ChildItem -Recurse | Unblock-File
Set-ExecutionPolicy -Scope Process Bypass
# FIRST edit config\roles.json so Departments/Titles match C:\LabScripts\users.csv
.\setup\Initialize-JmlLab.ps1
.\hris\New-HrisEvent.ps1 -EventType Hire -EmployeeId E2001 -FirstName Priya -LastName Shah -Department IT -Title 'Help Desk Technician' -ManagerId E1002
.\Invoke-Jml.ps1 -DryRun
.\Invoke-Jml.ps1
.\Get-JmlStatus.ps1
```
Setup gives your existing users EmployeeIds in username order (normally E1001 Alice … E1005 Elena; check the table it prints).
In the Entra Connect wizard, confirm the new `Groups` and `Disabled` sub-OUs under LabUsers are ticked.
Nesting them there keeps a leaver **disabled** in Entra; moving out of sync scope would **delete** the cloud user.

## Phase 2: Entra, Intune, mail
1. `Install-Module Microsoft.Graph.Authentication -RequiredVersion 2.39.0 -Scope AllUsers`
   (Pinned on purpose: versions 2.41+ failed on Windows PowerShell 5.1 with a `RefreshCacheAsync ... does not have an implementation` error.)
2. `.\setup\New-JmlGraphApp.ps1` (writes tenant, app and certificate IDs into the config)
3. `Start-ADSyncSyncCycle -PolicyType Delta`, then assign Business Premium to the synced group `SG-Lic-M365BP`.
4. Set `Features.Cloud` and `Features.Mail` to `true`; set `Mail.Sender` / `Mail.Admin` to a real licensed mailbox.

`Mail.Send` as an app permission can send as any mailbox. Restrict it in Exchange Online
(RBAC for Applications) before using this anywhere beyond the lab.

## Phase 3: Okta
1. Sign up, then Security > API > Tokens > create a token.
2. Set `Okta.OrgUrl`, run `.\setup\Set-JmlSecret.ps1`, set `Features.Okta` to `true`.
3. Groups (`Okta-IT` etc.) are created on first use. Assign apps to them in Okta.

The engine calls the Okta API directly. The usual enterprise alternative is the Okta AD Agent importing
from AD; don't run both against the same users.

## Schedule it
Create `svc-jml` (lab: Domain Admins + ADSyncAdmins) **outside** LabUsers, then `.\setup\Register-JmlTask.ps1`.
The task writes its console output to `task-out.txt`; check it first if `LastTaskResult` is not 0.
Events that started while a feature was off are marked "skipped" for it, so turn features on before new tests.

## Test plan (capture screenshots for your portfolio)
```powershell
.\hris\New-HrisEvent.ps1 -EventType Change    -EmployeeId E2001 -Department Sales -Title 'Account Executive'
.\hris\New-HrisEvent.ps1 -EventType Terminate -EmployeeId E2001
.\Get-JmlStatus.ps1                       # SLA timings
.\Get-JmlStatus.ps1 -Detail EVT-...       # step-by-step audit trail
.\setup\Get-InitialPassword.ps1 -Sam pshah   # new hire's temporary password, shown once
```
Also try: a bad department (nothing is created), 4 terminations at once (all held; release each with
`.\Invoke-Jml.ps1 -Approve EVT-...`), a wrong Okta token (AD and Entra containment still happen).

## Safety rails
Only accounts under LabUsers are changed or removed; protected names and `adminCount=1` are held;
more than 3 terminations in one run are held; unmanaged groups survive a Mover.

## Known limits
- Mailbox: removing the license starts Exchange's 30-day deletion window. Converting to a shared mailbox is not automated.
- Rehires are held for a human. Accounts are disabled, never deleted.
- A wrong termination is not auto-undone. The job file's `Before` field lists the old groups and OU.
- Running on a DC with a domain admin task is a lab shortcut. In production use a member server and delegated rights/gMSA.
- Entra Lifecycle Workflows needs Entra ID Governance or Entra Suite, which Business Premium doesn't include.

## Your open items
- Notepad++: check the app's device install status in Intune, and `C:\ProgramData\Microsoft\IntuneManagementExtension\Logs`.
  A silent install needs `/S`; without it the installer can sit waiting.
- Compliance: sync from the client (Settings > Accounts > Access work or school > Info), then check Intune.
- Edge: open `edge://policy` on the client and click Reload policies.
- DNS (optional): `Add-DnsServerForwarder -IPAddress 8.8.8.8`, then remove 8.8.8.8 from the DC's NIC.

## Offline test
`.\tests\Test-Jml.ps1` runs the engine against fake AD, Graph and Okta.
