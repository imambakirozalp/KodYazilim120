$ErrorActionPreference='Stop'
$local='C:\KodLab'
if((Get-ItemProperty 'HKLM:\SYSTEM\Setup').SystemSetupInProgress -ne 0){exit}
$exchange='\\VBOXSVR\LabExchange'
if(!(Test-Path $exchange)){
    $oldPreference=$ErrorActionPreference
    $ErrorActionPreference='Continue'
    & net.exe use Z: $exchange /persistent:no 2>&1 | Out-File "$local\SharedFolderMap.log"
    $ErrorActionPreference=$oldPreference
}
if(!(Test-Path $exchange)){exit}
$status=Join-Path $exchange "status\$env:COMPUTERNAME.json"
$cfg=Get-Content "$local\LabConfig.json" -Raw | ConvertFrom-Json
try {
    if(!(Test-Path "$local\Monitor-started.ok") -and (Test-Path "$exchange\scripts\StartMonitor.ps1")){
        try{& "$exchange\scripts\StartMonitor.ps1";New-Item "$local\Monitor-started.ok" -ItemType File -Force | Out-Null}catch{Write-Warning 'Progress monitor could not start; role configuration will continue'}
    }
    Copy-Item "$local\Bootstrap.log" (Join-Path $exchange "status\$env:COMPUTERNAME-bootstrap.log") -Force -ErrorAction SilentlyContinue
    $script=Join-Path $exchange "scripts\$env:COMPUTERNAME.ps1"
    if(!(Test-Path $script)){@{name=$env:COMPUTERNAME;phase='Windows installed; waiting for role configuration';time=(Get-Date).ToString('o')} | ConvertTo-Json | Set-Content $status;exit}
    $hash=(Get-FileHash $script -Algorithm SHA256).Hash
    $done=Get-Content "$local\last-success.txt" -ErrorAction SilentlyContinue
    if($done -eq $hash){exit}
    Copy-Item $script "$local\Configure.ps1" -Force
    Start-Transcript (Join-Path $exchange "status\$env:COMPUTERNAME-configure.log") -Append
    @{name=$env:COMPUTERNAME;phase='Configuring';time=(Get-Date).ToString('o')} | ConvertTo-Json | Set-Content $status
    & "$local\Configure.ps1" -Config $cfg -Exchange $exchange
    $hash | Set-Content "$local\last-success.txt"
    @{name=$env:COMPUTERNAME;phase='Configuration script completed';time=(Get-Date).ToString('o')} | ConvertTo-Json | Set-Content $status
    Disable-ScheduledTask -TaskName Kod120-Lab-Configure -ErrorAction SilentlyContinue | Out-Null
} catch {
    @{name=$env:COMPUTERNAME;phase='Retry required';error=($_|Out-String);time=(Get-Date).ToString('o')} | ConvertTo-Json | Set-Content $status
} finally {try{Stop-Transcript}catch{}}
