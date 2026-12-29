<# SLA and queue report.  -Detail EVT-... shows the step-by-step audit trail; -CsvPath exports. #>
param([string]$ConfigPath, [string]$Root, [string]$Detail, [string]$CsvPath)
. "$PSScriptRoot/lib/Common.ps1"
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config\jml.config.json' }
Initialize-Jml -ConfigPath $ConfigPath -Root $Root
if ($Detail) {
    $j = Get-JmlJobs | Where-Object EventId -eq $Detail
    return $j.Steps.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Step = $_.Name; At = $_.Value.At; Detail = $_.Value.Detail } } | Sort-Object At
}
$report = Get-JmlJobs | ForEach-Object {
    $start = ConvertTo-JmlDate $_.ClockStart
    $contain = @($_.Steps.PSObject.Properties | Where-Object { $_.Value.Phase -eq 'Contain' } | ForEach-Object { ConvertTo-JmlDate $_.Value.At } | Sort-Object)
    [pscustomobject]@{
        EventId = $_.EventId; Type = $_.Type; Employee = $_.Data.EmployeeId; Status = $_.Status
        ContainMin  = if ($contain.Count) { [math]::Round(($contain[-1] - $start).TotalMinutes, 1) } else { $null }
        TotalMin    = if (Get-JmlProp $_ 'Completed') { [math]::Round(((ConvertTo-JmlDate $_.Completed) - $start).TotalMinutes, 1) } else { $null }
        SlaBreached = @($_.Breached) -join ','
        LastError   = $_.LastError
    }
}
if ($CsvPath) { $report | Export-Csv $CsvPath -NoTypeInformation }
$report
