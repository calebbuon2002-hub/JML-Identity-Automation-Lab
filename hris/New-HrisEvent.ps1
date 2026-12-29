<# Simulated HRIS: drops one event file into the engine's inbox.
   .\New-HrisEvent.ps1 -EventType Hire -EmployeeId E2001 -FirstName Priya -LastName Shah -Department IT -Title 'Help Desk Technician' -ManagerId E1002 #>
param(
    [Parameter(Mandatory)][ValidateSet('Hire','Change','Terminate')][string]$EventType,
    [Parameter(Mandatory)][string]$EmployeeId,
    [string]$FirstName, [string]$LastName, [string]$Department, [string]$Title, [string]$ManagerId,
    [datetime]$EffectiveDate = (Get-Date),
    [string]$Inbox = 'C:\JML\data\inbox'
)
$id = 'EVT-{0:yyyyMMddHHmmss}-{1}' -f (Get-Date), ([guid]::NewGuid().ToString('N').Substring(0,4))
$row = [pscustomobject]@{ EventId = $id; EventType = $EventType; EmployeeId = $EmployeeId; FirstName = $FirstName; LastName = $LastName
    Department = $Department; Title = $Title; ManagerId = $ManagerId; EffectiveDate = $EffectiveDate.ToString('s') }
# Write under a temp name, then rename, so the engine never reads a half-written file.
$tmp = Join-Path $Inbox "$id.tmp"
$row | Export-Csv $tmp -NoTypeInformation -Encoding UTF8
Rename-Item $tmp "$id.csv"
"Dropped $EventType for $EmployeeId as $id"
