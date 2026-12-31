param($Config,$Exchange)
$ErrorActionPreference='Stop'
& (Join-Path $Exchange 'scripts\ClockTune.ps1')
Import-Module VpnClient
if(!(Get-VpnConnection -Name KodYazilim120 -AllUserConnection -ErrorAction SilentlyContinue)){
    Add-VpnConnection -Name KodYazilim120 -ServerAddress 192.168.1.120 -TunnelType L2tp -L2tpPsk $Config.psk -AuthenticationMethod MSChapv2 -EncryptionLevel Required -SplitTunneling -AllUserConnection -Force
}
foreach($ip in '10.120.10.10','10.120.10.20','10.120.20.10'){
    Add-VpnConnectionRoute -ConnectionName KodYazilim120 -DestinationPrefix "$ip/32" -AllUserConnection -ErrorAction SilentlyContinue
}
Get-VpnConnection -Name KodYazilim120 -AllUserConnection | Select-Object Name,ServerAddress,TunnelType,AuthenticationMethod,EncryptionLevel,SplitTunneling,ConnectionStatus | Format-List | Out-File (Join-Path $Exchange 'reports\VPN-client-profile.txt')
# VPN validation will be enabled after NPS policy and both site routers are verified.
New-Item (Join-Path $Exchange 'status\VPN-CL01.profile-ready') -ItemType File -Force | Out-Null
Disable-ScheduledTask -TaskName Kod120-Lab-Configure -ErrorAction SilentlyContinue | Out-Null
