# Runs the engine every 2 minutes. Use an account that is a domain admin (lab) and in ADSyncAdmins.
# Output goes to task-out.txt so failures that happen before logging starts are not invisible.
param([string]$Base = (Split-Path $PSScriptRoot))
$cred = Get-Credential -Message 'Account to run the JML engine (LAB\user)'
$cmd = "/c powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$Base\Invoke-Jml.ps1`" -ConfigPath `"$Base\config\jml.config.json`" >> `"$Base\task-out.txt`" 2>&1"
$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument $cmd -WorkingDirectory $Base
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -StartWhenAvailable
Register-ScheduledTask -TaskName 'JML Engine' -Action $action -Trigger $trigger -Settings $settings -RunLevel Highest `
    -User $cred.UserName -Password $cred.GetNetworkCredential().Password -Force
