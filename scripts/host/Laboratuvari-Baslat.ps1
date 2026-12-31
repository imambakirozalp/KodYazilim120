$ErrorActionPreference='Stop'
if(!(Test-Path (Join-Path $PSScriptRoot 'LAB-HAZIR.json'))){
    Write-Host 'Kurulum ve dogrulama henuz tamamlanmadi. Devam etmek icin LAB-KONTROL.cmd aracini kullanin.' -ForegroundColor Yellow
    exit 1
}
$vbox=Join-Path $env:ProgramFiles 'Oracle\VirtualBox\VBoxManage.exe'
$memory=@{'IST-DC01'=3072;'IST-SRV01'=4096;'IST-RTR01'=1536;'ANK-DC01'=2048;'ANK-RTR01'=1536;'IST-CL01'=2048;'ANK-CL01'=2048;'VPN-CL01'=2048}
$servers='IST-DC01','IST-RTR01','ANK-RTR01','ANK-DC01','IST-SRV01'
$clients='IST-CL01','ANK-CL01','VPN-CL01'
foreach($name in $servers+$clients){
    $info=& $vbox showvminfo $name --machinereadable 2>&1
    if($LASTEXITCODE -ne 0){throw "Makine bulunamadi: $name"}
    $state=($info | Select-String '^VMState="([^"]+)"$').Matches.Groups[1].Value
    if($state -eq 'paused'){
        & $vbox controlvm $name resume
    }elseif($state -notin @('running','starting')){
        if($state -eq 'poweroff'){
            & $vbox modifyvm $name --memory $memory[$name]
            if($LASTEXITCODE -ne 0){throw "Bellek ayarlanamadi: $name"}
        }
        $type=if($name -in $clients){'gui'}else{'headless'}
        & $vbox startvm $name --type $type
    }else{Write-Host "$name zaten calisiyor."}
    if($LASTEXITCODE -ne 0){throw "Baslatilamadi: $name"}
    Start-Sleep -Seconds 3
}
Write-Host 'Makineler baslatildi. Etki alani ve ag hizmetlerinin acilmasi birkac dakika surebilir.' -ForegroundColor Green
