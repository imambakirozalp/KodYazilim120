param($Config,$Exchange)
$ErrorActionPreference='Stop'
$driver=Get-PrinterDriver -Name 'Generic / Text Only'
$source=Split-Path $driver.InfPath
$package=Split-Path $source -Leaf
$root='D:\Kod120-PrinterDriver'
New-Item $root -ItemType Directory -Force | Out-Null
if(!(Test-Path (Join-Path $root $package))){Copy-Item -LiteralPath $source -Destination $root -Recurse -Force}
@{Name=$driver.Name;Version=[string]$driver.DriverVersion;PackageDirectory=$package;InfFile=(Split-Path $driver.InfPath -Leaf)} | ConvertTo-Json | Set-Content "$root\manifest.json"
if(!(Get-SmbShare -Name 'PrinterDrivers$' -ErrorAction SilentlyContinue)){
    New-SmbShare -Name 'PrinterDrivers$' -Path $root -ReadAccess "$($Config.netbios)\Domain Computers" -FullAccess "$($Config.netbios)\Domain Admins" | Out-Null
}
