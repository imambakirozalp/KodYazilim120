$ErrorActionPreference='Stop'
if($env:COMPUTERNAME -ne 'IST-SRV01'){throw 'The unfiltered VPN target baseline must run on the lab member server'}
$r=[ordered]@{VM=$env:COMPUTERNAME;Time=(Get-Date).ToString('o');Passed=$false;Targets=@()}
foreach($address in @('10.120.10.1','10.120.20.1')){
 $client=[Net.Sockets.TcpClient]::new();$ok=$false
 try{$pending=$client.ConnectAsync($address,5985);$ok=$pending.Wait(5000) -and $client.Connected}catch{}finally{$client.Dispose()}
 $r.Targets+=@{Address=$address;Port=5985;Reachable=$ok;Checked=(Get-Date).ToString('o')}
}
$r.Passed=@($r.Targets|Where-Object {!$_.Reachable}).Count -eq 0
$r.Finished=(Get-Date).ToString('o')
$r|ConvertTo-Json -Depth 5|Set-Content '\\VBOXSVR\LabExchange\reports\VPN-forbidden-target-baseline.json'
if(!$r.Passed){throw 'Both forbidden destinations must be reachable from the unfiltered LAN before a VPN denial can be demonstrated'}