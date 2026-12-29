# Joiner-Mover-Leaver Identity Automation Lab

An HR-driven identity lifecycle workflow built on a home lab. A simulated HRIS drops **hire, change and termination** records; an automation engine provisions and deprovisions accounts across **Active Directory, Microsoft Entra ID, Intune and Okta**, sends notifications, and **reverses all access within a defined SLA** when someone leaves.

**Tech:** PowerShell 5.1 · Active Directory · Entra Connect · Microsoft Graph · Intune · Okta API · Task Scheduler · Proxmox

> **Results at a glance (lab timings, 2-minute polling):** leaver access contained in **under 1 minute** (worst case 0.9 min, target 15) and fully deprovisioned in **at most 2.6 minutes** (target 240). Hires with Entra and Okta steps finished in **1.0 to 3.8 minutes**. **0 SLA breaches** across 17 completed events, plus deliberate failure tests (bad data, protected account, mass termination).

## Architecture

```mermaid
flowchart LR
    HR[Simulated HRIS<br/>CSV events] --> IN[data/inbox]
    IN --> E{{JML engine<br/>every 2 min}}
    E --> AD[Active Directory<br/>accounts, groups, OUs]
    AD -->|Entra Connect delta sync| EN[Entra ID<br/>group-based licensing]
    E -->|Microsoft Graph| EN
    E -->|Graph| IT[Intune<br/>device retire]
    E -->|REST API| OK[Okta<br/>users and groups]
    E --> ST[(Job state, audit trail,<br/>logs, outbox)]
    ST --> RP[SLA report]
```

**Lab environment:** Windows Server 2022 domain controller (`lab.local`), a Windows 11 client (Entra joined, Intune enrolled) and a Microsoft 365 Business Premium tenant, all on Proxmox.

## What it does

| Event | Actions |
|---|---|
| **Joiner** | Create the AD account with a random one-time password, set manager and attributes, add role-based groups, trigger a sync, confirm the user reaches Entra, let group-based licensing assign the license, create and activate the Okta user with matching groups, send a welcome message. |
| **Mover** | Update department, title and manager, swap **only the managed groups** (so manually granted access survives), update Okta, notify the manager. |
| **Leaver** | **Contain (target 15 min):** disable AD, reset the password twice, block Entra sign-in, revoke refresh tokens, clear Okta sessions and deactivate. **Complete (target 4 h):** retire devices, remove all groups and licenses, move to a `Disabled` OU, then verify every system and notify. |

Access is defined by role in `config/roles.json`, so adding a department means editing one file.

## Evidence

### Baseline
![OU structure with Groups and Disabled](docs/screenshots/01-ou-structure.png)
*The lab OU with `Groups` and `Disabled` sub-OUs, kept inside the Entra Connect sync scope.*

![Security groups created by setup](docs/screenshots/01b-ad-groups.png)
*Department, role and license groups.*

![Synced users in Entra](docs/screenshots/02-entra-synced-users.png)
*AD users appear in Entra with on-premises sync enabled.*

![Same users visible in Intune](docs/screenshots/02b-intune-users.png)

### Joiner
![HR hire record](docs/screenshots/03-hris-event.png)
*A hire record from the simulated HRIS, and the processed copy.*

![Dry run of the planned steps](docs/screenshots/04-dry-run.png)
*A dry run previews the engine's work without changing anything. It reports the new event it would queue, lists the remaining steps for a hire already in progress, and the inbox file is untouched with no AD account created.*

![Audit trail for a hire](docs/screenshots/05-joiner-audit-trail.png)
*Every step is timestamped: AD, groups, Entra, license, Okta and welcome message.*

![AD user and groups](docs/screenshots/06-ad-user-groups.png)
*Role groups assigned in AD.*

![License inherited from the group in Entra](docs/screenshots/07-entra-license.png)
*Microsoft 365 Business Premium arrives by group membership (Inherited: SG-Lic-M365BP).*

![User in Okta](docs/screenshots/08-okta-user.png)
*The account exists in Okta. "Pending user action" means it is activated and waiting for the user to set a password.*

![Welcome message](docs/screenshots/09-welcome-email.png)
*The welcome notification goes to the new hire and their manager. It contains the sign-in name and role but never a password.*

### Mover
![Groups before and after a department change](docs/screenshots/10-mover-before-after.png)
*IT group swapped for Sales; baseline groups kept.*

![Entra groups before](docs/screenshots/10a-entra-groups-before.png)
![Entra groups after](docs/screenshots/10b-entra-groups-after.png)
*The change flows through Entra Connect to the cloud.*

