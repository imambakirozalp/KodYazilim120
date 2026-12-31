param($Config,$Exchange)
$ErrorActionPreference='Stop'
& (Join-Path $Exchange 'scripts\ClockTune.ps1')
& (Join-Path $Exchange 'scripts\LabControlQueue.ps1') -Config $Config -Exchange $Exchange
& (Join-Path $Exchange 'scripts\ProbeDomainController.ps1') -Config $Config -Exchange $Exchange
if(!(Test-Path 'C:\KodLab\FileServer-roles-v1.ok')){
$roles='FS-FileServer','FS-Resource-Manager','Web-Server','Web-Mgmt-Tools','Print-Server','UpdateServices','UpdateServices-WidDB','UpdateServices-Services'
$missing=Get-WindowsFeature $roles | Where-Object {!$_.Installed}
if($missing){
    $installed=Install-WindowsFeature $missing.Name -IncludeManagementTools
    $installed | Out-Host
    if(!$installed.Success){throw 'File, print, web and update server role installation failed'}
}
New-Item 'C:\KodLab\FileServer-roles-v1.ok' -ItemType File -Force | Out-Null
if($installed -and $installed.RestartNeeded.ToString() -eq 'Yes'){& (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Apply file and application server roles'}
}
$secure=ConvertTo-SecureString $Config.password -AsPlainText -Force
$cred=[pscredential]::new("$($Config.netbios)\Administrator",$secure)
if(!(Get-CimInstance Win32_ComputerSystem).PartOfDomain){
    if(!(Test-Path (Join-Path $Exchange 'status\IST-DC01.ready'))){throw 'Waiting for domain controller'}
    Add-Computer -DomainName $Config.domain -Credential $cred -OUPath 'OU=Sunucular,DC=kodyazilim120,DC=local' -Force
    & (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Apply file server domain membership'
    throw 'Domain join requires reboot'
}
Import-Module FileServerResourceManager
Import-Module PrintManagement
Import-Module WebAdministration
$base='D:\SirketPaylasim'
New-Item $base -ItemType Directory -Force | Out-Null
$adminSid=[System.Security.Principal.SecurityIdentifier]'S-1-5-32-544'
$admins=$adminSid.Translate([System.Security.Principal.NTAccount]).Value
$system='NT AUTHORITY\SYSTEM'
foreach($dept in 'Ortak','Yazilim','Test','IK','Satis','BilgiIslem'){
    $path=Join-Path $base $dept;New-Item $path -ItemType Directory -Force | Out-Null
    $acl=[System.Security.AccessControl.DirectorySecurity]::new();$acl.SetAccessRuleProtection($true,$false)
    foreach($entry in @(@($admins,'FullControl'),@($system,'FullControl'),@("$($Config.netbios)\Domain Admins",'FullControl'))){
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($entry[0],$entry[1],'ContainerInherit,ObjectInherit','None','Allow'))
    }
    if($dept -eq 'Ortak'){
        foreach($entry in @(@("$($Config.netbios)\Domain Users",'ReadAndExecute'),@("$($Config.netbios)\GRP_Sistem",'FullControl'))){$acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($entry[0],$entry[1],'ContainerInherit,ObjectInherit','None','Allow'))}
        if(!(Get-SmbShare -Name $dept -ErrorAction SilentlyContinue)){New-SmbShare -Name $dept -Path $path -ChangeAccess "$($Config.netbios)\Domain Users" -FullAccess "$($Config.netbios)\Domain Admins","$($Config.netbios)\GRP_Sistem" -FolderEnumerationMode AccessBased | Out-Null}
    }else{
        $group="$($Config.netbios)\GRP_$dept"
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($group,'Modify','ContainerInherit,ObjectInherit','None','Allow'))
        if(!(Get-SmbShare -Name $dept -ErrorAction SilentlyContinue)){New-SmbShare -Name $dept -Path $path -FullAccess $group,"$($Config.netbios)\Domain Admins" -FolderEnumerationMode AccessBased | Out-Null}
    }
    Set-Acl -Path $path -AclObject $acl
}
'Kod Yazilim 120 shared read-only information file.' | Set-Content "$base\Ortak\Bilgilendirme.txt"
# No explicit Deny for Domain Users: departmental users are also members of Domain Users.
if(!(Get-FsrmFileGroup -Name Kod120_Media_Executable -ErrorAction SilentlyContinue)){New-FsrmFileGroup -Name Kod120_Media_Executable -IncludePattern '*.mp3','*.mp4','*.avi','*.mkv','*.exe','*.bat' | Out-Null}
if(!(Get-FsrmFileGroup -Name Kod120_Archives -ErrorAction SilentlyContinue)){New-FsrmFileGroup -Name Kod120_Archives -IncludePattern '*.iso','*.rar','*.torrent' | Out-Null}
if(!(Get-FsrmQuota -Path "$base\Ortak" -ErrorAction SilentlyContinue)){New-FsrmQuota -Path "$base\Ortak" -Size 20GB -Description '20 GB Hard Quota; email threshold requires SMTP configuration' | Out-Null}
if(!(Get-FsrmQuota -Path "$base\IK" -ErrorAction SilentlyContinue)){New-FsrmQuota -Path "$base\IK" -Size 50GB -SoftLimit -Description '50 GB Soft Quota; email threshold requires SMTP configuration' | Out-Null}
foreach($x in @(@('Ortak','Kod120_Media_Executable'),@('IK','Kod120_Archives'))){if(!(Get-FsrmFileScreen -Path "$base\$($x[0])" -ErrorAction SilentlyContinue)){New-FsrmFileScreen -Path "$base\$($x[0])" -IncludeGroup $x[1] -Active | Out-Null}}
Copy-Item (Join-Path $Exchange 'scripts\LabSmtp.ps1') 'C:\KodLab\LabSmtp.ps1' -Force
$smtpSettings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit ([timespan]::Zero)
& schtasks.exe /Create /TN Kod120-Lab-SMTP /SC ONSTART /RU SYSTEM /RL HIGHEST /TR 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\KodLab\LabSmtp.ps1' /F
if($LASTEXITCODE -ne 0){throw 'Laboratory SMTP scheduled task could not be created'}
Set-ScheduledTask -TaskName Kod120-Lab-SMTP -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) -Settings $smtpSettings | Out-Null
Start-ScheduledTask -TaskName Kod120-Lab-SMTP
Set-FsrmSetting -SmtpServer 127.0.0.1 -FromEmailAddress fsrm@kodyazilim120.local -AdminEmailAddress admin@kodyazilim120.local
foreach($q in @(@('Ortak',85),@('IK',90))){
    $event=New-FsrmAction -Type Event -EventType Warning -Body "Kod120: [Quota Path] quota threshold reached: [Quota Used Percent]%"
    $mail=New-FsrmAction -Type Email -MailTo '[Admin Email]' -Subject 'Kod120 quota threshold notification' -Body 'Path: [Quota Path]; used: [Quota Used Percent] percent. Laboratory message; no external delivery.'
    $threshold=New-FsrmQuotaThreshold -Percentage $q[1] -Action $event,$mail
    Set-FsrmQuota -Path "$base\$($q[0])" -Threshold $threshold
}
if(!(Test-Path (Join-Path $Exchange 'reports\File-service-validation-run.json'))){
    & (Join-Path $Exchange 'scripts\StartFileServiceChecks.ps1')
}
@'
<!doctype html><html lang="tr"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Kod Yazılım | İntranet</title><style>body{font:18px system-ui;background:#102134;color:#ecf5ff;max-width:900px;margin:80px auto;padding:20px}h1{font-size:48px}a{color:#81d0ff}.card{background:#203b55;padding:24px;border-radius:16px;margin:16px 0}</style><p>KOD YAZILIM · T=120</p><h1>Şirket İçi Bilgi Portalı</h1><div class="card">İstanbul ve Ankara ofislerinin ortak dokümantasyon alanı.<p>Etki alanı: kodyazilim120.local</p><p>Sunucu: IST-SRV01 · 10.120.10.20</p></div><div class="card"><h2>Departman paylaşımları</h2>Ortak · Yazılım · Test · İnsan Kaynakları · Satış · Bilgi İşlem<p>Dosya Gezgini: \\IST-SRV01\Ortak</p></div><p>Kurumsal Altyapı Doğrulama Ortamı</p></html>
'@ | Set-Content 'C:\inetpub\wwwroot\index.html' -Encoding UTF8
Start-Website 'Default Web Site'
& (Join-Path $Exchange 'scripts\LabPrinters.ps1') -Config $Config -Exchange $Exchange
foreach($printer in @(@('IST-PRN01','10.120.10.41'),@('IST-PRN02','10.120.10.42'),@('ANK-PRN01','10.120.20.41'),@('ANK-PRN02','10.120.20.42'))){
    $port="IP_$($printer[1])"
    if(!(Get-PrinterPort -Name $port -ErrorAction SilentlyContinue)){Add-PrinterPort -Name $port -PrinterHostAddress $printer[1] -PortNumber 9100}
    if(!(Get-PrinterDriver -Name 'Generic / Text Only' -ErrorAction SilentlyContinue)){Add-PrinterDriver -Name 'Generic / Text Only'}
    if(!(Get-Printer -Name $printer[0] -ErrorAction SilentlyContinue)){Add-Printer -Name $printer[0] -DriverName 'Generic / Text Only' -PortName $port -Shared -ShareName $printer[0] -Published}
}
& (Join-Path $Exchange 'scripts\ExportPrinterDriver.ps1') -Config $Config -Exchange $Exchange
$wsusutil='C:\Program Files\Update Services\Tools\WsusUtil.exe'
if(!(Test-Path 'C:\KodLab\wsus-postinstall.ok')){
    New-Item 'D:\WSUS' -ItemType Directory -Force | Out-Null
    & $wsusutil postinstall CONTENT_DIR=D:\WSUS
    if($LASTEXITCODE -ne 0){throw "WSUS postinstall exit $LASTEXITCODE"}
    New-Item 'C:\KodLab\wsus-postinstall.ok' -ItemType File -Force | Out-Null
}
Import-Module UpdateServices
$wsus=Get-WsusServer -Name localhost -PortNumber 8530
foreach($name in 'Test_Ring','Production_Yazilim_Test','Production_Diger'){
    if(!$wsus.GetComputerTargetGroups().Where({$_.Name -eq $name})){$wsus.CreateComputerTargetGroup($name) | Out-Null}
}
$wc=$wsus.GetConfiguration();$wc.TargetingMode='Client';$wc.Save()
& (Join-Path $Exchange 'scripts\WsusPolicy.ps1') -Config $Config -Exchange $Exchange
Get-SmbShare | Select-Object Name,Path | Export-Csv (Join-Path $Exchange 'reports\File-shares.csv') -NoTypeInformation
Get-FsrmQuota | Format-List * | Out-File (Join-Path $Exchange 'reports\FSRM-quotas.txt')
Get-FsrmFileScreen | Format-List * | Out-File (Join-Path $Exchange 'reports\FSRM-file-screens.txt')
Get-Printer | Select-Object Name,ShareName,DriverName,PortName | Export-Csv (Join-Path $Exchange 'reports\Printers.csv') -NoTypeInformation
Invoke-WebRequest 'http://localhost' -UseBasicParsing | Select-Object StatusCode | Out-File (Join-Path $Exchange 'reports\Intranet-local-test.txt')
New-Item (Join-Path $Exchange 'status\IST-SRV01.ready') -ItemType File -Force | Out-Null
Disable-ScheduledTask -TaskName Kod120-Lab-Configure -ErrorAction SilentlyContinue | Out-Null
