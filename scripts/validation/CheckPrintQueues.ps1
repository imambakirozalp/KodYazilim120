param($Config,$Exchange,[ValidateSet('All','IST')][string]$Site='All')
$ErrorActionPreference='Stop'
if($env:COMPUTERNAME -ne 'IST-SRV01'){throw 'Run the queue test on the lab print server'}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.ComponentModel;
using System.Text;
public static class Kod120PrintCheck {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct DocInfo { public string Name; public string OutputFile; public string DataType; }
    [DllImport("winspool.drv", EntryPoint="OpenPrinterW", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern bool OpenPrinter(string name, out IntPtr handle, IntPtr defaults);
    [DllImport("winspool.drv", EntryPoint="StartDocPrinterW", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern uint StartDocPrinter(IntPtr handle, uint level, ref DocInfo document);
    [DllImport("winspool.drv", SetLastError=true)] static extern bool WritePrinter(IntPtr handle, byte[] bytes, uint count, out uint written);
    [DllImport("winspool.drv", SetLastError=true)] static extern bool EndDocPrinter(IntPtr handle);
    [DllImport("winspool.drv", SetLastError=true)] static extern bool AbortPrinter(IntPtr handle);
    [DllImport("winspool.drv")] static extern bool ClosePrinter(IntPtr handle);
    public static uint Send(string queue, string text) {
        IntPtr handle;
        if (!OpenPrinter(queue, out handle, IntPtr.Zero)) throw new Win32Exception();
        bool active=false;
        try {
            var document=new DocInfo { Name="Kod120 functional printer test", DataType="RAW" };
            uint job=StartDocPrinter(handle,1,ref document);
            if (job==0) throw new Win32Exception();
            active=true;
            byte[] bytes=Encoding.ASCII.GetBytes(text+"\r\n\f");
            uint written;
            if (!WritePrinter(handle,bytes,(uint)bytes.Length,out written) || written!=bytes.Length) throw new Win32Exception();
            if (!EndDocPrinter(handle)) throw new Win32Exception();
            active=false;
            return job;
        } finally { if(active) AbortPrinter(handle); ClosePrinter(handle); }
    }
}
'@
$tag='Kod120-print-'+[guid]::NewGuid().ToString('N')
$rows=@()
$targets=@(@('IST-PRN01','10.120.10.41'),@('IST-PRN02','10.120.10.42'),@('ANK-PRN01','10.120.20.41'),@('ANK-PRN02','10.120.20.42'))
if($Site -eq 'IST'){$targets=@($targets | Where-Object {$_[0] -like 'IST-*'})}
foreach($entry in $targets){
    $printer=Get-Printer -Name $entry[0]
    $rows+=@{Queue=$entry[0];Address=$entry[1];JobId=[Kod120PrintCheck]::Send($printer.Name,"$tag $($entry[0])");Captured=$false}
}
$secure=ConvertTo-SecureString $Config.password -AsPlainText -Force
$credential=[pscredential]::new("$($Config.netbios)\Administrator",$secure)
$session=$null
if($Site -eq 'All'){$session=New-PSSession -ComputerName ANK-DC01 -Credential $credential}
try{
    $readCaptures={param($needle)
        Get-ChildItem C:\KodLab\PrintLab -Filter *.prn | Sort-Object LastWriteTime -Descending | Select-Object -First 40 | ForEach-Object {
            if(([IO.File]::ReadAllText($_.FullName)).Contains($needle)){[string]$_.Name}
        }
    }
    $until=(Get-Date).AddMinutes(3)
    do{
        $captures=@(& $readCaptures $tag)
        if($session){$captures+=@(Invoke-Command -Session $session -ScriptBlock $readCaptures -ArgumentList $tag)}
        foreach($row in $rows){$row.Captured=[bool]($captures | Where-Object {$_ -like "*-$($row.Address).prn"})}
        if(!@($rows | Where-Object {!$_.Captured}).Count){break}
        Start-Sleep -Seconds 5
    }while((Get-Date) -lt $until)
}finally{if($session){Remove-PSSession $session}}
$passed=!@($rows | Where-Object {!$_.Captured}).Count
$reportName=if($Site -eq 'All'){'Printer-functional-tests.json'}else{'Printer-functional-tests-IST.json'}
@{Time=(Get-Date).ToString('o');Scope=$Site;TestTag=$tag;Queues=$rows;Passed=$passed} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $Exchange "reports\$reportName")
if(!$passed){throw 'At least one real spooler job did not reach its lab printer endpoint'}
