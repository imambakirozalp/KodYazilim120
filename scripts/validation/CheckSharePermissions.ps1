param($Config,$Exchange)
$ErrorActionPreference='Stop'
Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;
public sealed class Kod120ShareResult {
    public bool Written,Denied,ReadCommon;
    public int ErrorCode;
    public string Error;
}
public static class Kod120ShareCheck {
    [DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)]
    static extern bool LogonUser(string user,string domain,string password,int kind,int provider,out SafeAccessTokenHandle token);
    public static Kod120ShareResult Check(string domain,string user,string password,string share,string leaf,bool readCommon){
        SafeAccessTokenHandle token;
        if(!LogonUser(user,domain,password,9,3,out token))throw new Win32Exception(Marshal.GetLastWin32Error());
        var result=new Kod120ShareResult();
        using(token){WindowsIdentity.RunImpersonated(token,delegate{
            string path=Path.Combine(share,leaf);
            try{
                if(readCommon)result.ReadCommon=!String.IsNullOrWhiteSpace(File.ReadAllText(Path.Combine(share,"Bilgilendirme.txt")));
                File.WriteAllText(path,"Kod120 harmless permission verification");
                result.Written=File.Exists(path);
            }catch(Exception error){
                result.ErrorCode=Marshal.GetHRForException(error)&65535;
                result.Denied=result.ErrorCode==5;
                result.Error=error.Message;
            }finally{
                if(result.Written)File.Delete(path);
            }
        });}
        return result;
    }
}
"@
$users=Import-Csv (Join-Path $Exchange 'kullanicilar.csv')
$results=@()
$tag=[guid]::NewGuid().ToString('N')
foreach($test in @(@('Yazilim','Yazilim',$true),@('Yazilim','IK',$false),@('IK','IK',$true),@('IK','Yazilim',$false),@('Yazilim','Ortak',$false),@('Sistem','Ortak',$true))){
    $user=$users | Where-Object Departman -eq $test[0] | Select-Object -First 1
    $r=[Kod120ShareCheck]::Check([string]$Config.netbios,[string]$user.KullaniciAdi,[string]$Config.password,"\\IST-SRV01\$($test[1])","Kod120-permission-$tag.txt",($test[1] -eq 'Ortak'))
    $passed=if($test[2]){$r.Written}else{$r.Denied -and !$r.Written}
    if($test[1] -eq 'Ortak'){$passed=$passed -and $r.ReadCommon}
    $results+=@{User=$user.KullaniciAdi;Department=$test[0];Share=$test[1];ExpectedWrite=[bool]$test[2];ActualWrite=$r.Written;ReadCommonFile=$r.ReadCommon;AccessDenied=$r.Denied;Win32Error=$r.ErrorCode;Passed=[bool]$passed;Error=$r.Error}
    $results | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $Exchange "reports\$env:COMPUTERNAME-share-permissions.json")
}
if(@($results | Where-Object {!$_.Passed}).Count){throw 'Share permission validation failed; inspect the per-client permission report'}