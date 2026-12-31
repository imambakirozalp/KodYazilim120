param($Config,$Exchange)
$ErrorActionPreference='Stop'
& (Join-Path $Exchange 'scripts\LabControlQueue.ps1') -Config $Config -Exchange $Exchange
Import-Module UpdateServices
$wsus=Get-WsusServer -Name localhost -PortNumber 8530
$wsus.PreferredCulture='en'
$settings=$wsus.GetConfiguration()
$settings.SyncFromMicrosoftUpdate=$true
$settings.AllUpdateLanguagesEnabled=$false
$settings.SetEnabledUpdateLanguages([string[]]@('en','tr'))
$settings.DownloadUpdateBinariesAsNeeded=$true
$settings.TargetingMode='Client'
$settings.Save()
$subscription=$wsus.GetSubscription()
function Get-LabWsusProgress {
    try{
        $progress=$subscription.GetSynchronizationProgress()
        $summary=@{}
        foreach($key in @('Phase','TotalItems','ProcessedItems')){
            if($progress.PSObject.Properties.Name -contains $key){$summary[$key]=[string]$progress.$key}
        }
        $summary
    }catch{@{Error=$_.Exception.Message}}
}
$expectedClassificationIds=@([guid]'E6CF1350-C01B-414D-A61F-263D14D133B4',[guid]'0FA1201D-4330-4FA8-8AE9-B877473B6441')
$classes=[Microsoft.UpdateServices.Administration.UpdateClassificationCollection]::new()
foreach($c in $wsus.GetUpdateClassifications()){
    if($c.Id -in $expectedClassificationIds){[void]$classes.Add($c)}
}
$expectedProducts=@('Windows 10','Windows 10, version 1903 and later','Microsoft Server operating system-21H2')
$expectedProductIds=@([guid]'a3c2375d-0c8a-42f9-bce0-28333e198407',[guid]'b3c75dc1-155f-4be4-b015-3f1a91758e52',[guid]'71718f13-7324-4b0f-8f9e-2ca9dc978e53')
$products=[Microsoft.UpdateServices.Administration.UpdateCategoryCollection]::new()
foreach($c in $wsus.GetUpdateCategories()){if($c.Id -in $expectedProductIds){[void]$products.Add($c)}}
$configuredMarker='C:\KodLab\WSUS-products-configured-v2.ok'
$categoryMarker='C:\KodLab\WSUS-category-only-v2.ok'
$syncMarker='C:\KodLab\WSUS-selected-products-sync-v2.json'
$report=Join-Path $Exchange 'reports\WSUS-policy.json'
if(!(Test-Path $configuredMarker)){
    foreach($existing in $wsus.GetInstallApprovalRules()){if($existing.Enabled){$existing.Enabled=$false;$existing.Save()}}
    $syncState=$subscription.GetSynchronizationStatus().ToString()
    $curProg=Get-LabWsusProgress
    if($syncState -ne 'NotProcessing' -and (Test-Path $categoryMarker) -and $curProg['Phase'] -eq 'NotProcessing' -and $curProg['TotalItems'] -eq '0' -and (Get-Item $categoryMarker).LastWriteTime -lt (Get-Date).AddMinutes(-90)){
        $subscription.StopSynchronization()
        for($w=0;$w -lt 25;$w++){Start-Sleep -Seconds 1;if($subscription.GetSynchronizationStatus().ToString() -eq 'NotProcessing'){break}}
        Remove-Item $categoryMarker -Force -ErrorAction SilentlyContinue
        $syncState=$subscription.GetSynchronizationStatus().ToString()
    }
    if($syncState -ne 'NotProcessing'){
        if(!(Test-Path $categoryMarker)){$subscription.StopSynchronization()}
        @{Time=(Get-Date).ToString('o');Configured=$false;Phase='WaitingForCatalog';AllCategoriesCount=@($wsus.GetUpdateCategories()).Count;Products=@($products | ForEach-Object Title);ExpectedProducts=$expectedProducts;SynchronizationStatus=$syncState;SynchronizationProgress=(Get-LabWsusProgress);SyncVerified=$false} | ConvertTo-Json -Depth 5 | Set-Content $report
        throw 'Waiting for WSUS catalog synchronization before applying product and approval filters'
    }
    if($products.Count -ne 3 -or $classes.Count -ne 2){
        $subscription.SynchronizeAutomatically=$false;$subscription.Save()
        $subscription.StartSynchronizationForCategoryOnly()
        New-Item $categoryMarker -ItemType File -Force | Out-Null
        @{Time=(Get-Date).ToString('o');Configured=$false;Phase='FetchingProductCatalog';Products=@($products | ForEach-Object Title);ExpectedProducts=$expectedProducts;SynchronizationStatus=$subscription.GetSynchronizationStatus().ToString();SynchronizationProgress=(Get-LabWsusProgress);SyncVerified=$false} | ConvertTo-Json -Depth 5 | Set-Content $report
        throw 'Waiting for all three WSUS product categories and both required classifications'
    }
    $subscription.SetUpdateCategories($products)
    $subscription.SetUpdateClassifications($classes)
    $subscription.SynchronizeAutomatically=$true
    $subscription.SynchronizeAutomaticallyTimeOfDay=[timespan]'01:00:00'
    $subscription.NumberOfSynchronizationsPerDay=1
    $subscription.Save()
    $pilot=$wsus.GetComputerTargetGroups() | Where-Object Name -eq Test_Ring
    if(!$pilot){throw 'The pilot WSUS group is missing'}
    $groups=[Microsoft.UpdateServices.Administration.ComputerTargetGroupCollection]::new();[void]$groups.Add($pilot)
    $rule=$wsus.GetInstallApprovalRules() | Where-Object Name -eq 'Kod120-Pilot-Critical-Security'
    if(!$rule){$rule=$wsus.CreateInstallApprovalRule('Kod120-Pilot-Critical-Security')}
    $rule.SetUpdateClassifications($classes);$rule.SetComputerTargetGroups($groups);$rule.Enabled=$true;$rule.Save()
    New-Item $configuredMarker -ItemType File -Force | Out-Null
}
$selectedProducts=@($subscription.GetUpdateCategories())
$selectedClasses=@($subscription.GetUpdateClassifications())
$selectedClassIds=@($selectedClasses | ForEach-Object {[guid]$_.Id})
if($selectedProducts.Count -ne 3 -or @($selectedProducts | Where-Object {$_.Title -notin $expectedProducts}).Count -gt 0 -or $selectedClassIds.Count -ne 2 -or @($expectedClassificationIds | Where-Object {$_ -notin $selectedClassIds}).Count -gt 0){throw 'WSUS selected products or classifications did not match the required filter'}
$enabledRules=@($wsus.GetInstallApprovalRules() | Where-Object Enabled)
if($enabledRules.Count -ne 1 -or $enabledRules[0].Name -ne 'Kod120-Pilot-Critical-Security'){throw 'Only the required pilot automatic approval rule may be enabled'}
$automaticGroups=@($enabledRules[0].GetComputerTargetGroups())
if($automaticGroups.Count -ne 1 -or $automaticGroups[0].Name -ne 'Test_Ring'){throw 'Automatic WSUS approvals must apply only to the test ring'}
$automaticClasses=@($enabledRules[0].GetUpdateClassifications())
$automaticClassIds=@($automaticClasses | ForEach-Object {[guid]$_.Id})
if($automaticClassIds.Count -ne 2 -or @($expectedClassificationIds | Where-Object {$_ -notin $automaticClassIds}).Count -gt 0){throw 'Automatic WSUS approvals must include only Critical Updates and Security Updates'}
$start=$null
if(Test-Path $syncMarker){$start=Get-Content $syncMarker -Raw | ConvertFrom-Json}
$last=$subscription.GetLastSynchronizationInfo()
$status=$subscription.GetSynchronizationStatus().ToString()
$retryCooldownMinutes=15
$retryNotBeforeUtc=$null
$startSync=$false
if($status -eq 'NotProcessing'){
    if(!$start){$startSync=$true}
    elseif($last.Result.ToString() -eq 'Failed' -and [string]$last.Id -ne [string]$start.PreviousSynchronizationId -and $last.Id -ne [guid]::Empty){
        $retryBaseUtc=[datetimeoffset]::Parse([string]$start.StartedUtc,[Globalization.CultureInfo]::InvariantCulture).UtcDateTime
        $lastEndedUtc=([datetime]$last.EndTime).ToUniversalTime()
        if($lastEndedUtc -gt $retryBaseUtc){$retryBaseUtc=$lastEndedUtc}
        $retryNotBeforeUtc=$retryBaseUtc.AddMinutes($retryCooldownMinutes)
        $startSync=[datetime]::UtcNow -ge $retryNotBeforeUtc
    }
}
if($startSync -and $subscription.GetSynchronizationStatus().ToString() -eq 'NotProcessing'){
    $previousId=[string]$subscription.GetLastSynchronizationInfo().Id
    $startedUtc=[datetime]::UtcNow.ToString('o')
    $subscription.StartSynchronization()
    $start=@{StartedUtc=$startedUtc;PreviousSynchronizationId=$previousId}
    $start | ConvertTo-Json | Set-Content $syncMarker
    $retryNotBeforeUtc=$null
}
$last=$subscription.GetLastSynchronizationInfo()
$status=$subscription.GetSynchronizationStatus().ToString()
$verified=$false
if($start){$verified=$status -eq 'NotProcessing' -and $last.Result.ToString() -eq 'Succeeded' -and [string]$last.Id -ne [string]$start.PreviousSynchronizationId -and $last.Id -ne [guid]::Empty}
@{
    Time=(Get-Date).ToString('o');Configured=$true;Phase=if($verified){'Verified'}elseif($retryNotBeforeUtc -and $status -eq 'NotProcessing'){'WaitingForFilteredSynchronizationRetry'}else{'WaitingForFilteredSynchronization'}
    Server='http://10.120.10.20:8530';PilotGroup='Test_Ring';Products=@($selectedProducts | ForEach-Object Title)
    SelectedClassificationIds=@($selectedClassIds | ForEach-Object ToString)
    AutomaticApprovalClassifications=@($automaticClasses | ForEach-Object Title);AutomaticApprovalClassificationIds=@($automaticClassIds | ForEach-Object ToString);AutomaticApprovalGroups=@($automaticGroups | ForEach-Object Name)
    DriversApprovedAutomatically=$false;ProductionApproval='Manual after at least 7 days of pilot observation'
    FilteredSynchronizationAttempt=$start;SynchronizationRetryCooldownMinutes=$retryCooldownMinutes;SynchronizationRetryNotBeforeUtc=if($retryNotBeforeUtc){$retryNotBeforeUtc.ToString('o')}else{$null}
    SynchronizationStatus=$status;SynchronizationProgress=(Get-LabWsusProgress);SyncVerified=[bool]$verified;LastSynchronization=@{Id=[string]$last.Id;Result=$last.Result.ToString();ErrorText=$last.ErrorText}
} | ConvertTo-Json -Depth 5 | Set-Content $report
