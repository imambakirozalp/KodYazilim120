$ErrorActionPreference='Stop'
$folder='C:\KodLab\PrintLab';New-Item $folder -ItemType Directory -Force | Out-Null
$listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Any,9100)
$listener.Start()
while($true){
    $client=$listener.AcceptTcpClient()
    try{
        $address=$client.Client.LocalEndPoint.Address.ToString()
        $stream=$client.GetStream();$stream.ReadTimeout=30000
        $path=Join-Path $folder ((Get-Date -Format yyyyMMdd-HHmmss-ffff)+'-'+$address+'.prn')
        $file=[IO.File]::Create($path)
        try{
            $buffer=New-Object byte[] 8192
            while(($count=$stream.Read($buffer,0,$buffer.Length)) -gt 0){$file.Write($buffer,0,$count)}
        }catch [IO.IOException]{}finally{$file.Dispose()}
    }finally{$client.Close()}
}