### Leaver
![Leaver audit trail showing contain, then complete](docs/screenshots/11-leaver-audit-trail.png)
*Access is cut in the first seconds; cleanup and verification follow.*

![AD after termination](docs/screenshots/12-ad-after.png)
![All leavers in the Disabled OU](docs/screenshots/12b-ad-disabled-ou.png)

![Entra before](docs/screenshots/13a-entra-before.png)
![Entra after](docs/screenshots/13-entra-after.png)
*Enabled with a license and groups before; disabled with none after.*

![Okta after termination](docs/screenshots/14-okta-after.png)

### SLA report
![SLA report](docs/screenshots/15-sla-report.png)

### Safety rails
![Unknown department: status](docs/screenshots/16a-unknown-dept-status.png)
![Unknown department: log, and no AD user created](docs/screenshots/16b-unknown-dept-log.png)
![Malformed record rejected](docs/screenshots/16c-malformed-record.png)
![Protected account held](docs/screenshots/17a-protected-account.png)
![Mass termination held](docs/screenshots/17b-mass-termination-held.png)
![Mass-termination alert](docs/screenshots/17c-mass-termination-alert.png)

### Automation
![Task trigger](docs/screenshots/18a-task-triggers.png)
![Task account](docs/screenshots/18b-task-account.png)
![Task action](docs/screenshots/18c-task-action.png)
![A hire dropped, with no manual run](docs/screenshots/18d-hands-off-hire-drop.png)
![Hire processed automatically](docs/screenshots/18e-hands-off-hire-done.png)
![Resulting Entra user](docs/screenshots/18f-hands-off-entra.png)
![Resulting Okta user](docs/screenshots/18g-hands-off-okta.png)

## Design decisions

- **State machine, not a script.** Each event is a saved job made of steps with dependencies. A step that isn't ready yet (for example, waiting for Entra Connect to sync) simply retries on the next run. Steps are safe to repeat, so a crash or reboot loses nothing and nothing is duplicated.
- **Leaver steps are independent.** If Okta is down, AD disable, cloud block and token revocation still happen, and the job stays open until everything finishes. Hires give up after repeated failures and alert; leavers never do.
- **Two-phase SLA.** Containment (cut access) is measured separately from completion (clean up), because the first matters most for risk. Breaches raise an alert and are recorded on the job.
- **Leavers are disabled, not deleted.** The `Disabled` OU sits inside the Entra Connect sync scope. Moving a user out of scope would delete the cloud account instead of disabling it.
- **Group-based licensing.** Licenses follow `SG-Lic-*` group membership, so removing the group removes the license. Direct licenses are stripped on exit.
- **Secrets.** Graph uses certificate authentication with no client secret. The Okta token is stored encrypted (DPAPI) on the server, and each one-time password is shown once and then deleted.

## Safety rails

- Only accounts under the lab OU are touched. Admin accounts, `adminCount=1` accounts and a protected-name list are **held** and an alert is raised.
- More than 3 terminations in one run are **held for approval** (`-Approve`).
- Malformed records are rejected, and unknown departments create nothing.
- A termination **cancels** that employee's unfinished hire or change.
- Protected devices (a lab client) are never retired automatically. Retiring an Entra-joined Windows device unjoins it, which can lock out the user.
- Dry-run mode previews actions. An offline test suite (`tests/Test-Jml.ps1`) runs 21 checks against fake AD, Graph and Okta.

## Problems I solved

- **Windows PowerShell 5.1 parser error.** A hashtable value written as `if (...) { }` with no `else` ran fine in PowerShell 7 but failed on 5.1 with "hash literal was incomplete". Fixed by adding explicit `else` branches.
- **Microsoft Graph module crash.** The latest module version failed on 5.1 with a `RefreshCacheAsync ... does not have an implementation` error. Traced it to a known issue and pinned version 2.39.0.
- **Scheduled task failing silently (exit code 1).** `$PSScriptRoot` was empty in parameter defaults under Task Scheduler, so the config path resolved to `C:\config`. Moved path resolution into the script body and made the task log its output so failures are visible.
- **Alerts that could not send mail.** Alerts raised while reading the inbox ran before the engine signed in to Graph, so the email failed and only the saved copy remained (visible in the safety-rail screenshots). Fixed by signing in on first use; verified in the offline tests.
- **Network troubleshooting.** The Mac used for remote desktop was on a different subnet from the domain controller, which was found by comparing IP ranges and testing the RDP port.

## Limitations and next steps

