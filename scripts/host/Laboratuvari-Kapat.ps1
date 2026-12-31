$ErrorActionPreference='Stop'
$vbox=Join-Path $env:ProgramFiles 'Oracle\VirtualBox\VBoxManage.exe'
$config=Get-Content (Join-Path $PSScriptRoot 'lab-config.json') -Raw | ConvertFrom-Json
if(!('Kod120GuestAutomation' -as [type])){Add-Type -Path (Join-Path $PSScriptRoot 'Guest-Automation.cs')}
$names=@('VPN-CL01','ANK-CL01','IST-CL01','IST-SRV01','ANK-DC01','ANK-RTR01','IST-RTR01','IST-DC01')
function Get-LabState([string]$Name){
 $info=@(& $vbox showvminfo $Name --machinereadable 2>$null)
 if($LASTEXITCODE -ne 0){return 'unavailable'}
 $line=$info | Where-Object {$_ -match '^VMState="([^"]+)"$'} | Select-Object -First 1
 if($line -match '^VMState="([^"]+)"$'){return $matches[1]}
 return 'unavailable'
}
function Send-LabWindowsShutdown([string]$Name){
 $api=$null;$lock=$null;$guestSession=$null
 try{
  $api=New-Object -ComObject VirtualBox.VirtualBox;$lock=New-Object -ComObject VirtualBox.Session
  $api.FindMachine($Name).LockMachine($lock,1)
  if($Name -like '*-CL01'){$user='LabAdmin';$domain=[string]::Empty}
  elseif($Name -eq 'ANK-RTR01'){$user='Administrator';$domain=[string]::Empty}
  else{$user='Administrator';$domain=[string]$config.netbios}
  $guestSession=$lock.Console.Guest.CreateSession($user,[string]$config.password,$domain,'Kod120-Shutdown')
  if([int]$guestSession.WaitFor(1,60000) -ne 1){return $false}
  $exe='C:\Windows\System32\shutdown.exe'
  $proc=[Kod120GuestAutomation]::Start($guestSession,$exe,[string[]]@($exe,'/s','/f','/t','15','/d','p:4:1','/c','Kod120 laboratuvar kapanisi'))
  [void]$proc.WaitFor(1,30000);[void]$proc.WaitFor(2,30000)
  return ([int]$proc.Status -eq 500 -and [int]$proc.ExitCode -in @(0,1115))
 }catch{return $false}
 finally{
  if($guestSession){try{$guestSession.Close()}catch{}}
  if($lock){try{$lock.UnlockMachine()}catch{}}
 }
}
$requested=@();$errors=@()
foreach($name in $names){
 $state=Get-LabState $name
 if($state -eq 'paused'){
  & $vbox controlvm $name resume | Out-Null
  if($LASTEXITCODE -ne 0){$errors+=@($name);continue}
  $state='running'
 }
 if($state -eq 'running'){
  Write-Host "${name}: Windows kapanis istegi gonderiliyor."
  if(!(Send-LabWindowsShutdown $name)){
   & $vbox controlvm $name acpipowerbutton | Out-Null
   if($LASTEXITCODE -ne 0){$errors+=@($name);continue}
  }
  $requested+=@($name)
 }elseif($state -eq 'unavailable'){$errors+=@($name)}
}
$deadline=(Get-Date).AddMinutes(3)
$pending=@($requested)
do{
 $pending=@($pending | Where-Object {(Get-LabState $_) -notin @('poweroff','saved')})
 if($pending.Count -eq 0){break}
 Start-Sleep -Seconds 5
}while((Get-Date) -lt $deadline)
if($errors.Count){Write-Host ('Denetlenemeyen makineler: '+($errors -join ', ')) -ForegroundColor Yellow}
if($pending.Count){Write-Host ('Kapanisi suren makineler: '+($pending -join ', ')+'. Bilgisayari acik birakin.') -ForegroundColor Yellow;exit 2}
if($errors.Count){exit 1}
Write-Host 'Calisan laboratuvar makinelerinin Windows kapanisi tamamlandi. Kayitli makineler korunuyor.' -ForegroundColor Green