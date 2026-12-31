$ErrorActionPreference='Stop'
if($env:COMPUTERNAME -ne 'VPN-CL01'){throw 'VPN connection tests are restricted to the dedicated outside lab client'}
$exchange='\\VBOXSVR\LabExchange';$cfg=Get-Content C:\KodLab\LabConfig.json -Raw|ConvertFrom-Json
if([string]$cfg.password -match '[\s"]'){throw 'Unsupported lab credential format'}
$profileName='KodYazilim120'
$localReport='C:\KodLab\VPN-functional-tests.json'
$r=[ordered]@{VM=$env:COMPUTERNAME;RunId=[guid]::NewGuid().ToString();Started=(Get-Date).ToString('o');Phase='Preconditions';Passed=$false;ClientCasesPassed=$false;NpsEvidenceRequired=$true;Cases=@();CleanupErrors=@()}
function Save-Report{$r|ConvertTo-Json -Depth 9|Set-Content -LiteralPath $localReport;try{Copy-Item -LiteralPath $localReport -Destination (Join-Path $exchange 'reports\VPN-functional-tests.json') -Force -ErrorAction Stop}catch{}}
function Invoke-LabRas([string]$Sam,[switch]$Disconnect){
 $info=[Diagnostics.ProcessStartInfo]::new();$info.FileName='C:\Windows\System32\rasdial.exe'
 $phonebook='C:\ProgramData\Microsoft\Network\Connections\Pbk\rasphone.pbk'
 if($Disconnect){$info.Arguments='"'+$profileName+'" /DISCONNECT'}else{$info.Arguments='"'+$profileName+'" "'+$Sam+'" "'+[string]$cfg.password+'" /DOMAIN:KODYAZILIM120 /PHONEBOOK:"'+$phonebook+'"'}
 $info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 try{[void]$process.Start();$out=$process.StandardOutput.ReadToEndAsync();$err=$process.StandardError.ReadToEndAsync();$timeout=!$process.WaitForExit(90000);if($timeout){$process.Kill();[void]$process.WaitForExit(3000)}
 $output=if($out.Wait(2000)){$out.Result}else{'Output unavailable'};$errorText=if($err.Wait(2000)){$err.Result}else{'Error output unavailable'}
 @{Exit=if($timeout){124}else{$process.ExitCode};TimedOut=$timeout;Output=$output.Replace([string]$cfg.password,'[REDACTED]');Error=$errorText.Replace([string]$cfg.password,'[REDACTED]')}
 }finally{$process.Dispose()}
}
function Test-LabTcp([string]$Address,[int]$Port){
 $client=[Net.Sockets.TcpClient]::new();$connected=$false;$errorText=$null
 try{$task=$client.ConnectAsync($Address,$Port);$connected=$task.Wait(5000) -and $client.Connected}catch{$errorText=$_.Exception.GetBaseException().Message}finally{$client.Dispose()}
 @{Address=$Address;Port=$Port;Connected=$connected;Error=$errorText;Time=(Get-Date).ToString('o')}
}
$createdRoutes=@()
Save-Report
try{
 Import-Module VpnClient
 $profile=Get-VpnConnection -Name $profileName -AllUserConnection -ErrorAction Stop
 if($profile.ServerAddress -ne '192.168.1.120' -or [string]$profile.TunnelType -ne 'L2tp' -or !$profile.SplitTunneling -or @($profile.AuthenticationMethod|Where-Object {[string]$_ -eq 'MSChapv2'}).Count -ne 1){throw 'The expected outside L2TP/MSCHAPv2 split tunnel profile is missing'}
 $r.Profile=$profile|Select-Object Name,ServerAddress,TunnelType,AuthenticationMethod,EncryptionLevel,SplitTunneling
 $baseline=Get-Content (Join-Path $exchange 'reports\VPN-forbidden-target-baseline.json') -Raw|ConvertFrom-Json
 if(!$baseline.Passed -or @($baseline.Targets).Count -ne 2 -or [math]::Abs(((Get-Date)-[datetime]$baseline.Finished).TotalMinutes) -gt 30){throw 'A fresh successful unfiltered target baseline is required'}
 $r.UnfilteredBaseline=$baseline
 $users=Import-Csv (Join-Path $exchange 'kullanicilar.csv')
 foreach($department in @('Yazilim','Test','IK','Satis')){
  $user=@($users|Where-Object Departman -eq $department|Select-Object -First 1)
  if($user.Count -ne 1 -or $user[0].KullaniciAdi -notmatch '^[A-Za-z0-9._-]+$'){throw 'A unique prepared lab test user is required for each department'}
  $sam=[string]$user[0].KullaniciAdi;$allowed=$department -in @('Yazilim','Test')
  [void](Invoke-LabRas -Disconnect)
  $case=[ordered]@{Department=$department;UserName=('KODYAZILIM120\'+$sam);ExpectedAllowed=$allowed;Started=(Get-Date).ToString('o');AllowedServerProbes=@();ForbiddenProbes=@();CreatedRoutes=@();ClientChecksPassed=$false}
  try{
   $r.Phase='Connecting '+$department;Save-Report
   $case.Dial=Invoke-LabRas -Sam $sam
   $connection=Get-VpnConnection -Name $profileName -AllUserConnection
   $case.ConnectionStatus=[string]$connection.ConnectionStatus
   if($allowed){
    if($case.Dial.Exit -ne 0 -or $case.ConnectionStatus -ne 'Connected'){throw 'An allowed department could not establish the lab VPN'}
    $interfaces=@(Get-NetIPInterface -InterfaceAlias $profileName -AddressFamily IPv4 -ErrorAction Stop)
    if($interfaces.Count -ne 1){throw 'The active VPN IPv4 interface is not unique'}
    $index=$interfaces[0].InterfaceIndex
    $addresses=@(Get-NetIPAddress -InterfaceIndex $index -AddressFamily IPv4|Select-Object -ExpandProperty IPAddress)
    $case.VpnAddresses=$addresses;$case.ExpectedPoolUsed=@($addresses|Where-Object {$_ -match '^10\.120\.200\.(?:[1-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-4])$'}).Count -eq 1
    $case.ActiveServerRoutes=@(Get-NetRoute -InterfaceIndex $index -AddressFamily IPv4|Where-Object {$_.DestinationPrefix -in @('10.120.10.10/32','10.120.10.20/32','10.120.20.10/32')}|Select-Object DestinationPrefix,InterfaceIndex,RouteMetric,NextHop)
    foreach($target in @(@{Address='10.120.10.10';Port=389},@{Address='10.120.10.20';Port=80},@{Address='10.120.20.10';Port=389})){$case.AllowedServerProbes+=@(Test-LabTcp $target.Address $target.Port)}
    foreach($target in $baseline.Targets){
     $prefix=[string]$target.Address+'/32'
     if(Get-NetRoute -DestinationPrefix $prefix -PolicyStore ActiveStore -ErrorAction SilentlyContinue){throw 'A pre-existing forbidden destination host route prevents an isolated VPN route test'}
     $route=New-NetRoute -DestinationPrefix $prefix -InterfaceIndex $index -NextHop '0.0.0.0' -RouteMetric 1 -PolicyStore ActiveStore -ErrorAction Stop
     $createdRoutes+=@($route);$case.CreatedRoutes+=@($prefix)
     $selected=Find-NetRoute -RemoteIPAddress $target.Address -ErrorAction Stop|Where-Object {$_.PSObject.Properties.Name -contains 'DestinationPrefix'}|Select-Object -First 1
     if(!$selected -or $selected.InterfaceIndex -ne $index -or $selected.DestinationPrefix -ne $prefix){throw 'The denied-destination probe is not routed into the tested VPN'}
     $probe=Test-LabTcp $target.Address ([int]$target.Port);$probe.SelectedRouteInterfaceIndex=$selected.InterfaceIndex;$probe.SelectedPrefix=$selected.DestinationPrefix;$case.ForbiddenProbes+=@($probe)
    }
    $case.ClientChecksPassed=$case.ExpectedPoolUsed -and $case.ActiveServerRoutes.Count -eq 3 -and @($case.AllowedServerProbes|Where-Object {!$_.Connected}).Count -eq 0 -and $case.ForbiddenProbes.Count -eq 2 -and @($case.ForbiddenProbes|Where-Object {$_.Connected}).Count -eq 0
   }else{
    # Exit 691 alone does not prove the NPS authorization reason; join server events separately.
    $case.ClientChecksPassed=($case.Dial.Exit -in @(691,812)) -and $case.ConnectionStatus -ne 'Connected'
   }
  }catch{$case.Error=$_.Exception.Message.Replace([string]$cfg.password,'[REDACTED]')}
  finally{
   foreach($route in $createdRoutes){try{$route|Remove-NetRoute -Confirm:$false -ErrorAction Stop}catch{$r.CleanupErrors+=@('Could not remove a route created by this test')}}
   $createdRoutes=@();$case.Disconnect=Invoke-LabRas -Disconnect;Start-Sleep -Seconds 3;$case.Finished=(Get-Date).ToString('o');$r.Cases+=@($case);Save-Report
  }
 }
 $r.ClientCasesPassed=$r.Cases.Count -eq 4 -and @($r.Cases|Where-Object {!$_.ClientChecksPassed}).Count -eq 0 -and $r.CleanupErrors.Count -eq 0
 $r.Phase=if($r.ClientCasesPassed){'ClientCasesPassedAwaitingNpsEvidence'}else{'ClientCasesFailed'}
}catch{$r.Phase='Failed';$r.Error=$_.Exception.Message.Replace([string]$cfg.password,'[REDACTED]')}
finally{foreach($route in $createdRoutes){try{$route|Remove-NetRoute -Confirm:$false -ErrorAction Stop}catch{$r.CleanupErrors+=@('Could not remove a route created by this test')}};[void](Invoke-LabRas -Disconnect);$r.Finished=(Get-Date).ToString('o');Save-Report}