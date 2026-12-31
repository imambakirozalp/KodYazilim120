param([switch]$Resume,[switch]$FirstLogon)
$ErrorActionPreference='Stop'
$root='C:\KodLab'
New-Item $root -ItemType Directory -Force | Out-Null
if(!$Resume){
    Copy-Item "$PSScriptRoot\LabConfig.json","$PSScriptRoot\Runner.ps1","$PSScriptRoot\Bootstrap.ps1" $root -Force
    @"
@echo off
reg.exe query HKLM\SYSTEM\Setup /v SystemSetupInProgress | findstr.exe /r /c:"0x0$" >nul
if errorlevel 1 exit /b 0
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\KodLab\Bootstrap.ps1 -Resume
"@ | Set-Content "$root\Bootstrap-Ready.cmd" -Encoding ASCII
    $bootstrapStart=(Get-Date).AddMinutes(1).ToString('s')
    @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
<Triggers><TimeTrigger><Repetition><Interval>PT1M</Interval><StopAtDurationEnd>false</StopAtDurationEnd></Repetition><StartBoundary>$bootstrapStart</StartBoundary><Enabled>true</Enabled></TimeTrigger></Triggers>
<Principals><Principal id="System"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
<Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><StartWhenAvailable>true</StartWhenAvailable><Enabled>true</Enabled><ExecutionTimeLimit>PT2H</ExecutionTimeLimit></Settings>
<Actions Context="System"><Exec><Command>C:\Windows\System32\cmd.exe</Command><Arguments>/d /c C:\KodLab\Bootstrap-Ready.cmd</Arguments><WorkingDirectory>C:\KodLab</WorkingDirectory></Exec></Actions>
</Task>
"@ | Set-Content "$root\Bootstrap-Task.xml" -Encoding Unicode
    $register=@"
@echo off
schtasks.exe /Create /TN Kod120-Lab-Bootstrap /XML "C:\KodLab\Bootstrap-Task.xml" /RU SYSTEM /F >>"C:\KodLab\Bootstrap-Task-Setup.log" 2>&1
exit /b 0
"@
    $register | Set-Content "$root\Register-Bootstrap.cmd" -Encoding ASCII
    $setupDirectory=Join-Path $env:windir 'Setup\Scripts'
    New-Item $setupDirectory -ItemType Directory -Force | Out-Null
    $setupComplete=Join-Path $setupDirectory 'SetupComplete.cmd'
    $previousSetup=Join-Path $setupDirectory 'SetupComplete.before-Kod120.cmd'
    if(!(Test-Path $setupComplete) -or !([string](Get-Content $setupComplete -Raw)).Contains('Kod120-Register-Bootstrap')){
        if(Test-Path $setupComplete){Copy-Item $setupComplete $previousSetup -Force}
        @"
@echo off
rem Kod120-Register-Bootstrap
call "C:\KodLab\Register-Bootstrap.cmd"
if exist "%WINDIR%\Setup\Scripts\SetupComplete.before-Kod120.cmd" call "%WINDIR%\Setup\Scripts\SetupComplete.before-Kod120.cmd"
exit /b 0
"@ | Set-Content $setupComplete -Encoding ASCII
    }
    & $env:ComSpec /c "$root\Register-Bootstrap.cmd" | Out-Null
    $runOnce='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
    New-ItemProperty -Path $runOnce -Name Kod120Bootstrap -Value 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\KodLab\Bootstrap.ps1 -Resume -FirstLogon' -PropertyType String -Force | Out-Null
    exit
}
if(!$FirstLogon -and (Get-ItemProperty 'HKLM:\SYSTEM\Setup').SystemSetupInProgress -ne 0){exit}
if(Test-Path "$root\Bootstrap.ok"){exit}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$principal=[Security.Principal.WindowsPrincipal]::new($identity)
if($identity.User.Value -ne 'S-1-5-18' -and !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){exit}
$bootstrapMutex=[Threading.Mutex]::new($false,'Global\Kod120-Bootstrap')
try{$ownsBootstrap=$bootstrapMutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$ownsBootstrap=$true}
if(!$ownsBootstrap){$bootstrapMutex.Dispose();exit}
Start-Transcript "$root\Bootstrap.log" -Append
try {
    $cfg=Get-Content "$root\LabConfig.json" -Raw | ConvertFrom-Json
    if($env:COMPUTERNAME -ne $cfg.name){throw 'Unexpected VM hostname'}
    foreach($nic in $cfg.nics){
        $adapter=Get-NetAdapter | Where-Object {($_.MacAddress -replace '-','') -eq $nic.mac}
        if(!$adapter){throw "NIC missing: $($nic.mac)"}
        if($adapter.Name -ne $nic.alias){$adapter | Rename-NetAdapter -NewName $nic.alias}
        if($nic.ip){
            Set-NetIPInterface -InterfaceAlias $nic.alias -AddressFamily IPv4 -Dhcp Disabled
            Get-NetIPAddress -InterfaceAlias $nic.alias -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {$_.IPAddress -like '169.254.*'} | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
            $params=@{InterfaceAlias=$nic.alias;IPAddress=$nic.ip;PrefixLength=24}
            if($nic.gateway){$params.DefaultGateway=$nic.gateway}
            if(!(Get-NetIPAddress -InterfaceAlias $nic.alias -IPAddress $nic.ip -ErrorAction SilentlyContinue)){New-NetIPAddress @params | Out-Null}
        }
        if($cfg.name -eq 'VPN-CL01'){$dns=@('192.168.1.1')} elseif($cfg.name -like 'ANK-DC*'){$dns=@('10.120.20.10','10.120.10.10')} else {$dns=@('10.120.10.10','10.120.20.10')}
        Set-DnsClientServerAddress -InterfaceAlias $nic.alias -ServerAddresses $dns
        if($nic.alias -eq 'WAN'){Set-DnsClient -InterfaceAlias WAN -RegisterThisConnectionsAddress $false}
    }
    # Assign data volume letters deterministically inside this new VM only.
    Get-Volume | Where-Object {$_.DriveType -eq 'CD-ROM' -and $_.DriveLetter -in @('D','E')} | ForEach-Object {
        $free=([char[]](70..90) | Where-Object {!(Test-Path ("{0}:\" -f $_))} | Select-Object -First 1)
        if($free){Get-CimInstance Win32_Volume -Filter "DriveLetter='$($_.DriveLetter):'" | Set-CimInstance -Property @{DriveLetter="$free`:"} | Out-Null}
    }
    foreach($d in Get-Disk | Where-Object {$_.PartitionStyle -eq 'RAW' -and $_.Number -ne 0}){
        $letter=if($cfg.name -eq 'IST-DC01'){'E'}else{'D'}
        $d | Initialize-Disk -PartitionStyle GPT -PassThru | New-Partition -UseMaximumSize -DriveLetter $letter | Format-Volume -FileSystem NTFS -NewFileSystemLabel KodLabData -Confirm:$false | Out-Null
    }
    $ga=Get-PSDrive -PSProvider FileSystem | ForEach-Object {Join-Path $_.Root 'VBoxWindowsAdditions.exe'} | Where-Object {Test-Path $_} | Select-Object -First 1
    if(!$ga){throw 'Guest Additions media missing'}
    $certDir=Join-Path (Split-Path $ga) 'cert'
    $certutil=Join-Path $certDir 'VBoxCertUtil.exe'
    if(Test-Path $certutil){Get-ChildItem $certDir -Filter '*.cer' | ForEach-Object {& $certutil add-trusted-publisher $_.FullName --root $_.FullName}}
    $process=Start-Process $ga -ArgumentList '/S' -PassThru -Wait -WindowStyle Hidden
    if($process.ExitCode -notin @(0,3010)){throw "Guest Additions exit $($process.ExitCode)"}
    $command='powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\KodLab\Runner.ps1'
    & schtasks.exe /Create /TN Kod120-Lab-Configure /SC MINUTE /MO 1 /RU SYSTEM /RL HIGHEST /TR $command /F
    if($LASTEXITCODE -ne 0){throw "Scheduled task creation exit $LASTEXITCODE"}
    $settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 2)
    Set-ScheduledTask -TaskName Kod120-Lab-Configure -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) -Settings $settings | Out-Null
    try{& schtasks.exe /Change /TN Kod120-Lab-Bootstrap /Disable 2>&1 | Out-Null}catch{}
    'BOOTSTRAP_OK' | Set-Content "$root\Bootstrap.ok"
    # Complete driver loading with a clean shutdown and host-controlled start.
    # This avoids the VirtualBox guest-reset path that has crashed this lab.
    $exchange='\\VBOXSVR\LabExchange'
    if(!(Test-Path $exchange)){& net.exe use Z: $exchange /persistent:no 2>&1 | Out-Null}
    if(Test-Path $exchange){
        $requestDirectory=Join-Path $exchange 'reboot'
        New-Item $requestDirectory -ItemType Directory -Force | Out-Null
        @{VM=$env:COMPUTERNAME;Requested=(Get-Date).ToString('o');Reason='Load newly installed Guest Additions drivers'} | ConvertTo-Json | Set-Content (Join-Path $requestDirectory "$env:COMPUTERNAME.json")
    }else{Write-Warning 'Shared folder is not ready; start this VM again after it shuts down'}
    & shutdown.exe /s /f /t 10 /d p:4:1 /c 'Kod120 initial guest driver cold start'
    if($LASTEXITCODE -ne 0){throw 'The initial guest-driver shutdown could not be scheduled'}
} catch {$_ | Out-String | Add-Content "$root\Bootstrap.error.txt";throw} finally {try{Stop-Transcript}finally{$bootstrapMutex.ReleaseMutex();$bootstrapMutex.Dispose()}}
