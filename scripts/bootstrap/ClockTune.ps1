$ErrorActionPreference='Stop'
if(Test-Path 'C:\KodLab\ClockTune-v2.ok'){return}
$serviceKey='HKLM:\SYSTEM\CurrentControlSet\Services\VBoxService'
if(!(Test-Path $serviceKey)){return}
$image=(Get-ItemProperty $serviceKey).ImagePath
if($image -notmatch '--timesync-set-threshold'){
    Set-ItemProperty $serviceKey ImagePath ($image+' --timesync-set-threshold 1000 --timesync-set-start --timesync-max-latency 5000')
}
Restart-Service VBoxService -Force
New-Item 'C:\KodLab\ClockTune-v2.ok' -ItemType File -Force | Out-Null
