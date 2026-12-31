$ErrorActionPreference='Stop'
$requested='E:\Backups\SystemState'
$native='E:\WindowsImageBackup'
New-Item E:\Backups -ItemType Directory -Force | Out-Null
New-Item $native -ItemType Directory -Force | Out-Null
if(Test-Path $requested){
    $item=Get-Item -LiteralPath $requested -Force
    if($item.LinkType -eq 'Junction'){return}
    if(@(Get-ChildItem -LiteralPath $requested -Force).Count){throw 'The requested backup path contains files; it was preserved'}
    Remove-Item -LiteralPath $requested -Force
}
New-Item -ItemType Junction -Path $requested -Target $native | Out-Null
