param($Config,$Exchange)
$ErrorActionPreference='Stop'
$subnet=if($env:COMPUTERNAME -eq 'IST-SRV01'){'10.120.10'}elseif($env:COMPUTERNAME -eq 'ANK-DC01'){'10.120.20'}else{throw 'Printer simulator is limited to the two lab print locations'}
foreach($last in 41,42){
    $ip="$subnet.$last"
    if(!(Get-NetIPAddress -IPAddress $ip -ErrorAction SilentlyContinue)){New-NetIPAddress -InterfaceAlias LAN -IPAddress $ip -PrefixLength 24 -SkipAsSource $true | Out-Null}
}
Copy-Item (Join-Path $Exchange 'scripts\LabPrinterSink.ps1') C:\KodLab\LabPrinterSink.ps1 -Force
if(!(Get-ScheduledTask Kod120-Lab-Printers -ErrorAction SilentlyContinue)){
    & schtasks.exe /Create /TN Kod120-Lab-Printers /SC ONSTART /RU SYSTEM /RL HIGHEST /TR 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\KodLab\LabPrinterSink.ps1' /F
    if($LASTEXITCODE -ne 0){throw 'Printer simulator task creation failed'}
    Set-ScheduledTask -TaskName Kod120-Lab-Printers -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([timespan]::Zero) -MultipleInstances IgnoreNew) | Out-Null
}
if((Get-ScheduledTask Kod120-Lab-Printers).State -ne 'Running'){Start-ScheduledTask Kod120-Lab-Printers}
if(!(Get-NetFirewallRule -DisplayName Kod120-Lab-Printers -ErrorAction SilentlyContinue)){New-NetFirewallRule -DisplayName Kod120-Lab-Printers -Direction Inbound -Action Allow -Protocol TCP -LocalPort 9100 -RemoteAddress 10.120.10.20 | Out-Null}
# The addresses represent classroom printer endpoints; captured jobs stay inside the lab.
