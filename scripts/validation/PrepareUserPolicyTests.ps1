$ErrorActionPreference='Stop'
if($env:COMPUTERNAME -notin @('IST-CL01','ANK-CL01')){throw 'User policy test preparation is limited to the two LAN clients'}
$cfg=Get-Content C:\KodLab\LabConfig.json -Raw | ConvertFrom-Json
$report='C:\KodLab\UserPolicyTest-preparation.json'
$r=[ordered]@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');Passed=$false;Phase='CheckingDomainMembership'}
try{
 $computer=Get-CimInstance Win32_ComputerSystem
 if(!$computer.PartOfDomain -or $computer.Domain -ne $cfg.domain -or $computer.Name -ne $cfg.name){throw 'The expected LAN client has not joined the expected domain'}
 $r.Phase='PreparingOutputFolder'
 $folder='C:\Users\Public\KodLabUserTests';New-Item -ItemType Directory -Path $folder -Force|Out-Null
 $acl=Get-Acl -LiteralPath $folder
 $sid=[Security.Principal.SecurityIdentifier]::new('S-1-5-11')
 $rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::Modify,([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
 $acl.SetAccessRule($rule);Set-Acl -LiteralPath $folder -AclObject $acl
 $r.Folder=$folder;$r.WritablePrincipal='S-1-5-11'
 $r.Phase='CheckingSignedLabPrinterDriver'
 if(!(Get-PrinterDriver -Name 'Generic / Text Only' -ErrorAction SilentlyContinue)){& '\\VBOXSVR\LabExchange\scripts\InstallPrinterDriver.ps1' -Config $cfg -Exchange '\\VBOXSVR\LabExchange'}
 $r.PrinterDriverInstalled=[bool](Get-PrinterDriver -Name 'Generic / Text Only' -ErrorAction SilentlyContinue)
 if(!$r.PrinterDriverInstalled){throw 'The lab printer driver is not installed'}
 $r.Phase='PreparedForActualDomainUserTests';$r.Passed=$true
}catch{$r.Phase='Error';$r.Error=$_.Exception.Message}
$r.Finished=(Get-Date).ToString('o');$r|ConvertTo-Json -Depth 5|Set-Content -LiteralPath $report
try{Copy-Item -LiteralPath $report -Destination ('\\VBOXSVR\LabExchange\reports\'+$env:COMPUTERNAME+'-user-policy-test-preparation.json') -Force -ErrorAction Stop}catch{}
if(!$r.Passed){throw 'User policy test preparation failed; see local report'}