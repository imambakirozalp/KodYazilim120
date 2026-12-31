param($Config,$Exchange)
$ErrorActionPreference='Stop'
$share='\\IST-SRV01\PrinterDrivers$'
if(!(Test-Path "$share\manifest.json")){throw 'Waiting for the print server driver package'}
$manifest=Get-Content "$share\manifest.json" -Raw | ConvertFrom-Json
$installed=Get-PrinterDriver -Name $manifest.Name -ErrorAction SilentlyContinue
if($installed){return}
& pnputil.exe /add-driver "$share\$($manifest.PackageDirectory)\$($manifest.InfFile)" /install | Out-Host
if($LASTEXITCODE -notin @(0,3010)){throw 'The signed print server driver could not be staged on the client'}
$inf=Join-Path "$env:windir\System32\DriverStore\FileRepository" "$($manifest.PackageDirectory)\$($manifest.InfFile)"
if(!(Test-Path $inf)){throw 'The staged printer INF was not found in the client driver store'}
try {
    Add-PrinterDriver -Name $manifest.Name -InfPath $inf -ErrorAction Stop | Out-Null
} catch {
    $added=$false
    foreach($alt in Get-ChildItem "$env:windir\System32\DriverStore\FileRepository" -Directory -Filter 'prnge001.inf_*' | Where-Object Name -ne $manifest.PackageDirectory){
        $altInf=Join-Path $alt.FullName $manifest.InfFile
        if(Test-Path $altInf){
            try{Add-PrinterDriver -Name $manifest.Name -InfPath $altInf -ErrorAction Stop | Out-Null;$added=$true;break}catch{}
        }
    }
    if(!$added){throw}
}
@{Name=$manifest.Name;Version=$manifest.Version;StagedBeforeUserLogon=$true} | ConvertTo-Json | Set-Content (Join-Path $Exchange "reports\$env:COMPUTERNAME-printer-driver.json")
