param($Config,$Exchange)
$ErrorActionPreference='Stop'
$readyPath=Join-Path $Exchange "status\$env:COMPUTERNAME.ready"
if(Test-Path $readyPath){Remove-Item $readyPath -Force}
$tests=[ordered]@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');Passed=$false;Checks=@()}
function Add-ClientCheck([string]$Name,[bool]$Passed,$Expected,$Actual){
    $tests.Checks+=@([pscustomobject]@{Name=$Name;Passed=$Passed;Expected=$Expected;Actual=$Actual})
}
try{
    & (Join-Path $Exchange 'scripts\ClockTune.ps1')
    if($env:COMPUTERNAME -notin @('IST-CL01','ANK-CL01') -or $Config.name -ne $env:COMPUTERNAME){throw 'Client configuration does not match the expected lab hostname'}
    $isIstanbul=$env:COMPUTERNAME -eq 'IST-CL01'
    $dept=if($isIstanbul){'Yazilim'}else{'Test'}
    $subnet=if($isIstanbul){'10.120.10'}else{'10.120.20'}
    $dc="$subnet.10"
    $dnsServers=if($isIstanbul){@('10.120.10.10','10.120.20.10')}else{@('10.120.20.10','10.120.10.10')}
    $domainDn=($Config.domain -split '\.' | ForEach-Object {"DC=$_"}) -join ','
    $expectedOu="OU=$dept,OU=Bilgisayarlar,$domainDn"
    $curNic=Get-NetAdapter -Name LAN
    $curCim=Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "InterfaceIndex=$($curNic.ifIndex)"
    if(!$curCim.DHCPEnabled){
        Set-NetIPInterface -InterfaceAlias LAN -AddressFamily IPv4 -Dhcp Enabled
        Set-DnsClientServerAddress -InterfaceAlias LAN -ResetServerAddresses
        Start-Sleep -Seconds 3
    }
    $curIps=@($curCim.IPAddress | Where-Object {$_ -like "$subnet.*"})
    if(!$curIps.Count){
        & ipconfig.exe /renew LAN | Out-Host
        if($LASTEXITCODE -ne 0){Start-Sleep -Seconds 3; & ipconfig.exe /renew LAN | Out-Host}
        if($LASTEXITCODE -ne 0){Write-Warning 'LAN DHCP renew returned non-zero; checking existing lease'}
    }
    $ldapOk=$false
    for($try=0;$try -lt 3 -and !$ldapOk;$try++){
        $tc=[Net.Sockets.TcpClient]::new()
        try{$ldapOk=$tc.ConnectAsync($dc,389).Wait(5000) -and $tc.Connected}catch{$ldapOk=$false}finally{$tc.Close()}
        if(!$ldapOk){Start-Sleep -Seconds 2}
    }
    if(!$ldapOk){throw 'Waiting for local domain controller and DHCP'}
    $computer=Get-CimInstance Win32_ComputerSystem
    if(!$computer.PartOfDomain){
        $secure=ConvertTo-SecureString $Config.password -AsPlainText -Force
        $cred=[pscredential]::new("$($Config.netbios)\Administrator",$secure)
        Add-Computer -DomainName $Config.domain -Credential $cred -OUPath $expectedOu -Force
        & (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Apply client domain membership'
        throw 'Domain join requires restart'
    }
    $tests.DomainJoin=$computer.Domain
    Add-ClientCheck 'ExpectedDomainAndHostname' ($computer.Domain -eq $Config.domain -and $computer.Name -eq $Config.name) "$($Config.name).$($Config.domain)" "$($computer.Name).$($computer.Domain)"
    if($computer.Domain -ne $Config.domain){throw 'Client belongs to a different domain'}
    # DirectoryServices is built into Windows; clients do not need the AD RSAT module.
    $directory=[DirectoryServices.DirectoryEntry]::new("LDAP://$($Config.domain)/$domainDn")
    $searcher=[DirectoryServices.DirectorySearcher]::new($directory)
    try{
        $searcher.ClientTimeout=[timespan]::FromSeconds(15);$searcher.ServerTimeLimit=[timespan]::FromSeconds(15)
        $searcher.Filter="(&(objectCategory=computer)(sAMAccountName=$($env:COMPUTERNAME)`$))"
        [void]$searcher.PropertiesToLoad.AddRange(@('distinguishedName','dNSHostName'))
        $entry=$searcher.FindOne()
        if(!$entry){throw 'The domain computer object could not be found'}
        $tests.ComputerDirectory=[ordered]@{DistinguishedName=[string]$entry.Properties['distinguishedname'][0];DnsHostName=[string]$entry.Properties['dnshostname'][0]}
        Add-ClientCheck 'ComputerOuAndDnsHostname' ($tests.ComputerDirectory.DistinguishedName -eq "CN=$($Config.name),$expectedOu" -and $tests.ComputerDirectory.DnsHostName -eq "$($Config.name).$($Config.domain)") "CN=$($Config.name),$expectedOu" $tests.ComputerDirectory
    }finally{$searcher.Dispose();$directory.Dispose()}
    & (Join-Path $Exchange 'scripts\InstallPrinterDriver.ps1') -Config $Config -Exchange $Exchange
    & gpupdate.exe /target:computer /force /wait:60 | Out-Host
    if($LASTEXITCODE -ne 0){throw 'Computer Group Policy update did not complete successfully'}
    & ipconfig.exe /all | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-ipconfig.txt")
    & nltest.exe "/dsgetdc:$($Config.domain)" | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-DC-discovery.txt")
    if($LASTEXITCODE -ne 0){throw 'Domain controller discovery failed'}
    & gpresult.exe /scope computer /h (Join-Path $Exchange "reports\$env:COMPUTERNAME-GPO.html") /f
    if($LASTEXITCODE -ne 0){throw 'Computer RSOP report could not be generated'}
    $adapter=Get-NetAdapter -Name LAN
    $network=@(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "InterfaceIndex=$($adapter.ifIndex)")
    if($network.Count -ne 1){throw 'LAN network configuration was not uniquely identified'}
    $network=$network[0]
    $ipv4=@($network.IPAddress | Where-Object {$_ -match '^\d+\.\d+\.\d+\.\d+$'})
    $tests.Lan=$network | Select-Object DHCPEnabled,DHCPServer,DHCPLeaseObtained,DHCPLeaseExpires,IPAddress,IPSubnet,DefaultIPGateway,DNSServerSearchOrder,DNSDomain
    $leaseAddressValid=$ipv4.Count -eq 1 -and $ipv4[0] -like "$subnet.*" -and [int]($ipv4[0] -split '\.')[-1] -ge 51 -and [int]($ipv4[0] -split '\.')[-1] -le 254
    Add-ClientCheck 'DhcpLease' ($network.DHCPEnabled -eq $true -and $network.DHCPServer -eq $dc -and $leaseAddressValid -and $network.DHCPLeaseExpires -and [datetime]$network.DHCPLeaseExpires -gt (Get-Date)) "DHCP from $dc; $subnet.51-254; unexpired lease" $tests.Lan
    Add-ClientCheck 'SubnetAndGateway' (($network.IPSubnet -contains '255.255.255.0') -and (@($network.DefaultIPGateway) -join ',') -eq "$subnet.1") "255.255.255.0; gateway $subnet.1" $tests.Lan
    Add-ClientCheck 'DhcpDnsOptions' ((@($network.DNSServerSearchOrder) -join ',') -eq ($dnsServers -join ',') -and $network.DNSDomain -eq $Config.domain) ([ordered]@{Servers=$dnsServers;Suffix=$Config.domain}) ([ordered]@{Servers=$network.DNSServerSearchOrder;Suffix=$network.DNSDomain})
    $intranet="intranet.$($Config.domain)"
    $tests.IntranetDns=@(Resolve-DnsName $intranet -Type A -DnsOnly -NoHostsFile -QuickTimeout | Where-Object IPAddress | Select-Object -ExpandProperty IPAddress -Unique)
    Add-ClientCheck 'IntranetDns' ($tests.IntranetDns.Count -eq 1 -and $tests.IntranetDns[0] -eq '10.120.10.20') '10.120.10.20' $tests.IntranetDns
    $response=Invoke-WebRequest "http://$intranet" -UseBasicParsing -TimeoutSec 20 -MaximumRedirection 0
    $tests.IntranetStatus=[int]$response.StatusCode
    $markers=@('KOD YAZILIM','T=120','IST-SRV01','10.120.10.20',$Config.domain)
    $missingMarkers=@($markers | Where-Object {$response.Content -notmatch [regex]::Escape($_)})
    $tests.IntranetContent=[ordered]@{RequiredMarkers=$markers;MissingMarkers=$missingMarkers;Length=$response.Content.Length}
    Add-ClientCheck 'IntranetPortalContent' ($tests.IntranetStatus -eq 200 -and !$missingMarkers.Count) $markers $tests.IntranetContent
    $tests.Sinkholes=@()
    foreach($zone in 'facebook.com','tiktok.com'){
        foreach($name in @($zone,"www.$zone","kod120-check.$zone")){
            $addresses=@(Resolve-DnsName $name -Type A -DnsOnly -NoHostsFile -QuickTimeout | Where-Object IPAddress | Select-Object -ExpandProperty IPAddress -Unique)
            $tests.Sinkholes+=@([pscustomobject]@{Name=$name;Addresses=$addresses})
            Add-ClientCheck "DnsSinkhole:$name" ($addresses.Count -eq 1 -and $addresses[0] -eq '127.0.0.1') '127.0.0.1' $addresses
        }
    }
    $tests.BlockedFacebook=@($tests.Sinkholes | Where-Object Name -eq 'facebook.com')[0].Addresses
    $tests.BlockedTikTok=@($tests.Sinkholes | Where-Object Name -eq 'tiktok.com')[0].Addresses
    $members=@(Get-LocalGroupMember -SID S-1-5-32-544)
    $expectedAdminName="$($Config.netbios)\GRP_Lokal_Adminler"
    $expectedAdminSid=([Security.Principal.NTAccount]::new($expectedAdminName)).Translate([Security.Principal.SecurityIdentifier]).Value
    $tests.LocalAdminGroup=@($members | Select-Object -ExpandProperty Name)
    $tests.LocalAdminMembership=@($members | Select-Object Name,@{n='SID';e={$_.SID.Value}},ObjectClass)
    # The intended GPP adds this domain group; it does not replace other members.
    $intendedMembers=@($members | Where-Object {$_.Name -eq $expectedAdminName -and $_.SID.Value -eq $expectedAdminSid -and $_.ObjectClass -eq 'Group'})
    Add-ClientCheck 'LocalAdministratorsPolicyMember' ($intendedMembers.Count -eq 1) ([ordered]@{Name=$expectedAdminName;SID=$expectedAdminSid;ObjectClass='Group'}) $tests.LocalAdminMembership
    $wu=Get-ItemProperty 'HKLM:\Software\Policies\Microsoft\Windows\WindowsUpdate'
    $au=Get-ItemProperty 'HKLM:\Software\Policies\Microsoft\Windows\WindowsUpdate\AU'
    $tests.Wsus=$wu.WUServer
    $tests.WsusPolicy=[ordered]@{WUServer=$wu.WUServer;WUStatusServer=$wu.WUStatusServer;TargetGroupEnabled=$wu.TargetGroupEnabled;TargetGroup=$wu.TargetGroup;UseWUServer=$au.UseWUServer;NoAutoUpdate=$au.NoAutoUpdate;AUOptions=$au.AUOptions;ScheduledInstallDay=$au.ScheduledInstallDay;ScheduledInstallTime=$au.ScheduledInstallTime}
    $expectedWsus=[ordered]@{WUServer='http://10.120.10.20:8530';WUStatusServer='http://10.120.10.20:8530';TargetGroupEnabled=1;TargetGroup='Production_Yazilim_Test';UseWUServer=1;NoAutoUpdate=0;AUOptions=4;ScheduledInstallDay=0;ScheduledInstallTime=3}
    foreach($key in $expectedWsus.Keys){Add-ClientCheck "Wsus:$key" ($null -ne $tests.WsusPolicy[$key] -and $tests.WsusPolicy[$key] -ceq $expectedWsus[$key]) $expectedWsus[$key] $tests.WsusPolicy[$key]}
    $failed=@($tests.Checks | Where-Object Passed -ne $true)
    if($failed.Count){throw ('Client readiness checks failed: '+($failed.Name -join ', '))}
    $tests.Passed=$true
}catch{$tests.Error=$_.Exception.Message;throw}finally{
    $tests.Finished=(Get-Date).ToString('o')
    $tests | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $Exchange "reports\$env:COMPUTERNAME-tests.json")
}
New-Item $readyPath -ItemType File -Force | Out-Null
Disable-ScheduledTask -TaskName Kod120-Lab-Configure -ErrorAction SilentlyContinue | Out-Null
