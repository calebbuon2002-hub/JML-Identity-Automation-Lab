<# JML engine. Run every few minutes (scheduled task).
   -DryRun    show what is in the inbox and queue; change nothing
   -Approve   release a held event, e.g. -Approve EVT-1007 #>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$Root,
    [switch]$DryRun,
    [string[]]$Approve
)
$ErrorActionPreference = 'Stop'
# Resolved here, not in the param block: $PSScriptRoot is empty in param defaults under Task Scheduler.
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config\jml.config.json' }
foreach ($f in 'Common','AD','Cloud','Okta','Steps') { . "$PSScriptRoot/lib/$f.ps1" }
Initialize-Jml -ConfigPath $ConfigPath -Root $Root
if (-not (Get-Command Get-ADUser -ErrorAction SilentlyContinue)) { Import-Module ActiveDirectory }

function Import-JmlInbox {
    $new = @(); $moves = @()
    foreach ($file in Get-ChildItem $script:Dir.inbox -Filter *.csv | Sort-Object LastWriteTime) {
        $bad = 0
        foreach ($row in Import-Csv $file.FullName) {
            try {
                if ($row.EventId -notmatch '^[A-Za-z0-9-]{1,40}$') { throw 'bad EventId' }
                if ($row.EventType -notin 'Hire','Change','Terminate') { throw "bad EventType '$($row.EventType)'" }
                if ($row.EmployeeId -notmatch '^[A-Za-z0-9-]{1,16}$') { throw 'bad EmployeeId' }
                if ($row.EventType -eq 'Hire' -and -not ($row.FirstName -and $row.LastName -and $row.Department -and $row.Title)) { throw 'Hire is missing name, department or title' }
                if (Test-Path (Join-Path $script:Dir.state "$($row.EventId).json")) { Write-JmlLog 'duplicate EventId ignored' 'WARN' $row.EventId; continue }
                $now = Get-Date
                $effective = if ($row.EffectiveDate) { ConvertTo-JmlDate $row.EffectiveDate } else { $now }
                $clock = if ($effective -gt $now) { $effective } else { $now }
                $job = [pscustomobject]@{ EventId = $row.EventId; Type = $row.EventType; Status = 'Pending'; Data = $row
                    Received = $now.ToString('o'); ClockStart = $clock.ToString('o'); Attempts = 0; Steps = [pscustomobject]@{}
                    Breached = @(); LastError = '' }
                $new += $job
                if ($DryRun) { Write-JmlLog "would queue $($row.EventType) for $($row.EmployeeId)" 'DRY' $row.EventId }
            } catch { $bad++; Write-JmlLog "rejected row in $($file.Name): $($_.Exception.Message)" 'ERROR' $row.EventId }
        }
        $moves += [pscustomobject]@{ File = $file; Bad = $bad }
    }
    if ($DryRun) { return }
    $leavers = @($new | Where-Object { $_.Type -eq 'Terminate' })
    if ($leavers.Count -gt $script:Cfg.Safety.MaxLeaversPerRun) { foreach ($l in $leavers) { $l.Status = 'Held' } }
    # Save jobs before moving files, so a crash cannot lose events.
    foreach ($job in $new) { if (-not (Test-Path (Join-Path $script:Dir.state "$($job.EventId).json"))) { Save-JmlJob $job } }
    foreach ($m in $moves) {
        $dest = if ($m.Bad) { $script:Dir.rejected } else { $script:Dir.processed }
        Move-Item $m.File.FullName (Join-Path $dest ('{0:yyyyMMddHHmmss}-{1}' -f (Get-Date), $m.File.Name)) -Force
        if ($m.Bad) { Send-JmlAlert "$($m.Bad) bad row(s) in $($m.File.Name); see rejected folder and log" }
    }
    $held = @($new | Where-Object Status -eq 'Held')
    if ($held.Count) { Send-JmlAlert "$($held.Count) terminations in one run exceeds the limit. Held: $($held.EventId -join ', '). Confirm with HR, then run -Approve." }
}

