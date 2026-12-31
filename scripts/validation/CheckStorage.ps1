param($Config,$Exchange)
$ErrorActionPreference='Stop'
Import-Module FileServerResourceManager
$result=[ordered]@{Time=(Get-Date).ToString('o');Quotas=@();FileScreens=@()}
foreach($entry in @(@('Ortak',20GB,$false,85),@('IK',50GB,$true,90))){
    $q=Get-FsrmQuota -Path "D:\SirketPaylasim\$($entry[0])"
    $ok=$q.Size -eq $entry[1] -and [bool]$q.SoftLimit -eq $entry[2] -and $q.Threshold.Percentage -contains $entry[3]
    $result.Quotas+=@{Folder=$entry[0];SizeBytes=$q.Size;SoftLimit=$q.SoftLimit;Thresholds=@($q.Threshold.Percentage);Passed=$ok}
}
foreach($entry in @(@('Ortak','exe'),@('IK','iso'))){
    $folder="D:\SirketPaylasim\$($entry[0])"
    $allowed=Join-Path $folder 'Kod120-validation.txt'
    $blocked=Join-Path $folder "Kod120-validation.$($entry[1])"
    $writeAllowed=$false;$wasBlocked=$false
    try{'Kod120 functional check' | Set-Content $allowed;$writeAllowed=Test-Path $allowed}finally{Remove-Item $allowed -Force -ErrorAction SilentlyContinue}
    try{'This harmless text must be blocked by its file extension' | Set-Content $blocked -ErrorAction Stop}catch{$wasBlocked=$true}
    if(Test-Path $blocked){Remove-Item $blocked -Force}
    $result.FileScreens+=@{Folder=$entry[0];Extension=$entry[1];TextWriteAllowed=$writeAllowed;RestrictedWriteBlocked=$wasBlocked;Passed=($writeAllowed -and $wasBlocked)}
}
# Trigger both email thresholds and check for this run's actual captured messages.
$runTag=[guid]::NewGuid().ToString('N')
$testParent='D:\Kod120-QuotaValidation'
$testRoot=Join-Path $testParent $runTag
New-Item $testRoot -ItemType Directory -Force | Out-Null
$expectedSubjects=@()
try{
    foreach($percentage in 85,90){
        $path=Join-Path $testRoot ([string]$percentage);New-Item $path -ItemType Directory -Force | Out-Null
        $subject="Kod120 quota check $runTag $percentage"
        $expectedSubjects+=$subject
        $mail=New-FsrmAction -Type Email -MailTo '[Admin Email]' -Subject $subject -Body 'Laboratory threshold test; stored on the server only.'
        $threshold=New-FsrmQuotaThreshold -Percentage $percentage -Action $mail
        New-FsrmQuota -Path $path -Size 5MB -Threshold $threshold | Out-Null
        $stream=[IO.File]::Create((Join-Path $path 'threshold.bin'))
        try{$buffer=New-Object byte[] (4800KB);$stream.Write($buffer,0,$buffer.Length);$stream.Flush()}finally{$stream.Dispose()}
    }
    $captured=@()
    for($attempt=0;$attempt -lt 40;$attempt++){
        $captured=@(Get-ChildItem D:\SMTP-Lab -Filter *.eml -ErrorAction SilentlyContinue | Where-Object {
            $mailText=Get-Content $_.FullName -Raw
            $mailText.Contains($expectedSubjects[0]) -or $mailText.Contains($expectedSubjects[1])
        })
        $combined=($captured | ForEach-Object {Get-Content $_.FullName -Raw}) -join "`n"
        if($combined.Contains($expectedSubjects[0]) -and $combined.Contains($expectedSubjects[1])){break}
        Start-Sleep -Seconds 3
    }
    $result.QuotaEmail=@{RunTag=$runTag;CapturedFiles=@($captured.Name);Passed=($combined.Contains($expectedSubjects[0]) -and $combined.Contains($expectedSubjects[1]))}
}finally{
    foreach($percentage in 85,90){$path=Join-Path $testRoot ([string]$percentage);Remove-FsrmQuota -Path $path -Confirm:$false -ErrorAction SilentlyContinue}
    $resolvedTest=(Resolve-Path -LiteralPath $testRoot).Path
    if($resolvedTest -ne (Join-Path $testParent $runTag) -or $runTag -notmatch '^[a-f0-9]{32}$'){throw 'Temporary quota cleanup path validation failed'}
    Remove-Item -LiteralPath $resolvedTest -Recurse -Force
}
$result | ConvertTo-Json -Depth 7 | Set-Content (Join-Path $Exchange 'reports\Storage-functional-tests.json')
if(@($result.Quotas+$result.FileScreens | Where-Object {!$_.Passed}).Count -gt 0 -or !$result.QuotaEmail.Passed){throw 'Storage verification has a failed check; inspect Storage-functional-tests.json'}
