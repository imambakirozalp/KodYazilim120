param($Config,$Exchange)
$ErrorActionPreference='Stop'
& (Join-Path $Exchange 'scripts\ClockTune.ps1')
& (Join-Path $Exchange 'scripts\LabControlQueue.ps1') -Config $Config -Exchange $Exchange
$isIstanbul=$env:COMPUTERNAME -eq 'IST-RTR01'
if($env:COMPUTERNAME -notin @('IST-RTR01','ANK-RTR01')){throw 'Routing configuration is limited to the two lab routers'}
$readyPath=Join-Path $Exchange "status\$env:COMPUTERNAME.ready"
Remove-Item -LiteralPath $readyPath -Force -ErrorAction SilentlyContinue
function Test-LabLearnedRipRoute([object[]]$Routes,[string]$ExpectedPrefix,[string]$ExpectedInterface){
    return @($Routes | Where-Object {
        [string]$_.DestinationPrefix -eq $ExpectedPrefix -and
        [string]$_.InterfaceAlias -eq $ExpectedInterface -and
        [string]$_.Protocol -eq 'Rip' -and
        [int]$_.RouteMetric -lt 500 -and
        [string]$_.State -ne 'Dead'
    }).Count -gt 0
}

$remote=if($isIstanbul){'ANK-RTR01'}else{'IST-RTR01'}
$peer=if($isIstanbul){'192.168.1.121'}else{'192.168.1.120'}
$secure=ConvertTo-SecureString $Config.password -AsPlainText -Force
if(!(Test-Path 'C:\KodLab\RRAS-roles-v1.ok')){
$roles=@('RemoteAccess','DirectAccess-VPN','Routing','RSAT-RemoteAccess','NPAS')
$missing=Get-WindowsFeature $roles | Where-Object {!$_.Installed}
if($missing){
    $installed=Install-WindowsFeature $missing.Name -IncludeManagementTools
    $installed | Out-Host
    if(!$installed.Success){throw 'Routing and NPS role installation failed'}
}
New-Item 'C:\KodLab\RRAS-roles-v1.ok' -ItemType File -Force | Out-Null
if($installed -and $installed.RestartNeeded.ToString() -eq 'Yes'){& (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Apply routing and VPN server roles'}
}
Import-Module RemoteAccess
if(!(Test-Path (Join-Path $Exchange "reports\$env:COMPUTERNAME-NPS-command-help.txt"))){netsh nps add np '?' | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-NPS-command-help.txt")}
if(!(Test-Path (Join-Path $Exchange "reports\$env:COMPUTERNAME-RIP-command-help.txt"))){netsh routing ip rip add interface '?' | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-RIP-command-help.txt")}
if(!(Test-Path 'C:\KodLab\RRAS-installed.ok')){
    Install-RemoteAccess -VpnType VpnS2S -Legacy
    New-Item 'C:\KodLab\RRAS-installed.ok' -ItemType File -Force | Out-Null
}
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' -Name IPEnableRouter -Value 1
Get-NetIPInterface -AddressFamily IPv4 | Where-Object InterfaceAlias -in @('LAN','WAN') | Set-NetIPInterface -Forwarding Enabled
if(!(Test-Path 'C:\KodLab\RRAS-auth-v3.ok')){
    Set-VpnAuthProtocol -UserAuthProtocolAccepted MsChapv2,EAP -TunnelAuthProtocolsAdvertised PreSharedKey -SharedSecret $Config.psk
    Restart-Service RemoteAccess -Force
    New-Item 'C:\KodLab\RRAS-auth-v3.ok' -ItemType File -Force | Out-Null
}
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\RemoteAccess\Parameters' -Name AllowL2TPWeakCrypto -Type DWord -Value 0
# L2TP PSK is configured in RRAS, not stored in a profile that logs the shared secret.
netsh ras set ikev2connection machinecertauth=disable | Out-Null
$natReport=Join-Path $Exchange "reports\$env:COMPUTERNAME-NAT.txt"
if(!(Test-Path 'C:\KodLab\NAT-readback-v1.ok') -or !(Test-Path $natReport)){
    function Test-LabNatConfiguration([string]$Text){
        $blocks=@($Text -split '(?m)(?=^NAT [^\r\n]+ Configuration)')
        $wan=@($blocks | Where-Object {$_ -match '^NAT WAN Configuration'})
        $lan=@($blocks | Where-Object {$_ -match '^NAT LAN Configuration'})
        return $wan.Count -eq 1 -and $lan.Count -eq 1 -and $wan[0] -match '(?m)^Mode\s+:\s+Address and Port Translation\s*$' -and $lan[0] -match '(?m)^Mode\s+:\s+Private Interface\s*$'
    }
    $natOutput=& netsh.exe routing ip nat show interface
    if($LASTEXITCODE -ne 0 -or !(Test-LabNatConfiguration ($natOutput -join "`n"))){
        & netsh.exe routing ip nat install | Out-Host
        & netsh.exe routing ip nat add interface name=WAN mode=full | Out-Host
        & netsh.exe routing ip nat add interface name=LAN mode=private | Out-Host
        $natOutput=& netsh.exe routing ip nat show interface
    }
    $natOutput | Out-File $natReport
    if(!(Test-LabNatConfiguration ($natOutput -join "`n"))){throw 'NAT read-back did not confirm a full WAN and a private LAN interface'}
    New-Item 'C:\KodLab\NAT-readback-v1.ok' -ItemType File -Force | Out-Null
}
if(!(Test-Path 'C:\KodLab\RRAS-pools-v2.ok')){
    if($isIstanbul){
        # Reserve the first pool for the permanent Ankara connection before remote clients start.
        Set-VpnIPAddressAssignment -IPAssignmentMethod StaticPool -IPAddressRange @('10.120.254.1','10.120.254.2')
        Add-VpnIPAddressRange -IPAddressRange @('10.120.200.1','10.120.200.254')
    }else{
        Set-VpnIPAddressAssignment -IPAssignmentMethod StaticPool -IPAddressRange @('10.120.253.1','10.120.253.2')
    }
    New-Item 'C:\KodLab\RRAS-pools-v2.ok' -ItemType File -Force | Out-Null
}
if(!(Get-LocalUser -Name $remote -ErrorAction SilentlyContinue)){
    New-LocalUser -Name $remote -Password $secure -Description 'RRAS demand-dial peer account' -PasswordNeverExpires | Out-Null
    netsh ras set user name=$remote dialin=permit | Out-Host
}
& (Join-Path $Exchange 'scripts\NpsPolicies.ps1') -Config $Config -Exchange $Exchange

if((Get-Service RemoteAccess).Status -ne 'Running'){Start-Service RemoteAccess}
$existingS2S=Get-VpnS2SInterface -Name $remote -ErrorAction SilentlyContinue
if($existingS2S -and ([string]$existingS2S.ResponderAuthenticationMethod -ne 'PSKOnly' -or !(Test-Path 'C:\KodLab\S2S-psk-v3.ok'))){
    try {
        Set-VpnS2SInterface -Name $remote -ResponderAuthenticationMethod PSKOnly -SharedSecret $Config.psk -Force | Out-Host
        New-Item 'C:\KodLab\S2S-psk-v3.ok' -ItemType File -Force | Out-Null
    } catch {
        Remove-VpnS2SInterface -Name $remote -Force
    }
}
if(!(Get-VpnS2SInterface -Name $remote -ErrorAction SilentlyContinue)){
    $remoteNetwork=if($isIstanbul){'10.120.20.0/24:500'}else{'10.120.10.0/24:500'}
    Add-VpnS2SInterface -Name $remote -Destination $peer -Protocol L2TP -AuthenticationMethod EAP -EapMethod EAP-MSCHAPv2 -ResponderAuthenticationMethod PSKOnly -SharedSecret $Config.psk -UserName "$remote\$env:COMPUTERNAME" -Password $Config.password -Persistent:(!$isIstanbul) -AdminStatus $true -EncryptionType RequireEncryption -IPv4Subnet $remoteNetwork | Out-Host
    New-Item 'C:\KodLab\S2S-psk-v3.ok' -ItemType File -Force | Out-Null
}
$peerConfiguration=Get-VpnS2SInterface -Name $remote | Select-Object Name,Destination,Protocol,AuthenticationMethod,EapMethod,ResponderAuthenticationMethod,EncryptionType,Persistent,ConnectionState,IPv4Subnet
@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');Interface=$peerConfiguration;ConnectionTestsCompleted=$false} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $Exchange "reports\$env:COMPUTERNAME-S2S-configuration.json")
foreach($entry in @(@('Kod120-L2TP','UDP',@('500','4500','1701')),@('Kod120-RIP','UDP',@('520')))){
    if(!(Get-NetFirewallRule -DisplayName $entry[0] -ErrorAction SilentlyContinue)){New-NetFirewallRule -DisplayName $entry[0] -Direction Inbound -Action Allow -Protocol $entry[1] -LocalPort $entry[2] | Out-Null}
}
if(!(Get-NetFirewallRule -DisplayName Kod120-ICMP -ErrorAction SilentlyContinue)){New-NetFirewallRule -DisplayName Kod120-ICMP -Direction Inbound -Protocol ICMPv4 -Action Allow | Out-Null}
Start-Service RemoteAccess
if(!$isIstanbul -and (Get-VpnS2SInterface -Name $remote).ConnectionState -notin @('Connected','Connecting')){try{Connect-VpnS2SInterface -Name $remote -ErrorAction Stop}catch{Write-Warning $_.Exception.Message}}
# Bind RIP to the demand-dial interface only after its peer connection exists.
if((Get-VpnS2SInterface -Name $remote).ConnectionState -ne 'Connected'){throw 'Waiting for L2TP site-to-site peer before RIP configuration'}
netsh routing ip rip install | Out-Host
netsh routing ip set preferenceforprotocol proto=rip preflevel=2 | Out-Host
netsh routing ip rip add interface name=LAN | Out-Host
netsh routing ip rip add interface name=$remote | Out-Host
netsh routing ip rip set interface name=LAN announce=rip2 accept=rip2 updatemode=periodic | Out-Host
if($LASTEXITCODE -ne 0){throw 'RIP v2 could not be configured on the LAN interface'}
netsh routing ip rip set interface name=$remote announce=rip2 accept=rip2 updatemode=periodic | Out-Host
if($LASTEXITCODE -ne 0){throw 'RIP v2 could not be configured on the site-to-site interface'}
netsh routing ip show interface | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-routing-interfaces.txt")
netsh routing ip rip show interface | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-RIP.txt")
Get-VpnS2SInterface | Select-Object Name,Destination,Protocol,AuthenticationMethod,ConnectionState,IPv4Subnet,Persistent,AutoConnectEnabled | Format-List | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-VPN.txt")
$activeRoutes=@(Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore)
$activeRoutes | Export-Csv (Join-Path $Exchange "reports\$env:COMPUTERNAME-routes.csv") -NoTypeInformation
$expectedRemotePrefix=if($isIstanbul){'10.120.20.0/24'}else{'10.120.10.0/24'}
$ripPassed=Test-LabLearnedRipRoute -Routes $activeRoutes -ExpectedPrefix $expectedRemotePrefix -ExpectedInterface $remote
@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');ExpectedRemotePrefix=$expectedRemotePrefix;ExpectedPeerInterface=$remote;Passed=$ripPassed;MatchingRoutes=@($activeRoutes | Where-Object {$_.DestinationPrefix -eq $expectedRemotePrefix} | Select-Object DestinationPrefix,InterfaceAlias,Protocol,RouteMetric,NextHop,State)} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $Exchange "reports\$env:COMPUTERNAME-RIP-validation.json")
if(!$ripPassed){throw 'Waiting for an active RIP-learned remote LAN route through the site-to-site interface; the metric-500 bootstrap route is insufficient'}
if((Get-VpnS2SInterface -Name $remote).ConnectionState -ne 'Connected'){throw 'Waiting for L2TP site-to-site peer to connect'}
if($isIstanbul){& (Join-Path $Exchange 'scripts\VpnAccessFilters.ps1') -Config $Config -Exchange $Exchange}
New-Item (Join-Path $Exchange "status\$env:COMPUTERNAME.ready") -ItemType File -Force | Out-Null
Disable-ScheduledTask -TaskName Kod120-Lab-Configure -ErrorAction SilentlyContinue | Out-Null
