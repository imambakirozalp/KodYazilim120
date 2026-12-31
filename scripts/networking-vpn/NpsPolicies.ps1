param($Config,$Exchange)
$ErrorActionPreference='Stop'
if((Test-Path 'C:\KodLab\NPS-policies-readback-v3.ok') -and (Test-Path (Join-Path $Exchange "reports\$env:COMPUTERNAME-NPS-validation.json"))){return}
$isIstanbul=$env:COMPUTERNAME -eq 'IST-RTR01'
$peer=if($isIstanbul){'ANK-RTR01'}else{'IST-RTR01'}
if(!(Get-LocalGroup Kod120_S2S_Peers -ErrorAction SilentlyContinue)){New-LocalGroup Kod120_S2S_Peers | Out-Null}
if(!(Get-LocalGroupMember Kod120_S2S_Peers | Where-Object {$_.Name -eq "$env:COMPUTERNAME\$peer"})){Add-LocalGroupMember Kod120_S2S_Peers -Member $peer}
function Add-LabNpsPolicy($name,$order,$sid,$filter){
    $marker=if($filter){"C:\KodLab\$name-filters-v2.ok"}else{"C:\KodLab\$name.ok"}
    if(Test-Path $marker){return}
    $arguments=@('nps','add','np',"name=$name",'state=enable',"processingorder=$order",'policysource=0','conditionid=0x1fb5',"conditiondata=$sid",'profileid=0x100f','profiledata=TRUE','profileid=0x1005','profiledata=TRUE','profileid=0x1009','profiledata=0x4','profileid=0x7','profiledata=0x1','profileid=0x6','profiledata=0x2')
    if($filter){
        # NPS requires its advanced-filter arguments rather than a raw profiledata blob.
        $arguments+=@('profileid=0x102f')
        foreach($direction in 'IPFILTER_IPV4INFILTER','IPFILTER_IPV4OUTFILTER'){
            foreach($server in '10.120.10.10','10.120.10.20','10.120.20.10'){
                $arguments+=@("advprofiletype=$direction","advprofiledata=DENY,$server,255.255.255.255,0,0,0")
            }
        }
        $existingPolicies=(& netsh.exe nps show np) -join "`n"
        if($LASTEXITCODE -ne 0){throw 'Existing NPS policies could not be listed'}
        if($existingPolicies -match ('(?m)^Name\s+=\s+'+[regex]::Escape($name)+'\s*$')){
            & netsh.exe nps delete np "name=$name" | Out-Null
            if($LASTEXITCODE -ne 0){throw "The previous lab policy could not be replaced: $name"}
        }
    }
    & netsh.exe @arguments
    if($LASTEXITCODE -ne 0){throw "NPS network policy could not be created: $name"}
    New-Item $marker -ItemType File -Force | Out-Null
}
Add-LabNpsPolicy Kod120-S2S 1 (Get-LocalGroup Kod120_S2S_Peers).SID.Value
# The legacy L2TP demand-dial provider uses EAP-MSCHAPv2 for peer credentials.
# Keep the remote employee policy restricted to its original MSCHAPv2 method.
if(!(Test-Path 'C:\KodLab\Kod120-S2S-auth-v3.ok')){
    & netsh.exe nps set np name=Kod120-S2S profileid=0x100f profiledata=TRUE profileid=0x1005 profiledata=TRUE profileid=0x1009 profiledata=0x4 profiledata=0x5 profileid=0x100a profiledata=1A000000000000000000000000000000 profileid=0x7 profiledata=0x1 profileid=0x6 profiledata=0x2
    if($LASTEXITCODE -ne 0){throw 'The lab peer policy could not enable EAP-MSCHAPv2'}
    New-Item 'C:\KodLab\Kod120-S2S-auth-v3.ok' -ItemType File -Force | Out-Null
}
if($isIstanbul){
    if(!(Get-CimInstance Win32_ComputerSystem).PartOfDomain){
        if(!(Test-Path (Join-Path $Exchange 'status\IST-DC01.ready'))){throw 'Waiting for domain before NPS developer policy'}
        $cred=[pscredential]::new("$($Config.netbios)\Administrator",(ConvertTo-SecureString $Config.password -AsPlainText -Force))
        Add-Computer -DomainName $Config.domain -Credential $cred -OUPath 'OU=Sunucular,DC=kodyazilim120,DC=local' -Force
        & (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Apply NPS server domain membership'
        throw 'NPS domain join requires restart'
    }
    if(!(Test-Path 'C:\KodLab\NPS-AD-registration.ok')){
        Set-Item WSMan:\localhost\Client\TrustedHosts -Value 10.120.10.10 -Force
        $cred=[pscredential]::new("$($Config.netbios)\Administrator",(ConvertTo-SecureString $Config.password -AsPlainText -Force))
        Invoke-Command -ComputerName 10.120.10.10 -Credential $cred -ScriptBlock {
            Import-Module ActiveDirectory
            $group=Get-ADGroup -Identity 'RAS and IAS Servers'
            if(!(Get-ADGroupMember $group | Where-Object SamAccountName -eq 'IST-RTR01$')){Add-ADGroupMember $group -Members 'IST-RTR01$'}
        }
        New-Item 'C:\KodLab\NPS-AD-registration.ok' -ItemType File -Force | Out-Null
        & (Join-Path $Exchange 'scripts\RequestLabRestart.ps1') -Exchange $Exchange -Reason 'Refresh the NPS server domain group token'
        throw 'NPS AD registration requires machine token refresh'
    }
    $group=[Security.Principal.NTAccount]::new("$($Config.netbios)\GRP_VPN_Gelistiriciler")
    $sid=$group.Translate([Security.Principal.SecurityIdentifier]).Value
    Add-LabNpsPolicy Kod120-VPN-Developers 2 $sid $true
}
$policyOutput=& netsh.exe nps show np
if($LASTEXITCODE -ne 0){throw 'NPS policy configuration could not be read back'}
$policyText=$policyOutput -join "`n"
$policyOutput | Out-File (Join-Path $Exchange "reports\$env:COMPUTERNAME-NPS-policies.txt")
$peerBlocks=@($policyText -split 'Network policy configuration:' | Where-Object {$_ -match '(?m)^Name\s+=\s+Kod120-S2S\s*$'})
$peerPolicyPassed=$peerBlocks.Count -eq 1
if($peerPolicyPassed){
    foreach($required in @('NP-Allow-Dial-in\s+0x100f\s+"TRUE"','Ignore-User-Dialin-Properties\s+0x1005\s+"TRUE"','NP-Authentication-Type\s+0x1009\s+"0x4"\s+"0x5"','NP-Allowed-EAP-Type\s+0x100a\s+"1A000000000000000000000000000000"','Framed-Protocol\s+0x7\s+"0x1"','Service-Type\s+0x6\s+"0x2"')){
        if($peerBlocks[0] -notmatch $required){$peerPolicyPassed=$false}
    }
}
if(!$peerPolicyPassed){throw 'Peer NPS policy read-back did not preserve all required permission and authentication attributes'}
$filtersPassed=$null
if($isIstanbul){
    $developerBlocks=@($policyText -split 'Network policy configuration:' | Where-Object {$_ -match '(?m)^Name\s+=\s+Kod120-VPN-Developers\s*$'})
    if($developerBlocks.Count -ne 1){throw 'Developer VPN policy could not be identified in native policy output'}
    $developerText=[string]$developerBlocks[0]
    $filtersPassed=$developerText.Contains('IPFILTER_IPV4INFILTER') -and $developerText.Contains('IPFILTER_IPV4OUTFILTER')
    foreach($server in '10.120.10.10','10.120.10.20','10.120.20.10'){
        if([regex]::Matches($developerText,[regex]::Escape($server)).Count -ne 2){$filtersPassed=$false}
    }
    if(!$filtersPassed){throw 'NPS developer policy does not contain all six required server address filters'}
}
@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');PolicyConfigurationReadBack=$true;PeerPolicyHasRequiredAttributes=$peerPolicyPassed;DeveloperServerFilters=$filtersPassed;ConnectionTestsCompleted=$false} | ConvertTo-Json | Set-Content (Join-Path $Exchange "reports\$env:COMPUTERNAME-NPS-validation.json")
New-Item 'C:\KodLab\NPS-policies-readback-v3.ok' -ItemType File -Force | Out-Null
