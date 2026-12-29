# Joiner-Mover-Leaver Identity Automation Lab

An HR-driven identity lifecycle workflow built on a home lab. A simulated HRIS drops **hire, change and termination** records; an automation engine provisions and deprovisions accounts across **Active Directory, Microsoft Entra ID, Intune and Okta**, sends notifications, and **reverses all access within a defined SLA** when someone leaves.

**Tech:** PowerShell 5.1 · Active Directory · Entra Connect · Microsoft Graph · Intune · Okta API · Task Scheduler · Proxmox

> **Results at a glance (lab timings, 2-minute polling):** leaver access contained in **under 1 minute** (worst case 0.9 min, target 15) and fully deprovisioned in **at most 2.6 minutes** (target 240). Hires with Entra and Okta steps finished in **1.0 to 3.8 minutes**. **0 SLA breaches** across 17 completed events, plus deliberate failure tests (bad data, protected account, mass termination).

## How this was built

I built this lab myself on a home Proxmox setup, and I used Claude (an AI assistant from Anthropic) to help write and debug the PowerShell scripts and this documentation. I ran everything end to end in my own environment, took the screenshots below from real runs, and fixed the problems described in "Problems I solved". I'm happy to walk through how each part works.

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

*The same synced users are visible in Intune, ready for device management.*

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

*Before the move: the user's groups in Entra include the IT department group.*

![Entra groups after](docs/screenshots/10b-entra-groups-after.png)

*The change flows through Entra Connect to the cloud.*

### Leaver
![Leaver audit trail showing contain, then complete](docs/screenshots/11-leaver-audit-trail.png)

*Access is cut in the first seconds; cleanup and verification follow.*

![AD after termination](docs/screenshots/12-ad-after.png)

*The leaver's account in Active Directory after termination: moved to the `Disabled` folder, with only the default Domain Users group left.*

![All leavers in the Disabled OU](docs/screenshots/12b-ad-disabled-ou.png)

*Every terminated user ends up in the `Disabled` folder, each with a note recording which event terminated them and when.*

![Entra before](docs/screenshots/13a-entra-before.png)

*Before termination: the account is enabled, with a license and four groups.*

![Entra after](docs/screenshots/13-entra-after.png)

*Enabled with a license and groups before; disabled with none after.*

![Okta after termination](docs/screenshots/14-okta-after.png)

*The same person shows as Deactivated in Okta.*

### SLA report
![SLA report](docs/screenshots/15-sla-report.png)

*The SLA report from `Get-JmlStatus.ps1`: minutes to contain and to complete each event, and whether any deadline was missed. None were.*

### Safety rails
![Unknown department: status](docs/screenshots/16a-unknown-dept-status.png)

*A hire with a department that isn't in `roles.json` is marked Failed, with a clear reason.*

![Unknown department: log, and no AD user created](docs/screenshots/16b-unknown-dept-log.png)

*The log shows the error on each retry, then an alert when the engine gives up. No Active Directory account was created.*

![Malformed record rejected](docs/screenshots/16c-malformed-record.png)

*A record with an invalid employee ID is rejected when it is read and moved to the `rejected` folder.*

![Protected account held](docs/screenshots/17a-protected-account.png)

*An account outside the lab folder is held instead of disabled, and an alert is written.*

![Mass termination held](docs/screenshots/17b-mass-termination-held.png)

*Four terminations in one run are all held until a person approves them.*

![Mass-termination alert](docs/screenshots/17c-mass-termination-alert.png)

*The alert saved to the outbox says which events are held and what to do next.*

### Automation
![Task trigger](docs/screenshots/18a-task-triggers.png)

*The scheduled task repeats every 2 minutes.*

![Task account](docs/screenshots/18b-task-account.png)

*It runs as a dedicated service account, whether or not anyone is signed in.*

![Task action](docs/screenshots/18c-task-action.png)

*It launches the engine with explicit file paths.*

![A hire dropped, with no manual run](docs/screenshots/18d-hands-off-hire-drop.png)

*A hire is dropped into the inbox with no manual run of the engine.*

![Hire processed automatically](docs/screenshots/18e-hands-off-hire-done.png)

*A few minutes later the hire shows Done, and the task's last result is 0 (success).*

![Resulting Entra user](docs/screenshots/18f-hands-off-entra.png)

*The new user in Entra: enabled, licensed and in the right groups.*

![Resulting Okta user](docs/screenshots/18g-hands-off-okta.png)

*The same user in Okta, waiting for their first sign-in.*

## Design decisions

