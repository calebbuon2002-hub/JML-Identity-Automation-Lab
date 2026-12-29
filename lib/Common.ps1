# Config, logging, state, secrets, notifications. PowerShell 5.1 compatible.
function Initialize-Jml {
    param([string]$ConfigPath, [string]$Root)
    $script:Cfg   = Get-Content $ConfigPath -Raw | ConvertFrom-Json
    $script:Roles = Get-Content (Join-Path (Split-Path $ConfigPath) 'roles.json') -Raw | ConvertFrom-Json
    if (-not $Root) { $Root = $script:Cfg.RootPath }
    $script:Root = $Root
    $script:Dir = @{}
    foreach ($n in 'inbox','processed','rejected','state','logs','outbox','secrets') {
        $script:Dir[$n] = Join-Path $Root "data/$n"
        New-Item -ItemType Directory -Force -Path $script:Dir[$n] | Out-Null
    }
}

function Write-JmlLog {
    param([string]$Message, [string]$Level = 'INFO', [string]$EventId = '-')
    $line = '{0} [{1}] [{2}] {3}' -f (Get-Date).ToString('s'), $Level, $EventId, $Message
    Add-Content -Path (Join-Path $script:Dir.logs ('jml-{0:yyyyMMdd}.log' -f (Get-Date))) -Value $line
    Write-Host $line
}

function ConvertTo-JmlDate {
    param($Value)
    if ($Value -is [datetime]) { return $Value }
    return [datetime]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
}

function Save-JmlJob {
    param($Job)
    $path = Join-Path $script:Dir.state "$($Job.EventId).json"
    $Job | ConvertTo-Json -Depth 8 | Set-Content "$path.tmp" -Encoding UTF8
    Move-Item "$path.tmp" $path -Force
}

function Get-JmlJobs {
    Get-ChildItem $script:Dir.state -Filter *.json |
        ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json } |
        Sort-Object { ConvertTo-JmlDate $_.ClockStart }, EventId
}

function Get-JmlProp { param($Object, [string]$Name)
    if ($Object -and $Object.PSObject.Properties[$Name]) { return $Object.PSObject.Properties[$Name].Value }
    return $null
}

function Set-JmlProp { param($Object, [string]$Name, $Value)
    $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
}

# DPAPI machine scope: readable by any admin/service process on THIS server only.
# The data\secrets folder is ACL-restricted by Initialize-JmlLab.ps1.
function Set-JmlSecret { param([string]$Name, [string]$Plain)
    Add-Type -AssemblyName System.Security
    $bytes = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Plain), $null, 'LocalMachine')
    [IO.File]::WriteAllBytes((Join-Path $script:Dir.secrets "$Name.bin"), $bytes)
}

function Get-JmlSecret { param([string]$Name)
    Add-Type -AssemblyName System.Security
    $path = Join-Path $script:Dir.secrets "$Name.bin"
    if (-not (Test-Path $path)) { throw "Secret '$Name' not found. Run setup\Set-JmlSecret.ps1." }
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($path), $null, 'LocalMachine')
    return [Text.Encoding]::UTF8.GetString($bytes)
}

function New-JmlPassword {
    $sets = 'ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnpqrstuvwxyz', '23456789', '!#%+=?@-'
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $buf = New-Object byte[] 4
    $pick = { param($s) $rng.GetBytes($buf); $s[[int]([BitConverter]::ToUInt32($buf, 0) % $s.Length)] }
    $chars = @(foreach ($s in $sets) { & $pick $s })
    $all = -join $sets
    $chars += @(1..16 | ForEach-Object { & $pick $all })
    return -join ($chars | Sort-Object { $rng.GetBytes($buf); [BitConverter]::ToUInt32($buf, 0) })
}

# Every notification is written to data\outbox; it is also emailed when Features.Mail is on.
function Send-JmlNotice {
    param([string[]]$To, [string]$Subject, [string]$Body, [string]$EventId = '-')
    $To = @($To | Where-Object { $_ } | Select-Object -Unique)
    if (-not $To) { $To = @($script:Cfg.Mail.Admin) }
    $file = Join-Path $script:Dir.outbox ('{0:yyyyMMdd-HHmmss}-{1}-{2}.txt' -f (Get-Date), $EventId, ([guid]::NewGuid().ToString('N').Substring(0,6)))
    Set-Content $file -Value "To: $($To -join '; ')`r`nSubject: $Subject`r`n`r`n$Body"
    if ($script:Cfg.Features.Mail -and $script:Cfg.Features.Cloud) { Send-JmlMail -To $To -Subject $Subject -Body $Body }
}

function Send-JmlAlert { param([string]$Message, [string]$EventId = '-')
    Write-JmlLog $Message 'ALERT' $EventId
    try { Send-JmlNotice -To $script:Cfg.Mail.Admin -Subject "[JML ALERT] $EventId" -Body $Message -EventId $EventId }
    catch { Write-JmlLog "Could not send alert: $_" 'ERROR' $EventId }
}