- Runs on the domain controller with a Domain Admin account, which is a lab shortcut. Production would use a member server, a managed service account (gMSA) and delegated rights.
- No approvals, access reviews or role mining. That governance layer is what platforms like SailPoint add. This project is the provisioning engine such a platform would drive.
- Mailbox conversion to a shared mailbox, rehires and an undo for wrong terminations are not automated.
- Possible next steps: replace the CSV drop with a webhook or a real HR connector, add Entra Lifecycle Workflows (needs Entra ID Governance), and add an access-review report.

## Skills demonstrated

Identity lifecycle management · Active Directory and hybrid identity (Entra Connect) · Microsoft Graph API · Intune device actions · Okta API provisioning · Role-based access control · Group-based licensing · PowerShell automation and testing · Task Scheduler · Audit logging and SLA reporting · Troubleshooting

## Repository layout

```
Invoke-Jml.ps1        engine
Get-JmlStatus.ps1     SLA report and per-event audit trail
lib/                  AD, Cloud (Graph), Okta, step definitions, common helpers
config/               roles.json and jml.config.example.json
hris/                 simulated HRIS event generator
setup/                one-time setup, Graph app, secrets, scheduled task
tests/                offline end-to-end test
docs/                 SETUP.md and screenshots
```

See [docs/SETUP.md](docs/SETUP.md) to run it yourself.
# Joiner-Mover-Leaver Identity Automation Lab

An HR-driven identity lifecycle workflow built on a home lab. A simulated HRIS drops **hire, change and termination** records; an automation engine provisions and deprovisions accounts across **Active Directory, Microsoft Entra ID, Intune and Okta**, sends notifications, and **reverses all access within a defined SLA** when someone leaves.

**Tech:** PowerShell 5.1 · Active Directory · Entra Connect · Microsoft Graph · Intune · Okta API · Task Scheduler · Proxmox

> **Results at a glance:** *(fill in from your SLA report)* leaver access contained in **__ min** (target 15), fully deprovisioned in **__ min** (target 240); hires fully provisioned in **__ min**; 0 SLA breaches across **__** test events.

## Architecture

```mermaid
flowchart LR
    HR[Simulated HRIS<br/>CSV events] --> IN[data/inbox]
    IN --> E{{JML engine<br/>every 2 min}}
    E --> AD[Active Directory<br/>accounts, groups, OUs]
    AD -->|Entra Connect delta sync| EN[Entra ID<br/>group-based licensing]
    E -->|Microsoft Graph| EN
    E -->|Graph| IT[Intune<br/>device retire]
    E -->|REST API| OK[Okta<br/>users and groups]
    E --> ST[(Job state, audit trail,<br/>logs, outbox)]
    ST --> RP[SLA report]
```

**Lab environment:** Windows Server 2022 domain controller (`lab.local`), a Windows 11 client (Entra joined, Intune enrolled) and a Microsoft 365 Business Premium tenant, all on Proxmox.

## What it does

| Event | Actions |
|---|---|
| **Joiner** | Create the AD account with a random one-time password, set manager and attributes, add role-based groups, trigger a sync, confirm the user reaches Entra, let group-based licensing assign the license, create and activate the Okta user with matching groups, send a welcome message. |
| **Mover** | Update department, title and manager, swap **only the managed groups** (so manually granted access survives), update Okta, notify the manager. |
| **Leaver** | **Contain (target 15 min):** disable AD, reset the password twice, block Entra sign-in, revoke refresh tokens, clear Okta sessions and deactivate. **Complete (target 4 h):** retire devices, remove all groups and licenses, move to a `Disabled` OU, then verify every system and notify. |

Access is defined by role in `config/roles.json`, so adding a department means editing one file.

## Evidence

*(Rename your screenshots to match, upload them to `docs/screenshots/`, and edit the captions to describe what you see.)*

### Joiner
![HR event dropped into the inbox](docs/screenshots/03-hris-event.png)
*A hire record from the simulated HRIS.*

![Dry run of the planned steps](docs/screenshots/04-dry-run.png)
*A dry run shows the plan before anything changes.*

![Audit trail for a hire](docs/screenshots/05-joiner-audit-trail.png)
*Every step is timestamped: AD, groups, Entra, license, Okta and welcome message.*

![AD user and groups](docs/screenshots/06-ad-user-groups.png)
![License inherited from the group in Entra](docs/screenshots/07-entra-license.png)
![User in Okta with groups](docs/screenshots/08-okta-user.png)
![Welcome message](docs/screenshots/09-welcome-email.png)

### Mover
![Groups before and after a department change](docs/screenshots/10-mover-before-after.png)