function Invoke-JmlJob {
    param($Job)
    $errors = @()
    $steps = @(Get-JmlSteps $Job.Type)
    foreach ($s in $steps) {
        if (Get-JmlProp $Job.Steps $s.Name) { continue }
        if ($s.Needs -and -not $script:Cfg.Features.($s.Needs)) {
            Set-JmlProp $Job.Steps $s.Name ([pscustomobject]@{ At = (Get-Date).ToString('o'); Detail = "skipped: $($s.Needs) is off"; Phase = $s.Phase })
            continue
        }
        if (@($s.After | Where-Object { -not (Get-JmlProp $Job.Steps $_) }).Count) { continue }
        try {
            $detail = & $s.Do $Job
            if ($null -ne $detail) {
                Set-JmlProp $Job.Steps $s.Name ([pscustomobject]@{ At = (Get-Date).ToString('o'); Detail = "$detail"; Phase = $s.Phase })
                Write-JmlLog "$($s.Name): $detail" 'OK' $Job.EventId
            }
        } catch {
            $msg = $_.Exception.Message
            Write-JmlLog "$($s.Name) failed: $msg" 'ERROR' $Job.EventId
            $errors += "$($s.Name): $msg"
            if ($msg -like 'PROTECTED:*') { $Job.Status = 'Held'; Send-JmlAlert $msg $Job.EventId; break }
        }
        Save-JmlJob $Job
    }
    $Job.LastError = $errors -join ' | '
    $open = @($steps | Where-Object { -not (Get-JmlProp $Job.Steps $_.Name) })
    if ($errors.Count) { $Job.Attempts++ }
    if (-not $open.Count) { $Job.Status = 'Done'; Set-JmlProp $Job 'Completed' (Get-Date).ToString('o') }
    elseif ($Job.Status -ne 'Held' -and $Job.Attempts -ge $script:Cfg.Safety.MaxAttempts -and $Job.Type -ne 'Terminate') {
        $Job.Status = 'Failed'; Send-JmlAlert "Gave up: $($Job.LastError)" $Job.EventId   # leavers never give up
    }

    # SLA check per phase
    $limits = switch ($Job.Type) {
        'Hire'      { @{ Main = $script:Cfg.Sla.HireMinutes } }
        'Change'    { @{ Main = $script:Cfg.Sla.MoverMinutes } }
        'Terminate' { @{ Contain = $script:Cfg.Sla.LeaverContainMinutes; Complete = $script:Cfg.Sla.LeaverCompleteMinutes } }
    }
    foreach ($phase in $limits.Keys) {
        $due = (ConvertTo-JmlDate $Job.ClockStart).AddMinutes($limits[$phase])
        $late = @($steps | Where-Object { $_.Phase -eq $phase } | Where-Object {
            $r = Get-JmlProp $Job.Steps $_.Name
            if ($r) { (ConvertTo-JmlDate $r.At) -gt $due } else { (Get-Date) -gt $due } })
        if ($late.Count -and @($Job.Breached) -notcontains $phase) {
            $Job.Breached = @($Job.Breached) + $phase
            Send-JmlAlert "SLA BREACH ($phase): $($late.Name -join ', '). $($Job.LastError)" $Job.EventId
        }
    }
    Save-JmlJob $Job
}

# One run at a time
$lockPath = Join-Path $script:Root 'data/engine.lock'
try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
catch { Write-JmlLog 'Another run is active; exiting' 'WARN'; return }
try {
    Import-JmlInbox
    foreach ($id in $Approve) {
        $job = Get-JmlJobs | Where-Object EventId -eq $id
        if ($job) { $job.Status = 'Pending'; Save-JmlJob $job; Write-JmlLog "approved by $([Environment]::UserName)" 'INFO' $id }
    }
    if (-not $DryRun) {
        $all = @(Get-JmlJobs)
        foreach ($t in $all | Where-Object { $_.Type -eq 'Terminate' -and $_.Status -eq 'Pending' -and (ConvertTo-JmlDate $_.ClockStart) -le (Get-Date) }) {
            foreach ($o in $all | Where-Object { $_.Type -ne 'Terminate' -and $_.Status -ne 'Done' -and $_.Status -ne 'Cancelled' -and $_.Data.EmployeeId -eq $t.Data.EmployeeId }) {
                $o.Status = 'Cancelled'; Save-JmlJob $o; Write-JmlLog "cancelled by termination $($t.EventId)" 'WARN' $o.EventId
            }
        }
    }
    $due = @(Get-JmlJobs | Where-Object { $_.Status -eq 'Pending' -and (ConvertTo-JmlDate $_.ClockStart) -le (Get-Date) })
    # Leavers first
    $due = @($due | Where-Object Type -eq 'Terminate') + @($due | Where-Object Type -ne 'Terminate')
    if ($DryRun) {
        foreach ($j in $due) { Write-JmlLog "would process $($j.Type): $((Get-JmlSteps $j.Type | Where-Object { -not (Get-JmlProp $j.Steps $_.Name) }).Name -join ' > ')" 'DRY' $j.EventId }
        return
    }
    if ($due.Count) {
        try { Connect-JmlGraph } catch { Send-JmlAlert "Graph sign-in failed (AD steps still run): $($_.Exception.Message)" }
        foreach ($job in $due) { Invoke-JmlJob $job; Start-JmlSync }
    }
    Start-JmlSync
} finally { $lock.Close() }
