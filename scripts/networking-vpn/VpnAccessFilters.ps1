param($Config,$Exchange)
$ErrorActionPreference='Stop'
$servers='10.120.10.10','10.120.10.20','10.120.20.10'
if(!(Test-Path 'C:\KodLab\VPN-server-access-v1.ok')){
    $in=@($servers | ForEach-Object {"10.120.200.0/24:$($_)/32:ANY:0:0"})
    $out=@($servers | ForEach-Object {"$($_)/32:10.120.200.0/24:ANY:0:0"})
    Add-RemoteAccessIpFilter -InterfaceAlias Internal -Direction Inbound -AddressFamily IPv4 -Action Deny -List $in
    Add-RemoteAccessIpFilter -InterfaceAlias Internal -Direction Outbound -AddressFamily IPv4 -Action Deny -List $out
    New-Item 'C:\KodLab\VPN-server-access-v1.ok' -ItemType File -Force | Out-Null
}
@('Inbound','Outbound' | ForEach-Object {Get-RemoteAccessIpFilter -InterfaceAlias Internal -Direction $_}) | Format-List * | Out-File (Join-Path $Exchange 'reports\VPN-server-access-filters.txt')
