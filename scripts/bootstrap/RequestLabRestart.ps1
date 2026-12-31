param([string]$Exchange,[string]$Reason='Continue laboratory configuration')
$ErrorActionPreference='Stop'
$allowed=@('IST-DC01','IST-SRV01','IST-RTR01','ANK-DC01','ANK-RTR01','IST-CL01','ANK-CL01','VPN-CL01')
if($env:COMPUTERNAME -notin $allowed){throw 'Restart requests are restricted to the eight lab guests'}
$folder=Join-Path $Exchange 'reboot'
New-Item $folder -ItemType Directory -Force | Out-Null
$requestPath=Join-Path $folder ($env:COMPUTERNAME+'.json')
@{VM=$env:COMPUTERNAME;Requested=(Get-Date).ToString('o');Reason=$Reason} | ConvertTo-Json | Set-Content $requestPath -Encoding UTF8
# A normal shutdown avoids the VirtualBox NEM reset path that crashed during guest reboots.
& shutdown.exe /s /f /t 5 /d p:4:1 /c $Reason
if($LASTEXITCODE -ne 0){Remove-Item -LiteralPath $requestPath -Force;throw 'The guest refused its requested shutdown'}
throw "Lab cold restart requested: $Reason"
