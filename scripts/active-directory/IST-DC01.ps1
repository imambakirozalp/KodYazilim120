param($Config,$Exchange)
$ErrorActionPreference='Stop'
$domain=$Config.domain
$secure=ConvertTo-SecureString $Config.password -AsPlainText -Force
$domainRole=(Get-CimInstance Win32_ComputerSystem).DomainRole
if($domainRole -lt 4){
Import-Module ServerManager
$required='AD-Domain-Services','DNS','GPMC','Windows-Server-Backup'
$missing=Get-WindowsFeature $required | Where-Object {!$_.Installed}
if($missing){
    $installed=Install-WindowsFeature $missing.Name -IncludeManagementTools
    $installed | Out-Host
    if(!$installed.Success){throw 'Domain controller role installation failed'}
    if($installed.RestartNeeded.ToString() -eq 'Yes'){& (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Apply primary domain controller roles'}
}
Import-Module ADDSDeployment
    Install-ADDSForest -DomainName $domain -DomainNetbiosName $Config.netbios -InstallDns -SafeModeAdministratorPassword $secure -Force -NoRebootOnCompletion
    & (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Complete primary domain controller promotion'
    throw 'Domain promotion requires reboot'
}
Write-Host 'Configuring directory, DNS and DHCP services'
Import-Module ActiveDirectory
Import-Module DnsServer
foreach($zone in @(@($domain,'Domain'),@("_msdcs.$domain",'Forest'))){
    if(!(Get-DnsServerZone -Name $zone[0] -ErrorAction SilentlyContinue)){Add-DnsServerPrimaryZone -Name $zone[0] -ReplicationScope $zone[1] -DynamicUpdate Secure}
}
ipconfig /registerdns | Out-Null
nltest /dsregdns | Out-Null
if(!(Get-Service DHCPServer -ErrorAction SilentlyContinue)){Install-WindowsFeature DHCP -IncludeManagementTools | Out-Host}
Set-Service DHCPServer -StartupType Automatic
Start-Service DHCPServer
Import-Module DhcpServer
$dn=(Get-ADDomain).DistinguishedName
foreach($parent in 'Kullanicilar','Bilgisayarlar','Gruplar','Sunucular'){
    if(!(Get-ADOrganizationalUnit -Filter "Name -eq '$parent'" -SearchBase $dn -SearchScope OneLevel)){New-ADOrganizationalUnit -Name $parent -Path $dn}
}
foreach($dept in 'Yazilim','Sistem','IK','BilgiIslem','Test','Satis'){
    foreach($parent in 'Kullanicilar','Bilgisayarlar'){
        $path="OU=$parent,$dn"
        if(!(Get-ADOrganizationalUnit -Filter "Name -eq '$dept'" -SearchBase $path -SearchScope OneLevel)){New-ADOrganizationalUnit -Name $dept -Path $path}
    }
    if(!(Get-ADGroup -Filter "SamAccountName -eq 'GRP_$dept'")){New-ADGroup -Name "GRP_$dept" -GroupScope Global -GroupCategory Security -Path "OU=Gruplar,$dn"}
}
foreach($g in 'GRP_VPN_Gelistiriciler','GRP_Lokal_Adminler'){
    if(!(Get-ADGroup -Filter "SamAccountName -eq '$g'")){New-ADGroup -Name $g -GroupScope Global -GroupCategory Security -Path "OU=Gruplar,$dn"}
    foreach($member in 'GRP_Yazilim','GRP_Test'){Add-ADGroupMember $g $member -ErrorAction SilentlyContinue}
}
foreach($u in Import-Csv (Join-Path $Exchange 'kullanicilar.csv')){
    if(!(Get-ADUser -Filter "SamAccountName -eq '$($u.KullaniciAdi)'")){
        New-ADUser -Name "$($u.Ad) $($u.Soyad)" -GivenName $u.Ad -Surname $u.Soyad -SamAccountName $u.KullaniciAdi -UserPrincipalName "$($u.KullaniciAdi)@$domain" -Department $u.Departman -Path $u.OU -AccountPassword $secure -Enabled $true -ChangePasswordAtLogon $false
    }
    Add-ADGroupMember "GRP_$($u.Departman)" $u.KullaniciAdi -ErrorAction SilentlyContinue
}
Set-ADDefaultDomainPasswordPolicy -Identity $domain -MinPasswordLength 10 -ComplexityEnabled $true -PasswordHistoryCount 12 -LockoutThreshold 5 -LockoutDuration (New-TimeSpan -Minutes 30) -LockoutObservationWindow (New-TimeSpan -Minutes 30)
Set-DnsServerForwarder -IPAddress 1.1.1.1,8.8.8.8
foreach($net in '10.120.10.0/24','10.120.20.0/24','10.120.200.0/24'){
    $z=($net -replace '/24','').Split('.')[2..0] -join '.'
    $z="$z.in-addr.arpa"
    if(!(Get-DnsServerZone -Name $z -ErrorAction SilentlyContinue)){Add-DnsServerPrimaryZone -NetworkId $net -ReplicationScope Forest}
}
foreach($blocked in 'facebook.com','tiktok.com'){
    if(!(Get-DnsServerZone -Name $blocked -ErrorAction SilentlyContinue)){Add-DnsServerPrimaryZone -Name $blocked -ReplicationScope Domain}
    foreach($node in '@','www','*'){
        if(!(Get-DnsServerResourceRecord -ZoneName $blocked -Name $node -RRType A -ErrorAction SilentlyContinue)){Add-DnsServerResourceRecordA -ZoneName $blocked -Name $node -IPv4Address 127.0.0.1}
    }
}
if(!(Get-DnsServerResourceRecord -ZoneName $domain -Name intranet -RRType A -ErrorAction SilentlyContinue)){Add-DnsServerResourceRecordA -ZoneName $domain -Name intranet -IPv4Address 10.120.10.20 -CreatePtr}
if(!(Get-DhcpServerInDC | Where-Object DnsName -eq "IST-DC01.$domain")){Add-DhcpServerInDC -DnsName "IST-DC01.$domain" -IPAddress 10.120.10.10}
if(!(Get-DhcpServerv4Scope -ScopeId 10.120.10.0 -ErrorAction SilentlyContinue)){
    Add-DhcpServerv4Scope -Name Istanbul -StartRange 10.120.10.1 -EndRange 10.120.10.254 -SubnetMask 255.255.255.0 -State Active
    Add-DhcpServerv4ExclusionRange -ScopeId 10.120.10.0 -StartRange 10.120.10.1 -EndRange 10.120.10.50
}
Set-DhcpServerv4OptionValue -ScopeId 10.120.10.0 -Router 10.120.10.1 -DnsServer 10.120.10.10,10.120.20.10 -DnsDomain $domain -Force
foreach($p in 1,2){
    $ip="10.120.10.$(40+$p)"
    if(!(Get-DhcpServerv4Reservation -IPAddress $ip -ErrorAction SilentlyContinue)){Add-DhcpServerv4Reservation -ScopeId 10.120.10.0 -IPAddress $ip -ClientId "02-12-00-10-00-0$p" -Name "IST-PRN0$p" -Description 'Lab printer reservation; no physical printer supplied'}
}
# Separate AD sites ensure clients prefer the DC at their own location.
foreach($site in 'Istanbul','Ankara'){
    if(!(Get-ADReplicationSite -Filter "Name -eq '$site'")){New-ADReplicationSite -Name $site}
}
foreach($entry in @(@('10.120.10.0/24','Istanbul'),@('10.120.20.0/24','Ankara'))){if(!(Get-ADReplicationSubnet -Filter "Name -eq '$($entry[0])'")){New-ADReplicationSubnet -Name $entry[0] -Site $entry[1]}}
Move-ADDirectoryServer -Identity IST-DC01 -Site Istanbul -ErrorAction SilentlyContinue
$link=Get-ADReplicationSiteLink -Filter "Name -eq 'DEFAULTIPSITELINK'"
Set-ADReplicationSiteLink $link -SitesIncluded @{Add='Istanbul','Ankara'} -ReplicationFrequencyInMinutes 15
Write-Host 'Applying domain group policies'
if(Test-Path (Join-Path $Exchange 'scripts\DomainPolicies.ps1')){& (Join-Path $Exchange 'scripts\DomainPolicies.ps1') -Config $Config -Exchange $Exchange}
& (Join-Path $Exchange 'scripts\BackupLayout.ps1')
& schtasks.exe /Create /TN Kod120-SystemState-0200 /SC DAILY /ST 02:00 /RU SYSTEM /RL HIGHEST /TR 'wbadmin.exe start systemstatebackup -backupTarget:E: -quiet' /F
if($LASTEXITCODE -ne 0){throw 'System state backup schedule could not be created'}
# Windows Server Backup controls incremental/full mechanics; do not claim manual differential scheduling.
Get-ADUser -Filter * -SearchBase "OU=Kullanicilar,$dn" -Properties Department | Select-Object SamAccountName,Department,DistinguishedName | Export-Csv (Join-Path $Exchange 'reports\AD-users.csv') -NoTypeInformation
Get-ADDomain | Format-List * | Out-File (Join-Path $Exchange 'reports\AD-domain.txt')
Get-ADForest | Format-List * | Out-File (Join-Path $Exchange 'reports\AD-forest.txt')
Get-DhcpServerv4Scope | Export-Csv (Join-Path $Exchange 'reports\DHCP-Istanbul.csv') -NoTypeInformation
Get-DnsServerZone | Select-Object ZoneName,ZoneType,IsDsIntegrated | Export-Csv (Join-Path $Exchange 'reports\DNS-zones.csv') -NoTypeInformation
New-Item (Join-Path $Exchange 'status\IST-DC01.ready') -ItemType File -Force | Out-Null
Disable-ScheduledTask -TaskName Kod120-Lab-Configure -ErrorAction SilentlyContinue | Out-Null
