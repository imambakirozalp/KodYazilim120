param($Config,$Exchange)
$ErrorActionPreference='Stop'
& (Join-Path $Exchange 'scripts\ClockTune.ps1')
Import-Module GroupPolicy
Import-Module ActiveDirectory
$dn=(Get-ADDomain).DistinguishedName
function Ensure-Gpo($name,$targets){
    $g=Get-GPO -Name $name -ErrorAction SilentlyContinue
    if(!$g){$g=New-GPO -Name $name}
    foreach($target in $targets){
        if(!(Get-GPInheritance -Target $target).GpoLinks.Where({$_.DisplayName -eq $name})) {New-GPLink -Name $name -Target $target -LinkEnabled Yes | Out-Null}
    }
    return $g
}
$password=Ensure-Gpo 'GPO_Domain_Password_Policy' @($dn)
Set-GPRegistryValue -Name $password.DisplayName -Key 'HKLM\Software\Kod120' -ValueName PasswordPolicyConfigured -Type DWord -Value 1 | Out-Null
$gpath="\\$($Config.domain)\SYSVOL\$($Config.domain)\Policies\{$($password.Id)}"
$security="$gpath\Machine\Microsoft\Windows NT\SecEdit"
New-Item $security -ItemType Directory -Force | Out-Null
@'
[Unicode]
Unicode=yes
[Version]
signature="$CHICAGO$"
Revision=1
[System Access]
MinimumPasswordLength=10
PasswordComplexity=1
PasswordHistorySize=12
LockoutBadCount=5
ResetLockoutCount=30
LockoutDuration=30
'@ | Set-Content "$security\GptTmpl.inf" -Encoding Unicode
$obj="CN={$($password.Id)},CN=Policies,CN=System,$dn"
Set-ADObject $obj -Replace @{gPCMachineExtensionNames='[{827D319E-6EAC-11D2-A4EA-00C04F79F83A}{803E14A0-B4FB-11D0-A0D0-00A0C90F574B}]'}
$usb=Ensure-Gpo 'GPO_Disable_USB_Storage' @("OU=IK,OU=Kullanicilar,$dn","OU=IK,OU=Bilgisayarlar,$dn")
foreach($hive in 'HKCU','HKLM'){Set-GPRegistryValue -Name $usb.DisplayName -Key "$hive\Software\Policies\Microsoft\Windows\RemovableStorageDevices" -ValueName Deny_All -Type DWord -Value 1 | Out-Null}
$apps=Ensure-Gpo 'GPO_Software_Restriction' @("OU=Satis,OU=Kullanicilar,$dn")
Set-GPRegistryValue -Name $apps.DisplayName -Key 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer' -ValueName DisallowRun -Type DWord -Value 1 | Out-Null
Set-GPRegistryValue -Name $apps.DisplayName -Key 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\DisallowRun' -ValueName 1 -Type String -Value utorrent.exe | Out-Null
Set-GPRegistryValue -Name $apps.DisplayName -Key 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\DisallowRun' -ValueName 2 -Type String -Value steam.exe | Out-Null
& (Join-Path $Exchange 'scripts\ClearExtraSoftwarePolicy.ps1') -GpoName $apps.DisplayName
$local=Ensure-Gpo 'GPO_Local_Admin_Rights' @("OU=Yazilim,OU=Bilgisayarlar,$dn","OU=Test,OU=Bilgisayarlar,$dn")
Set-GPRegistryValue -Name $local.DisplayName -Key 'HKLM\Software\Kod120' -ValueName LocalAdminConfigured -Type DWord -Value 1 | Out-Null
$gpath="\\$($Config.domain)\SYSVOL\$($Config.domain)\Policies\{$($local.Id)}"
$dir="$gpath\Machine\Preferences\Groups";New-Item $dir -ItemType Directory -Force | Out-Null
$sid=(Get-ADGroup GRP_Lokal_Adminler).SID.Value
@"
<?xml version="1.0" encoding="utf-8"?>
<Groups clsid="{3125E937-EB16-4b4c-9934-544FC6D24D26}"><Group clsid="{6D4A79E4-529C-4481-ABD0-F5BD7EA93BA7}" name="Administrators (built-in)" image="2" changed="$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" uid="{96358D6E-0D32-492D-87A4-584EA848CFA1}"><Properties action="U" newName="" description="" deleteAllUsers="0" deleteAllGroups="0" removeAccounts="0" groupSid="S-1-5-32-544" groupName="Administrators (built-in)"><Members><Member name="$($Config.netbios)\GRP_Lokal_Adminler" action="ADD" sid="$sid"/></Members></Properties></Group></Groups>
"@ | Set-Content "$dir\Groups.xml" -Encoding UTF8
Set-ADObject "CN={$($local.Id)},CN=Policies,CN=System,$dn" -Replace @{gPCMachineExtensionNames='[{17D89FEC-5C44-4972-B12D-241CAEF74509}{79F92669-4224-476C-9C5C-6EFB4D87DF4A}][{35378EAC-683F-11D2-A89A-00C04FBBCFA2}{D02B1F72-3407-48AE-BA88-E8213C6761F1}]'}
$wsus=Ensure-Gpo 'GPO_WSUS_Client_Config' @("OU=Bilgisayarlar,$dn")
$wu='HKLM\Software\Policies\Microsoft\Windows\WindowsUpdate'
foreach($v in 'WUServer','WUStatusServer'){Set-GPRegistryValue -Name $wsus.DisplayName -Key $wu -ValueName $v -Type String -Value 'http://10.120.10.20:8530' | Out-Null}
foreach($v in @(@('UseWUServer',1),@('NoAutoUpdate',0),@('AUOptions',4),@('ScheduledInstallDay',0),@('ScheduledInstallTime',3))){Set-GPRegistryValue -Name $wsus.DisplayName -Key "$wu\AU" -ValueName $v[0] -Type DWord -Value ([int]$v[1]) | Out-Null}
foreach($entry in @(@('BilgiIslem','Test_Ring'),@('Yazilim','Production_Yazilim_Test'),@('Test','Production_Yazilim_Test'),@('IK','Production_Diger'),@('Satis','Production_Diger'),@('Sistem','Production_Diger'))){
    $g=Ensure-Gpo "GPO_WSUS_Ring_$($entry[0])" @("OU=$($entry[0]),OU=Bilgisayarlar,$dn")
    Set-GPRegistryValue -Name $g.DisplayName -Key $wu -ValueName TargetGroupEnabled -Type DWord -Value 1 | Out-Null
    Set-GPRegistryValue -Name $g.DisplayName -Key $wu -ValueName TargetGroup -Type String -Value $entry[1] | Out-Null
}
$print=Ensure-Gpo 'GPO_Deploy_Printers' @("OU=Kullanicilar,$dn")
Set-GPRegistryValue -Name $print.DisplayName -Key 'HKCU\Software\Kod120' -ValueName PrintersConfigured -Type DWord -Value 1 | Out-Null
$printDir="\\$($Config.domain)\SYSVOL\$($Config.domain)\Policies\{$($print.Id)}\User\Preferences\Printers"
New-Item $printDir -ItemType Directory -Force | Out-Null
$items=@()
foreach($mapping in @(@('IST-PRN01','Yazilim','IK'),@('ANK-PRN01','Test','Satis'))){
    $filters=@()
    foreach($dept in $mapping[1..2]){$sid=(Get-ADGroup "GRP_$dept").SID.Value;$filters+="<FilterGroup name=`"$($Config.netbios)\GRP_$dept`" not=`"0`" bool=`"OR`" userContext=`"1`" primaryGroup=`"0`" localGroup=`"0`" sid=`"$sid`"/>"}
    $items+="<SharedPrinter clsid=`"{9A5E9697-9095-436d-A0EE-4D128FDFBCE5}`" name=`"$($mapping[0])`" status=`"$($mapping[0])`" image=`"2`" changed=`"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`" uid=`"{$([guid]::NewGuid())}`" userContext=`"1`"><Properties action=`"U`" path=`"\\IST-SRV01\$($mapping[0])`" default=`"1`" skipLocal=`"0`" deleteAll=`"0`" persistent=`"1`" deleteMaps=`"0`" port=`"`"/><Filters>$($filters -join '')</Filters></SharedPrinter>"
}
"<?xml version=`"1.0`" encoding=`"utf-8`"?><Printers clsid=`"{1F577D12-3D1B-471e-A1B7-060317597B9C}`">$($items -join '')</Printers>" | Set-Content "$printDir\Printers.xml" -Encoding UTF8
Set-ADObject "CN={$($print.Id)},CN=Policies,CN=System,$dn" -Replace @{gPCUserExtensionNames='[{35378EAC-683F-11D2-A89A-00C04FBBCFA2}{D02B1F72-3407-48AE-BA88-E8213C6761F1}][{BC75B1ED-5833-4858-9BB8-CBF0B166DF9D}{A8C42CEA-CDB8-4388-97F4-5831F933DA84}]'}
Get-GPO -All -Domain $Config.domain | Select-Object DisplayName,Id,DomainName,GpoStatus | Export-Csv (Join-Path $Exchange 'reports\Group-Policies.csv') -NoTypeInformation
try{
    Get-GPOReport -All -Domain $Config.domain -Server "IST-DC01.$($Config.domain)" -ReportType Html -Path (Join-Path $Exchange 'reports\Group-Policies.html')
}catch{
    $_ | Out-String | Set-Content (Join-Path $Exchange 'reports\Group-Policies-report-error.txt')
    Write-Warning 'GPO settings were saved, but the HTML report failed; verify policies on the clients separately.'
}