- **Every HR event becomes a saved "job" made of small steps.** For a new hire the steps are: create the account, add groups, wait for it to appear in the cloud, license it, create the Okta user, send a welcome message. If a step isn't ready yet (for example, the account hasn't reached the cloud), the engine simply tries again two minutes later. Each step is safe to repeat, so a crash or reboot never loses progress or creates a duplicate user.
- **A leaver's steps don't wait on each other more than they have to.** If Okta is down, the engine still disables the Active Directory account, blocks the cloud sign-in and cancels active sessions, then keeps retrying Okta until it works. A hire gives up after repeated failures and sends an alert. A leaver never gives up, because leaving access in place is the riskier mistake.
- **Two deadlines for leavers.** "Contain" means cutting off access (disable the account, reset the password, block sign-in). The target is 15 minutes. "Complete" means the cleanup (remove groups and licenses, retire the laptop, move the account, double-check everything). The target is 4 hours. Stopping access quickly matters most, so it's measured on its own.
- **Leavers are disabled, not deleted.** Their accounts go into a `Disabled` folder (called an OU in Active Directory) that is still part of what syncs to the cloud. If an account moved outside the synced area, the cloud copy would be deleted instead of disabled, and the history would be lost.
- **Licenses follow groups.** I never assign a Microsoft 365 license to a person directly. Everyone in the license group gets one, so removing someone from the group takes the license away automatically.
- **Access is defined by job role in one file.** `config/roles.json` says which groups each department and job title gets. Adding a new department means editing one file, not the code.
- **No passwords sitting in plain sight.** Each new hire gets a random one-time password that is shown once and then deleted. The Okta token is stored encrypted on the server. Microsoft Graph (the interface the engine uses to manage the cloud side) signs in with a certificate instead of a password.

## Safety rails

These are checks that stop the automation from doing something harmful by mistake.

- **Only the lab's own users are touched.** Administrator accounts and anything outside the lab folder are put on hold, and an alert is sent instead.
- **Mass terminations are held for approval.** If more than three people are terminated in one run, the engine waits for a human to approve. This protects against a bad HR file wiping out many accounts.
- **Bad data is rejected.** A malformed record is moved to a `rejected` folder, and a hire with an unknown department creates nothing.
- **A termination cancels unfinished work.** If someone is terminated while their hire is still processing, the hire stops, so access can't be granted after they've left.
- **Protected devices are never wiped or retired automatically.** Retiring a laptop that is joined to Entra can lock the user out completely, so my test laptop is on a protected list.
- **Preview and test modes.** A dry run shows what would happen without changing anything. An offline test (`tests/Test-Jml.ps1`) runs 21 checks against fake versions of Active Directory, Microsoft Graph and Okta.

## Problems I solved

- **A script that worked in one PowerShell version failed in another.** My report script ran fine in a newer PowerShell but failed on the Windows PowerShell 5.1 built into the server, with a "hash literal was incomplete" error. The cause was how the older version reads a short `if` statement inside a list of settings. Adding an explicit `else` fixed it.
- **The Microsoft Graph module crashed on sign-in.** The newest version failed with a `RefreshCacheAsync` error. I found a matching bug report and switched to version 2.39.0, which works.
- **The scheduled task failed with no explanation.** The task kept returning error code 1. By capturing its output to a file, I found the script couldn't find its configuration file, because a built-in path variable is empty when Task Scheduler runs a script. I moved the path lookup into the body of the script and made the task log its output so failures are visible.
- **Alert emails could not be sent.** Alerts raised while the engine was reading new HR files failed, because it hadn't signed in to Microsoft Graph yet (you can see the error in two of the screenshots). The fix is to sign in the first time something needs it. I tested the fix offline.
- **My Mac couldn't connect to the server.** Remote Desktop failed because the Mac and the domain controller were on different networks (different IP ranges). Joining the same network fixed it.

## Limitations and next steps

- **It runs on the domain controller with an all-powerful account.** That is a shortcut for a lab. A real deployment would run on a separate server with a service account that has only the permissions it needs.
- **There are no approvals or access reviews.** The project creates and removes access, but it doesn't ask a manager to approve a request or regularly check that people still need what they have. That layer is called identity governance, and products like SailPoint provide it. This project is the engine that a tool like that would control.
- **A few things aren't automated.** Converting a leaver's mailbox to a shared mailbox, handling rehires, and undoing a termination made by mistake are all done by hand.
- **It doesn't set up single sign-on yet.** Okta currently holds the accounts but isn't connected to any app. Adding a sample app that users sign in to through Okta is the next step I plan to take, so that the leaver flow also removes that app access.
- **Other ideas:** replace the CSV file drop with a real HR connection, and add an access-review report.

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
