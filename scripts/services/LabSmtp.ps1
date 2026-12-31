$ErrorActionPreference='Stop'
$folder='D:\SMTP-Lab';New-Item $folder -ItemType Directory -Force | Out-Null
$listener=[System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback,25)
$listener.Start()
while($true){
    $client=$listener.AcceptTcpClient()
    try{
        $stream=$client.GetStream();$reader=[IO.StreamReader]::new($stream);$writer=[IO.StreamWriter]::new($stream);$writer.NewLine="`r`n";$writer.AutoFlush=$true
        $writer.WriteLine('220 kodyazilim120.local laboratory SMTP sink')
        $data=$false;$lines=[System.Collections.Generic.List[string]]::new()
        while(($line=$reader.ReadLine()) -ne $null){
            if($data){
                if($line -eq '.'){$file=Join-Path $folder ((Get-Date -Format yyyyMMdd-HHmmss-ffff)+'.eml');$lines | Set-Content $file -Encoding UTF8;$writer.WriteLine('250 Stored locally; no external delivery');$data=$false;$lines.Clear()}else{$lines.Add($line)}
            }elseif($line -match '^(EHLO|HELO)'){$writer.WriteLine('250 localhost')}
            elseif($line -match '^DATA'){$writer.WriteLine('354 End with dot');$data=$true}
            elseif($line -match '^QUIT'){$writer.WriteLine('221 Bye');break}
            else{$writer.WriteLine('250 OK')}
        }
    }finally{$client.Close()}
}
