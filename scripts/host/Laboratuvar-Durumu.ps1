$ErrorActionPreference='Continue'
$root=$PSScriptRoot
$vbox=Join-Path $env:ProgramFiles 'Oracle\VirtualBox\VBoxManage.exe'
$rows=foreach($name in 'IST-DC01','IST-SRV01','IST-RTR01','ANK-DC01','ANK-RTR01','IST-CL01','ANK-CL01','VPN-CL01'){
    $info=& $vbox showvminfo $name --machinereadable 2>$null
    $line=$info | Where-Object {$_ -match '^VMState='} | Select-Object -First 1
    $state=if($line){$line -replace '^VMState="|"$',''}else{'unavailable'}
    $path=Join-Path $root "exchange\status\$name.json"
    $status=if(Test-Path $path){Get-Content $path -Raw | ConvertFrom-Json}else{$null}
    [pscustomobject]@{Makine=$name;Durum=$state;Kurulum=$status.phase;SonKayit=$status.time}
}
$rows | Format-Table -AutoSize -Wrap
if(Test-Path (Join-Path $root 'LAB-HAZIR.json')){Write-Host 'Kurulum dogrulama kaydi mevcut.' -ForegroundColor Green}else{Write-Host 'Kurulum ve islev kontrolleri henuz tamamlanmadi.' -ForegroundColor Yellow}
Write-Host "Denetim gunlugu: $root\exchange\host-control\controller.log"