### Leaver
![Leaver audit trail showing contain, then complete](docs/screenshots/11-leaver-audit-trail.png)
![AD after termination](docs/screenshots/12-ad-after.png)
![Entra after termination](docs/screenshots/13-entra-after.png)
![Okta after termination](docs/screenshots/14-okta-after.png)

### SLA report
![SLA report](docs/screenshots/15-sla-report.png)

### Safety rails
![Bad department rejected, nothing created](docs/screenshots/16-bad-data.png)
![Protected account and mass termination held](docs/screenshots/17-held-events.png)

### Automation
![Scheduled task](docs/screenshots/18-scheduled-task.png)

## Design decisions

- **State machine, not a script.** Each event is a saved job made of steps with dependencies. A step that isn't ready yet (for example, waiting for Entra Connect to sync) simply retries on the next run. Steps are safe to repeat, so a crash or reboot loses nothing and nothing is duplicated.
- **Leaver steps are independent.** If Okta is down, AD disable, cloud block and token revocation still happen, and the job stays open until everything finishes. Hires give up after repeated failures and alert; leavers never do.
- **Two-phase SLA.** Containment (cut access) is measured separately from completion (clean up), because the first matters most for risk. Breaches raise an alert and are recorded on the job.
- **Leavers are disabled, not deleted.** The `Disabled` OU sits inside the Entra Connect sync scope. Moving a user out of scope would delete the cloud account instead of disabling it.
- **Group-based licensing.** Licenses follow `SG-Lic-*` group membership, so removing the group removes the license. Direct licenses are stripped on exit.
- **Secrets.** Graph uses certificate authentication with no client secret. The Okta token is stored encrypted (DPAPI) on the server, and each one-time password is shown once and then deleted.

## Safety rails

- Only accounts under the lab OU are touched. Admin accounts, `adminCount=1` accounts and a protected-name list are **held** and an alert is raised.
- More than 3 terminations in one run are **held for approval** (`-Approve`).
- Malformed records are rejected, and unknown departments create nothing.
- A termination **cancels** that employee's unfinished hire or change.
- Protected devices (a lab client) are never retired automatically. Retiring an Entra-joined Windows device unjoins it, which can lock out the user.
- Dry-run mode previews actions. An offline test suite (`tests/Test-Jml.ps1`) runs 21 checks against fake AD, Graph and Okta.

## Problems I solved

- **Windows PowerShell 5.1 parser error.** A hashtable value written as `if (...) { }` with no `else` ran fine in PowerShell 7 but failed on 5.1 with "hash literal was incomplete". Fixed by adding explicit `else` branches.
- **Microsoft Graph module crash.** The latest module version failed on 5.1 with a `RefreshCacheAsync ... does not have an implementation` error. Traced it to a known issue and pinned version 2.39.0.
- **Scheduled task failing silently (exit code 1).** `$PSScriptRoot` was empty in parameter defaults under Task Scheduler, so the config path resolved to `C:\config`. Moved path resolution into the script body and made the task log its output so failures are visible.
- **Network troubleshooting.** The Mac used for remote desktop was on a different subnet from the domain controller, which was found by comparing IP ranges and testing the RDP port.

## Limitations and next steps

- Runs on the domain controller with a Domain Admin account, which is a lab shortcut. Production would use a member server, a managed service account (gMSA) and delegated rights.
- No approvals, access reviews or role mining. That governance layer is what platforms like SailPoint add. This project is the provisioning engine such a platform would drive.
- Mailbox conversion to a shared mailbox, rehires and an undo for wrong terminations are not automated.
- Possible next steps: replace the CSV drop with a webhook or a real HR connector, add Entra Lifecycle Workflows (needs Entra ID Governance), and add an access-review report.

## Skills demonstrated

Identity lifecycle management · Active Directory and hybrid identity (Entra Connect) · Microsoft Graph API · Intune device actions · Okta API provisioning · Role-based access control · Group-based licensing · PowerShell automation and testing · Task Scheduler · Audit logging and SLA reporting · Troubleshooting

## Repository layout

```
Invoke-Jml.ps1        engine
Get-JmlStatus.ps1     SLA report and per-event audit trail
lib/                  AD, Cloud (Graph), Okta, step definitions, common helpers
config/               roles.json and jml.config.example.json
hris/                 simulated HRIS event generator
setup/                one-time setup, Graph app, secrets, scheduled task
tests/                offline end-to-end test
docs/                 SETUP.md and screenshots
```

See [docs/SETUP.md](docs/SETUP.md) to run it yourself.
