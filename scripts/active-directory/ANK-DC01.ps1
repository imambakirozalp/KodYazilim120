param($Config,$Exchange)
$ErrorActionPreference='Stop'
$readyPath=Join-Path $Exchange 'status\ANK-DC01.ready'
if(Test-Path $readyPath){Remove-Item $readyPath -Force}
$healthPath=Join-Path $Exchange 'reports\AD-Ankara-health.json'
$health=[ordered]@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');Passed=$false}
$health | ConvertTo-Json | Set-Content $healthPath
& (Join-Path $Exchange 'scripts\ClockTune.ps1')
$secure=ConvertTo-SecureString $Config.password -AsPlainText -Force
$cred=[pscredential]::new("$($Config.netbios)\Administrator",$secure)
if(!(Test-Path 'C:\KodLab\ADC-roles-v1.ok')){
$missing=Get-WindowsFeature AD-Domain-Services,DNS,DHCP,GPMC | Where-Object {!$_.Installed}
if($missing){
    $installed=Install-WindowsFeature $missing.Name -IncludeManagementTools
    $installed | Out-Host
    if(!$installed.Success){throw 'Additional domain controller role installation failed'}
}
New-Item 'C:\KodLab\ADC-roles-v1.ok' -ItemType File -Force | Out-Null
if($installed -and $installed.RestartNeeded.ToString() -eq 'Yes'){& (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Apply additional domain controller roles'}
}
if(!(Test-NetConnection 10.120.10.10 -Port 389 -WarningAction SilentlyContinue).TcpTestSucceeded){throw 'Waiting for Istanbul AD connectivity over site-to-site VPN'}
if((Get-CimInstance Win32_ComputerSystem).DomainRole -lt 4){
    netsh.exe interface ipv4 set subinterface "LAN" mtu=1360 store=persistent | Out-Host
    Set-DnsClientServerAddress -InterfaceAlias LAN -ServerAddresses 10.120.10.10,10.120.20.10
    Install-ADDSDomainController -DomainName $Config.domain -Credential $cred -InstallDns -SiteName Ankara -SafeModeAdministratorPassword $secure -Force -NoRebootOnCompletion
    & (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Complete additional domain controller promotion'
    throw 'ADC promotion requires reboot'
}
Import-Module ActiveDirectory
Import-Module DhcpServer
Set-Service DHCPServer -StartupType Automatic
Start-Service DHCPServer
if(!(Get-DhcpServerInDC | Where-Object DnsName -eq "ANK-DC01.$($Config.domain)")){Add-DhcpServerInDC -DnsName "ANK-DC01.$($Config.domain)" -IPAddress 10.120.20.10}
if(!(Get-DhcpServerv4Scope -ScopeId 10.120.20.0 -ErrorAction SilentlyContinue)){
    Add-DhcpServerv4Scope -Name Ankara -StartRange 10.120.20.1 -EndRange 10.120.20.254 -SubnetMask 255.255.255.0 -State Active
}
# A prior attempt may have created the scope without finishing its exclusions.
function Test-AnkaraAddressExcluded($Ranges,[int]$LastOctet){
    $address=[version]"10.120.20.$LastOctet"
    return @($Ranges | Where-Object {$address -ge [version][string]$_.StartRange -and $address -le [version][string]$_.EndRange}).Count -gt 0
}
$exclusions=@(Get-DhcpServerv4ExclusionRange -ScopeId 10.120.20.0)
$rangeStart=$null
for($lastOctet=1;$lastOctet -le 51;$lastOctet++){
    if($lastOctet -le 50 -and !(Test-AnkaraAddressExcluded $exclusions $lastOctet)){
        if($null -eq $rangeStart){$rangeStart=$lastOctet}
    }elseif($null -ne $rangeStart){
        Add-DhcpServerv4ExclusionRange -ScopeId 10.120.20.0 -StartRange "10.120.20.$rangeStart" -EndRange "10.120.20.$($lastOctet-1)"
        $rangeStart=$null
    }
}
$exclusions=@(Get-DhcpServerv4ExclusionRange -ScopeId 10.120.20.0)
if(@(1..50 | Where-Object {!(Test-AnkaraAddressExcluded $exclusions $_)}).Count){throw 'Ankara DHCP exclusions did not cover all infrastructure addresses'}
Set-DhcpServerv4OptionValue -ScopeId 10.120.20.0 -Router 10.120.20.1 -DnsServer 10.120.20.10,10.120.10.10 -DnsDomain $Config.domain -Force
foreach($p in 1,2){
    $ip="10.120.20.$(40+$p)"
    if(!(Get-DhcpServerv4Reservation -IPAddress $ip -ErrorAction SilentlyContinue)){Add-DhcpServerv4Reservation -ScopeId 10.120.20.0 -IPAddress $ip -ClientId "02-12-00-20-00-0$p" -Name "ANK-PRN0$p" -Description 'Lab printer reservation; no physical printer supplied'}
}
Set-DnsClientServerAddress -InterfaceAlias LAN -ServerAddresses 127.0.0.1,10.120.10.10
# A new ADC can have a DC account before its GC, SYSVOL and replication are ready.
# Bound the whole check; the existing one-minute runner retries incomplete promotion.
$healthJob=Start-Job -ArgumentList $Config.domain,$env:COMPUTERNAME,$Exchange -ScriptBlock {
    param($Domain,$ComputerName,$Exchange)
    $ErrorActionPreference='Stop'
    Import-Module ActiveDirectory
    $localFqdn="$ComputerName.$Domain"
    $peerFqdn="IST-DC01.$Domain"
    $dc=Get-ADDomainController -Identity $ComputerName -Server $localFqdn
    if($dc.HostName -ne $localFqdn -or $dc.Domain -ne $Domain -or $dc.Site -ne 'Ankara' -or $dc.IsReadOnly -ne $false -or $dc.IsGlobalCatalog -ne $true){throw 'Ankara must be a writable global catalog in the expected domain and site'}
    $peerDc=Get-ADDomainController -Identity 'IST-DC01' -Server $localFqdn
    if($peerDc.HostName -ne $peerFqdn -or $peerDc.Domain -ne $Domain -or !$dc.NTDSSettingsObjectDN -or !$peerDc.NTDSSettingsObjectDN){throw 'The two expected lab replication partners could not be identified'}
    $services=@(Get-Service NTDS,DNS,Netlogon)
    if($services.Count -ne 3 -or @($services | Where-Object Status -ne Running).Count){throw 'Waiting for NTDS, DNS and Netlogon to run'}
    foreach($name in 'SYSVOL','NETLOGON'){
        $share=Get-SmbShare -Name $name
        if(!$share.Path -or !(Test-Path -LiteralPath $share.Path)){throw "Waiting for the $name share and its local path"}
    }
    $root=Get-ADRootDSE -Server $localFqdn
    if(@($root.isSynchronized) -notcontains 'TRUE' -or @($root.isGlobalCatalogReady) -notcontains 'TRUE'){throw 'Waiting for synchronized AD and an operational global catalog'}
    $domainDn=($Domain -split '\.' | ForEach-Object {"DC=$_"}) -join ','
    $partitions=@($domainDn,"CN=Configuration,$domainDn","CN=Schema,CN=Configuration,$domainDn","DC=DomainDnsZones,$domainDn","DC=ForestDnsZones,$domainDn")
    if($root.defaultNamingContext -ne $domainDn -or @($partitions | Where-Object {$_ -notin $root.namingContexts}).Count){throw 'Ankara does not yet host all expected AD and DNS naming contexts'}
    function Invoke-AnkaraRepadmin([string]$Arguments,[string]$ReportName){
        $si=[Diagnostics.ProcessStartInfo]::new()
        $si.FileName=Join-Path $env:windir 'System32\repadmin.exe'
        $si.Arguments=$Arguments;$si.UseShellExecute=$false;$si.CreateNoWindow=$true
        $si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
        $process=[Diagnostics.Process]::new();$process.StartInfo=$si
        try{
            [void]$process.Start()
            $stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
            if(!$process.WaitForExit(240000)){$process.Kill();[void]$process.WaitForExit(3000);throw "repadmin exceeded 240 seconds: $ReportName"}
            if(!$stdout.Wait(2000) -or !$stderr.Wait(2000)){throw "repadmin output did not close: $ReportName"}
            @($stdout.Result,$stderr.Result) | Set-Content (Join-Path $Exchange "reports\$ReportName")
            if($process.ExitCode -ne 0){throw "repadmin failed with exit $($process.ExitCode): $ReportName"}
        }finally{$process.Dispose()}
    }
    Invoke-AnkaraRepadmin "/syncall $localFqdn /AdeP" 'AD-replication-sync.txt'
    Invoke-AnkaraRepadmin '/replsummary' 'AD-replication-summary.txt'
    $metadata=@();$failures=@();$now=Get-Date
    foreach($target in @($localFqdn,$peerFqdn)){
        $expectedSource=if($target -eq $localFqdn){'IST-DC01'}else{'ANK-DC01'}
        $csvOut=& (Join-Path $env:windir 'System32\repadmin.exe') /showrepl $target /csv
        if($LASTEXITCODE -ne 0){throw "repadmin /showrepl failed on $target"}
        $rows=@($csvOut | ConvertFrom-Csv)
        $metadata+=@($rows | Select-Object @{n='Server';e={$target}},@{n='Partner';e={$_.'Source DSA'}},@{n='Partition';e={$_.'Naming Context'}},@{n='LastReplicationAttempt';e={$_.'Last Failure Time'}},@{n='LastReplicationSuccess';e={$_.'Last Success Time'}},@{n='LastReplicationResult';e={[int]$_.'Last Failure Status'}},@{n='ConsecutiveReplicationFailures';e={[int]$_.'Number of Failures'}})
        foreach($partition in $partitions){
            $partitionRows=@($rows | Where-Object {$_.'Naming Context' -eq $partition -and $_.'Source DSA' -eq $expectedSource})
            if(!$partitionRows.Count){throw "No inbound replication metadata from $expectedSource for $partition on $target"}
            foreach($row in $partitionRows){
                if([int]$row.'Number of Failures' -ne 0 -or !$row.'Last Success Time'){throw "Inbound replication is incomplete or failing for $partition on $target"}
                $lastSuccess=[datetime]$row.'Last Success Time'
                if($lastSuccess -lt $now.AddMinutes(-30) -or $lastSuccess -gt $now.AddMinutes(5)){throw "No recent successful inbound replication for $partition on $target"}
            }
        }
        $failures+=@($rows | Where-Object {[int]$_.'Number of Failures' -gt 0})
    }
    if($failures.Count){throw 'Current replication failures remain on one or both lab domain controllers'}
    [pscustomobject]@{Passed=$true;Checked=(Get-Date).ToString('o');Controller=$dc | Select-Object HostName,Domain,Site,IsReadOnly,IsGlobalCatalog;Services=$services | Select-Object Name,@{n='Status';e={$_.Status.ToString()}};Replication=$metadata;ReplicationFailureCount=$failures.Count}
}
try{
    if(!(Wait-Job -Job $healthJob -Timeout 480)){throw 'Ankara AD health verification exceeded eight minutes; retry required'}
    $result=@(Receive-Job -Job $healthJob -ErrorAction Stop)
    if($healthJob.State -ne 'Completed' -or $result.Count -ne 1 -or $result[0].Passed -ne $true){throw 'Ankara AD health verification did not return a complete successful result'}
    $health.Result=$result[0];$health.Passed=$true
}catch{$health.Error=$_.Exception.Message;throw}finally{
    if($healthJob.State -eq 'Running'){Stop-Job -Job $healthJob}
    Remove-Job -Job $healthJob -Force
    $health | ConvertTo-Json -Depth 7 | Set-Content $healthPath
}
Get-ADDomainController -Filter * -Server localhost | Select-Object Name,HostName,Site,IsGlobalCatalog,IsReadOnly,OperationMasterRoles | Export-Csv (Join-Path $Exchange 'reports\Domain-Controllers.csv') -NoTypeInformation
Get-DhcpServerv4Scope | Export-Csv (Join-Path $Exchange 'reports\DHCP-Ankara.csv') -NoTypeInformation
& (Join-Path $Exchange 'scripts\LabPrinters.ps1') -Config $Config -Exchange $Exchange
New-Item $readyPath -ItemType File -Force | Out-Null
Disable-ScheduledTask -TaskName Kod120-Lab-Configure -ErrorAction SilentlyContinue | Out-Null
