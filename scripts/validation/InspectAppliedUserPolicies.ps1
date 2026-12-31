param(
    [string]$OutputDirectory='C:\Users\Public\KodLabUserTests',
    [string]$ExpectedDomain='kodyazilim120.local',
    [string]$ExpectedNetbios='KODYAZILIM120',
    [switch]$RefreshPolicy
)
$ErrorActionPreference='Stop'
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
if($identity.IsSystem -or $identity.User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20')){throw 'Run this inspection in the actual domain user session; service accounts cannot supply user policy evidence'}
if($identity.Name -notlike "$ExpectedNetbios\*"){throw 'The current token is not a user from the expected lab domain'}
if(!(Test-Path -LiteralPath $OutputDirectory -PathType Container)){throw 'The host must prepare the writable user-test output folder first'}
$stem="$env:COMPUTERNAME-$($identity.User.Value)"
$reportPath=Join-Path $OutputDirectory "$stem-applied-user-policies.json"
$rsopPath=Join-Path $OutputDirectory "$stem-user-rsop.xml"
$r=[ordered]@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');TestKind='AppliedUserPolicyEvidence';Passed=$false;Identity=[ordered]@{Name=$identity.Name;SID=$identity.User.Value;AuthenticationType=$identity.AuthenticationType;IsAuthenticated=$identity.IsAuthenticated;SessionId=(Get-Process -Id $PID).SessionId};Checks=@();Errors=@();FunctionalTests=[ordered]@{UsbDeviceAccess='Not performed';BlockedApplicationExecution='Not performed';PhysicalPrinterOutput='Not performed'}}
function Add-UserPolicyCheck([string]$Name,[bool]$Applicable,$Expected,$Actual,$Passed){
    $r.Checks+=@([pscustomobject]@{Name=$Name;Applicable=$Applicable;Expected=$Expected;Actual=$Actual;Passed=if($Applicable){[bool]$Passed}else{$null}})
}
function Read-PolicyValues([string]$Path){
    $values=[ordered]@{}
    if(Test-Path -LiteralPath $Path){
        $item=Get-ItemProperty -LiteralPath $Path
        foreach($property in $item.PSObject.Properties | Where-Object Name -notmatch '^PS(Path|ParentPath|ChildName|Drive|Provider)$'){$values[$property.Name]=$property.Value}
    }
    return $values
}
function Get-GpoXmlValue($Node,[string]$Name){
    $child=$Node.SelectSingleNode("./*[local-name()='$Name']")
    if($child){return $child.InnerText}
    return $null
}
try{
    $r.Identity.ProfileHiveLoaded=Test-Path -LiteralPath "Registry::HKEY_USERS\$($identity.User.Value)"
    Add-UserPolicyCheck 'CurrentUserProfileHive' $true $identity.User.Value $r.Identity.ProfileHiveLoaded $r.Identity.ProfileHiveLoaded
    if(!$r.Identity.ProfileHiveLoaded){throw 'The actual user profile hive is not loaded; HKCU cannot establish current-user policy evidence'}
    $r.PolicyRefresh=[ordered]@{Requested=[bool]$RefreshPolicy;Exit=$null;Output=@()}
    if($RefreshPolicy){
        $refreshOutput=@(& gpupdate.exe /target:user /force /wait:120 2>&1)
        $refreshExit=$LASTEXITCODE
        $r.PolicyRefresh.Exit=$refreshExit;$r.PolicyRefresh.Output=@($refreshOutput | Select-Object -Last 20 | ForEach-Object {[string]$_})
        $r.PolicyRefresh.Finished=(Get-Date).ToString('o')
        if($refreshExit -ne 0){throw 'The actual domain user policy refresh did not complete successfully'}
    }
    $principal=[Security.Principal.WindowsPrincipal]::new($identity)
    $r.TokenGroups=@($identity.Groups | ForEach-Object {
        $groupSid=$_;$name=$null
        try{$name=$groupSid.Translate([Security.Principal.NTAccount]).Value}catch{}
        [pscustomobject]@{SID=$groupSid.Value;Name=$name;Enabled=$principal.IsInRole($groupSid)}
    })
    $r.TokenDetail=@(& whoami.exe /all /fo list 2>&1)
    if($LASTEXITCODE -ne 0){$r.Errors+=@('whoami could not record complete token details')}
    $r.Hkcu=[ordered]@{
        RemovableStorage=Read-PolicyValues 'HKCU:\Software\Policies\Microsoft\Windows\RemovableStorageDevices'
        Explorer=Read-PolicyValues 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer'
        DisallowRun=Read-PolicyValues 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\DisallowRun'
        Kod120=Read-PolicyValues 'HKCU:\Software\Kod120'
    }
    try{$r.Printers=@(Get-CimInstance Win32_Printer | Select-Object Name,Network,ServerName,ShareName,PortName,Default)}catch{$r.Printers=@();$r.Errors+=@('Printer enumeration failed: '+$_.Exception.Message)}
    $r.PrinterConnectionKeys=@(Get-ChildItem 'HKCU:\Printers\Connections' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty PSChildName)
    $domainDn=($ExpectedDomain -split '\.' | ForEach-Object {"DC=$_"}) -join ','
    try{
        $directory=[DirectoryServices.DirectoryEntry]::new("LDAP://$ExpectedDomain/$domainDn")
        $searcher=[DirectoryServices.DirectorySearcher]::new($directory)
        try{
            $searcher.ClientTimeout=[timespan]::FromSeconds(15);$searcher.ServerTimeLimit=[timespan]::FromSeconds(15)
            $sidBytes=New-Object byte[] $identity.User.BinaryLength
            $identity.User.GetBinaryForm($sidBytes,0)
            $sidFilter=($sidBytes | ForEach-Object {'\'+$_.ToString('X2')}) -join ''
            $searcher.Filter="(&(objectCategory=person)(objectClass=user)(objectSid=$sidFilter))"
            [void]$searcher.PropertiesToLoad.AddRange(@('distinguishedName','sAMAccountName','userPrincipalName','department'))
            $user=$searcher.FindOne()
            if(!$user){throw 'The current token SID did not identify a domain user object'}
            $r.DirectoryUser=[ordered]@{DistinguishedName=[string]$user.Properties['distinguishedname'][0];SamAccountName=[string]$user.Properties['samaccountname'][0];UserPrincipalName=[string]$user.Properties['userprincipalname'][0];Department=[string]$user.Properties['department'][0]}
        }finally{if($searcher){$searcher.Dispose()};if($directory){$directory.Dispose()}}
    }catch{$r.Errors+=@('Domain user discovery failed: '+$_.Exception.Message)}
    $department=$null
    foreach($candidate in 'Yazilim','Test','IK','Satis','Sistem','BilgiIslem'){
        if($r.DirectoryUser -and $r.DirectoryUser.DistinguishedName.EndsWith(",OU=$candidate,OU=Kullanicilar,$domainDn",[StringComparison]::OrdinalIgnoreCase)){$department=$candidate;break}
    }
    $r.InferredPolicyDepartment=$department
    Add-UserPolicyCheck 'RecognizedDomainUserOu' $true "A concrete department OU under OU=Kullanicilar,$domainDn" $r.DirectoryUser ([bool]$department)
    if($department){
        $expectedGroup="$ExpectedNetbios\GRP_$department"
        Add-UserPolicyCheck 'DepartmentTokenGroup' $true $expectedGroup $r.TokenGroups (@($r.TokenGroups | Where-Object {$_.Name -eq $expectedGroup -and $_.Enabled}).Count -eq 1)
        foreach($group in 'GRP_Lokal_Adminler','GRP_VPN_Gelistiriciler'){
            Add-UserPolicyCheck "NestedTokenGroup:$group" ($department -in @('Yazilim','Test')) "$ExpectedNetbios\$group" $r.TokenGroups (@($r.TokenGroups | Where-Object {$_.Name -eq "$ExpectedNetbios\$group" -and $_.Enabled}).Count -eq 1)
        }
    }
    Add-UserPolicyCheck 'UsbStorageDenyPolicy' ($department -eq 'IK') 1 $r.Hkcu.RemovableStorage['Deny_All'] ($r.Hkcu.RemovableStorage['Deny_All'] -eq 1)
    Add-UserPolicyCheck 'DisallowRunEnabledPolicy' ($department -eq 'Satis') 1 $r.Hkcu.Explorer['DisallowRun'] ($r.Hkcu.Explorer['DisallowRun'] -eq 1)
    foreach($application in @(@('1','utorrent.exe'),@('2','steam.exe'))){Add-UserPolicyCheck "DisallowRunPolicy:$($application[1])" ($department -eq 'Satis') $application[1] $r.Hkcu.DisallowRun[$application[0]] ($r.Hkcu.DisallowRun[$application[0]] -eq $application[1])}
    # Printer GPP item targeting uses current token groups, rather than client location.
    $expectedPrinters=@()
    if(@($r.TokenGroups | Where-Object {$_.Enabled -and $_.Name -in @("$ExpectedNetbios\GRP_Yazilim","$ExpectedNetbios\GRP_IK")}).Count){$expectedPrinters+='IST-PRN01'}
    if(@($r.TokenGroups | Where-Object {$_.Enabled -and $_.Name -in @("$ExpectedNetbios\GRP_Test","$ExpectedNetbios\GRP_Satis")}).Count){$expectedPrinters+='ANK-PRN01'}
    $r.ExpectedPrinters=$expectedPrinters
    foreach($printer in $expectedPrinters){
        $connection="\\IST-SRV01\$printer"
        $mapped=@($r.Printers | Where-Object {$_.Network -eq $true -and ($_.Name -eq $connection -or ($_.ShareName -eq $printer -and $_.ServerName -in @('IST-SRV01','\\IST-SRV01',"IST-SRV01.$ExpectedDomain","\\IST-SRV01.$ExpectedDomain")))})
        Add-UserPolicyCheck "MappedPrinter:$printer" $true $connection $r.Printers ($mapped.Count -ge 1)
    }
    # Read existing current-user RSoP. Do not refresh policies or simulate applications.
    try{
        if(Test-Path -LiteralPath $rsopPath){Remove-Item -LiteralPath $rsopPath -Force}
        $r.RsopCommandOutput=@(& gpresult.exe /scope user /x $rsopPath /f 2>&1)
        $r.RsopExitCode=$LASTEXITCODE
        if($r.RsopExitCode -ne 0 -or !(Test-Path -LiteralPath $rsopPath)){throw 'Current-user RSOP XML was not produced successfully'}
        [xml]$xml=Get-Content -LiteralPath $rsopPath -Raw
        $userResults=$xml.SelectSingleNode("/*[local-name()='Rsop']/*[local-name()='UserResults']")
        if(!$userResults){throw 'The RSOP document has no user results'}
        $r.RsopUser=Get-GpoXmlValue $userResults 'Name'
        $r.UserRsop=@($userResults.SelectNodes("./*[local-name()='GPO']") | ForEach-Object {
            $enabled=Get-GpoXmlValue $_ 'Enabled';$valid=Get-GpoXmlValue $_ 'IsValid';$filter=Get-GpoXmlValue $_ 'FilterAllowed';$denied=Get-GpoXmlValue $_ 'AccessDenied'
            [pscustomobject]@{Name=Get-GpoXmlValue $_ 'Name';Enabled=$enabled;IsValid=$valid;FilterAllowed=$filter;AccessDenied=$denied;Applied=($enabled -eq 'true' -and $valid -eq 'true' -and $filter -eq 'true' -and $denied -eq 'false')}
        })
        $r.RsopPath=$rsopPath
    }catch{$r.UserRsop=@();$r.Errors+=@('User RSOP collection failed: '+$_.Exception.Message)}
    Add-UserPolicyCheck 'CurrentUserRsopIdentity' $true $identity.Name $r.RsopUser ($r.RsopUser -eq $identity.Name)
    $expectedGpos=@('GPO_Deploy_Printers')
    if($department -eq 'IK'){$expectedGpos+='GPO_Disable_USB_Storage'}
    if($department -eq 'Satis'){$expectedGpos+='GPO_Software_Restriction'}
    foreach($gpo in $expectedGpos){Add-UserPolicyCheck "AppliedUserGpo:$gpo" ([bool]$department) $gpo $r.UserRsop (@($r.UserRsop | Where-Object {$_.Name -eq $gpo -and $_.Applied}).Count -eq 1)}
    $r.Passed=($r.Errors.Count -eq 0 -and @($r.Checks | Where-Object {$_.Applicable -and $_.Passed -ne $true}).Count -eq 0)
}catch{$r.Errors+=@($_.Exception.Message)}finally{
    $r.Finished=(Get-Date).ToString('o')
    $r | ConvertTo-Json -Depth 9 | Set-Content -LiteralPath $reportPath -Encoding UTF8
    # Export both successful and failed evidence; local files remain authoritative.
    try{Copy-Item -LiteralPath $reportPath -Destination ('\\VBOXSVR\LabExchange\reports\'+[IO.Path]::GetFileName($reportPath)) -Force -ErrorAction Stop;if(Test-Path -LiteralPath $rsopPath){Copy-Item -LiteralPath $rsopPath -Destination ('\\VBOXSVR\LabExchange\reports\'+[IO.Path]::GetFileName($rsopPath)) -Force -ErrorAction Stop}}catch{}
}
if(!$r.Passed){throw "Applied user policy evidence is incomplete or failed; see $reportPath"}
"Applied user policy evidence passed: $reportPath"
