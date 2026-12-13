# This is the small trusted coordinator. The interface and processing scripts
# execute in a zero-capability AppContainer using disposable SRC/DST snapshots.
. (Join-Path $PSScriptRoot 'application_entry.ps1')
. (Join-Path $PSScriptRoot 'application_session.ps1')
. (Join-Path $PSScriptRoot 'application_staging.ps1')
. (Join-Path $PSScriptRoot 'application_broker.ps1')
. (Join-Path $PSScriptRoot 'application_jobs.ps1')
. (Join-Path $PSScriptRoot 'application_archive.ps1')
. (Join-Path $PSScriptRoot 'application_prompts.ps1')
. (Join-Path $PSScriptRoot 'application_sd.ps1')

function ConvertFrom-ApplicationPayload([string]$Json) {
    # Bound parser nesting before ConvertFrom-Json sees a hostile frame.
    $depth=0;$quoted=$false;$escaped=$false
    foreach ($character in $Json.ToCharArray()) {
        if ($quoted) {
            if ($escaped) {$escaped=$false}
            elseif ($character -eq '\') {$escaped=$true}
            elseif ($character -eq '"') {$quoted=$false}
        } elseif ($character -eq '"') {$quoted=$true}
        elseif ($character -eq '{' -or $character -eq '[') {$depth++;if ($depth -gt 16) {throw 'Application request nesting limit exceeded.'}}
        elseif ($character -eq '}' -or $character -eq ']') {$depth--;if ($depth -lt 0) {throw 'Malformed application request.'}}
    }
    if ($quoted -or $depth -ne 0) {throw 'Malformed application request.'}
    return (ConvertFrom-Json -InputObject $Json)
}

function Get-ApplicationSelection {
    param($Payload)
    $operation=[string]$Payload.Operation;$system=[string]$Payload.System
    $storage=[string]$Payload.Storage
    if ($operation -notin 'Playlist','C64','ZX' -or $storage -notin 'Auto','Zip','Loose','Folders') {throw 'Unknown application selection.'}
    if ($operation -eq 'Playlist' -and $system -notin 'AMIGA','COMMODORE','PS','SEGACD','CPC','MSX','VIC20','DOS','ZXS') {throw 'Unknown playlist system.'}
    if ($operation -eq 'C64') {$system='COMMODORE'}
    if ($operation -eq 'ZX') {$system='ZXS'}
    $output=Resolve-ApplicationOutputSelection -Operation $operation -Storage $storage -SingleStorage ([string]$Payload.SingleStorage)
    $selection=@{Operation=$operation;System=$system;Storage=$output.Storage}
    if ($operation -eq 'Playlist') {$selection.SingleStorage=$output.SingleStorage}
    return $selection
}

function Invoke-ApplicationHostRequest {
    param($State,$Request)
    $payload=ConvertFrom-ApplicationPayload $Request.Payload
    if ($State.StopRequested) {throw 'The application session has completed.'}
    switch -Exact ($Request.Operation) {
        'Policy.Source' {
            if (($State.Broker -and $State.Broker.ActiveBatch) -or $State.Completed) {throw 'A batch is already active.'}
            $selection=Get-ApplicationSelection $payload
            $choice=Invoke-ApplicationPolicyPrompt -Session $State.Session -Kind SourcePolicy @selection -DisplayEffect $State.DisplayEffect -NoAnimation:([bool]$State.NoAnimation) -NoColor:([bool]$State.NoColor)
            $State.Grant=$null
            if ($choice.SourcePolicy) {$selection.SourcePolicy=$choice.SourcePolicy;$State.Grant=$selection}
            return @{Choice=$choice.Choice}
        }
        'Batch.Begin' {
            if (-not $State.Grant -or $State.Completed) {throw 'Select the batch policy in the trusted prompt first.'}
            $selection=Get-ApplicationSelection $payload
            foreach ($key in 'Operation','System','Storage','SingleStorage') {if ($selection[$key] -cne $State.Grant[$key]) {throw 'Batch does not match the approved selection.'}}
            $selection.SourcePolicy=$State.Grant.SourcePolicy;$State.Grant=$null
            $State.ResumeSelection=$selection.Clone()
            if($State.PSObject.Properties['MenuOnly'] -and $State.MenuOnly){
                # The menu owns no collection snapshot. Stop its worker before
                # creating a fresh processing session from this exact grant.
                $State.NextBatchSelection=$selection.Clone();$State.StopRequested=$true
                return @{Accepted=$true;Handoff=$true}
            }
            $State.Session.NavigationEnabled=$true
            $nativeSession=$State.Session
            $cancellationCheck={
                if($nativeSession.Failure){throw $nativeSession.Failure}
                if($nativeSession.CancellationRequested){throw [OperationCanceledException]::new('Application cancelled.')}
            }.GetNewClosure()
            try {$State.BatchView=Start-ApplicationBrokerBatch -Session $State.Broker @selection -Existing $State.Existing -CancellationCheck $cancellationCheck}
            catch {
                if($nativeSession.Failure){throw $nativeSession.Failure}
                # Native hash callbacks can wrap the cancellation exception.
                # A concurrent Stop must not disguise a genuine planning error.
                $cause=$_.Exception
                while($cause){
                    if($nativeSession.CancellationRequested -and $cause -is [OperationCanceledException]){throw [OperationCanceledException]::new('Application cancelled.')}
                    $cause=$cause.InnerException
                }
                throw
            }
            return @{BatchId=$State.BatchView.BatchId;WorkRoot=$State.BatchView.WorkRoot;Operation=$State.BatchView.Operation;JobCount=$State.BatchView.Jobs.Count}
        }
        'Batch.Jobs' {
            if (-not $State.BatchView -or [string]$payload.BatchId -cne $State.BatchView.BatchId -or ($payload.Offset -isnot [int] -and $payload.Offset -isnot [long])) {throw 'Invalid batch page.'}
            $offset=[long]$payload.Offset;$total=$State.BatchView.Jobs.Count
            if ($offset -lt 0 -or $offset -gt $total) {throw 'Invalid batch page offset.'}
            $rows=New-Object 'System.Collections.Generic.List[object]';$next=$offset;$bytes=2
            while ($next -lt $total -and $rows.Count -lt 200) {
                $row=$State.BatchView.Jobs[$next]
                $length=[Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $row -Depth 6 -Compress))
                if ($rows.Count) {$length++}
                if ($bytes+$length -gt 524288) {break}
                $rows.Add($row);$bytes+=$length;$next++
            }
            if ($next -eq $offset -and $next -lt $total) {throw 'Batch row exceeds its response limit.'}
            return @{Jobs=$rows.ToArray();NextOffset=$next;More=($next -lt $total)}
        }
        'Policy.Overwrite' {
            $batch=$State.Broker.ActiveBatch
            if (-not $batch -or [string]$payload.BatchId -cne $batch.BatchId) {throw 'Unknown overwrite batch.'}
            $conflict=Get-ApplicationBrokerConflict $State.Broker $batch.BatchId ([string]$payload.ConflictId)
            $choice=$conflict.Decision
            if ($choice -eq 'Pending') {
                $prompt=Invoke-ApplicationPolicyPrompt -Session $State.Session -Kind Overwrite -Operation $batch.Operation -System $batch.System -Storage $batch.Storage -SingleStorage $batch.SingleStorage -ConflictPaths $conflict.Paths -Folder:$conflict.Folder -DisplayEffect $State.DisplayEffect -NoAnimation:([bool]$State.NoAnimation) -NoColor:([bool]$State.NoColor)
                $choice=$prompt.Choice
                if($prompt.Navigation -in 'Back','Exit') {
                    $State.Session.RequestNavigation($prompt.Navigation)
                    throw [OperationCanceledException]::new('Application navigation requested.')
                }
                Set-ApplicationBrokerOverwrite $State.Broker $batch.BatchId $conflict.ConflictId $choice
            }
            if ($choice -notin 'Overwrite','Skip','OverwriteAll','SkipAll') {throw 'Invalid overwrite decision.'}
            return @{Choice=$choice}
        }
        'Batch.Complete' {
            if ($State.Completed) {throw 'Application batch was already completed.'}
            $ids=@($payload.CompletedJobIds)
            if ($ids.Count -gt 20000) {throw 'Too many completed jobs.'}
            foreach ($id in $ids) {if ($id -isnot [string] -or $id -cnotmatch '^[0-9a-f]{32}$') {throw 'Invalid completed job capability.'}}
            if (-not $State.Broker.ActiveBatch -or [string]$payload.BatchId -cne $State.Broker.ActiveBatch.BatchId) {throw 'Unknown completion batch.'}
            $State.Pending=@{BatchId=[string]$payload.BatchId;CompletedJobIds=[string[]]$ids}
            $State.StopRequested=$true
            return @{Accepted=$true}
        }
        'SD.Select' {
            if ($State.Broker -and $State.Broker.ActiveBatch) {throw 'Finish the active batch first.'}
            $root=Invoke-ApplicationSdFolderPrompt -Session $State.Session -DisplayEffect $State.DisplayEffect -NoAnimation:([bool]$State.NoAnimation) -NoColor:([bool]$State.NoColor)
            if($root -and $root -isnot [string] -and $root.Choice -eq 'Exit'){return @{Choice='Exit'}}
            if (-not $root) {return @{Cancelled=$true}}
            $State.NextOnionRoot=$root;$State.StopRequested=$true
            return @{Accepted=$true}
        }
        'Display.Preference' {
            $preference=[string]$payload.Preference
            if ($preference -notin 'CRT','Smooth') {throw 'Unknown display preference.'}
            $State.DisplayEffect=$preference
            return @{Accepted=$true}
        }
        {$_ -in 'Native.Start','Native.Read','Native.Stop'} {
            $nativeSession=$State.Session
            $cancellationCheck={
                if($nativeSession.Failure){throw $nativeSession.Failure}
                if($nativeSession.CancellationRequested){throw [OperationCanceledException]::new('Application cancelled.')}
            }.GetNewClosure()
            try {return (Invoke-ApplicationNativeRequest -State $State.Native -BrokerSession $State.Broker -Operation $Request.Operation -Payload $payload -CancellationCheck $cancellationCheck)}
            catch {
                if($nativeSession.Failure){throw $nativeSession.Failure}
                $cause=$_.Exception
                while($cause){
                    if($nativeSession.CancellationRequested -and $cause -is [OperationCanceledException]){throw [OperationCanceledException]::new('Application cancelled.')}
                    $cause=$cause.InnerException
                }
                throw
            }
        }
        {$_ -in 'Archive.Start','Archive.Read','Archive.Stop'} {
            return (Invoke-ApplicationArchiveRequest -BrokerSession $State.Broker -Operation $Request.Operation -Payload $payload -ReceiptStore $State.Receipts -WarningSink $State.ArchiveWarningSink)
        }
        default {throw 'The application requested an unsupported broker operation.'}
    }
}

function Invoke-ApplicationHostLoop($State) {
    $session=$State.Session
    while (-not $session.HasExited) {
        if ($session.Failure) {throw $session.Failure}
        $request=$session.ReadRequest(100)
        if (-not $request) {continue}
        $success=$true;$result=$null
        try {$result=Invoke-ApplicationHostRequest $State $request}
        catch {
            if ($session.Failure) {throw $session.Failure}
            # There is no live requester after Stop. Preserve the original
            # cancellation or unexpected request error instead of a pipe error.
            if ($session.CancellationRequested) {throw}
            $success=$false;$result=@{error=$_.Exception.Message}
        }
        if ($session.Failure) {throw $session.Failure}
        if ($session.CancellationRequested) {throw [OperationCanceledException]::new('Application cancelled.')}
        $json=ConvertTo-Json -InputObject $result -Depth 24 -Compress
        try {$session.Respond($request.Id,$success,$json)}
        catch {
            if ($session.Failure) {throw $session.Failure}
            if ($session.CancellationRequested) {throw [OperationCanceledException]::new('Application cancelled.')}
            throw
        }
        if ($session.Failure) {throw $session.Failure}
        if ($session.CancellationRequested) {throw [OperationCanceledException]::new('Application cancelled.')}
        if ($State.StopRequested) {
            # No app thread survives the final handoff. Files remain staged until
            # publication has finished; Dispose removes only this session's files.
            $session.StopForHandoff()
            if ($session.Failure) {throw $session.Failure}
            if ($session.CancellationRequested) {throw [OperationCanceledException]::new('Application cancelled.')}
            $workerExited=$session.WaitForExit(5000)
            if ($session.Failure) {throw $session.Failure}
            if ($session.CancellationRequested) {throw [OperationCanceledException]::new('Application cancelled.')}
            if (-not $workerExited) {throw 'The isolated application did not stop; originals kept.'}
            return 0
        }
    }
    if ($session.Failure) {throw $session.Failure}
    if ($session.CancellationRequested) {throw [OperationCanceledException]::new('Application cancelled.')}
    return $session.ExitCode
}

function New-ApplicationSessionCancellationCheck($ApplicationSession,[scriptblock]$Callback) {
    # GetNewClosure copies its local scope. Keep this scope small so later
    # batches do not retain earlier receipt, job, and result collections.
    return {& $Callback $ApplicationSession}.GetNewClosure()
}

function Test-ApplicationBatchCancellation($ApplicationSession) {
    if(-not $ApplicationSession){return $false}
    if($ApplicationSession.Failure){throw $ApplicationSession.Failure}
    if($ApplicationSession.CancellationRequested){return $true}
    if(-not $ApplicationSession.Interactive){return $false}
    if(-not $ApplicationSession.HasExited -or -not $ApplicationSession.IsRelayPaused){throw 'Batch publication requires the finished application relay to be paused.'}
    # Only the trusted parent reads keys after accepted handoff, at boundaries
    # outside output transactions and connected source-removal sets.
    while([Console]::KeyAvailable){
        $key=[Console]::ReadKey($true)
        if([int]$key.KeyChar -eq 3 -or ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control))){
            $ApplicationSession.Stop()
            if($ApplicationSession.Failure){throw $ApplicationSession.Failure}
            return $true
        }
        if(-not ($key.Modifiers -band ([ConsoleModifiers]::Control -bor [ConsoleModifiers]::Alt)) -and $key.Key -in [ConsoleKey]::Q,[ConsoleKey]::B,[ConsoleKey]::Escape){
            $choice=if($key.Key -eq [ConsoleKey]::Q){'Exit'}else{'Back'}
            $ApplicationSession.RequestNavigation($choice)
            if($ApplicationSession.Failure){throw $ApplicationSession.Failure}
            return $true
        }
    }
    return $false
}

function Test-ApplicationPreparationNavigation($Session) {
    if($Session.Failure){throw $Session.Failure}
    if($Session.CancellationRequested){throw [OperationCanceledException]::new('Application cancelled.')}
    if(-not $Session.Interactive){return}
    # No worker or relay has started. Poll only between preparation steps;
    # text-entry prompts retain sole ownership while asking for a path.
    while([Console]::KeyAvailable) {
        $key=[Console]::ReadKey($true)
        if([int]$key.KeyChar -eq 3 -or ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control))) {
            $Session.Stop();throw [OperationCanceledException]::new('Application cancelled.')
        }
        if(-not ($key.Modifiers -band ([ConsoleModifiers]::Control -bor [ConsoleModifiers]::Alt)) -and $key.Key -in [ConsoleKey]::Q,[ConsoleKey]::B,[ConsoleKey]::Escape) {
            $choice=if($key.Key -eq [ConsoleKey]::Q){'Exit'}else{'Back'}
            $Session.RequestNavigation($choice)
            throw [OperationCanceledException]::new('Application navigation requested.')
        }
    }
}

function Write-ApplicationBootstrap {
    param($Session,[string]$Entry,[hashtable]$Arguments,$Batch)
    $scriptName=@{Playlist='app/playlists/make_playlists.ps1';C64='app/C64/convert_c64.ps1';ZX='app/ZX/convert_zx.ps1';SD='app/onion/prepare_onion.ps1'}[$Entry]
    $config=@{Entry=$scriptName;Arguments=$Arguments;Batch=$Batch;Version=$script:AppVersion}
    $encoding=New-Object Text.UTF8Encoding($true)
    [IO.File]::WriteAllText((Join-Path $Session.CodePath 'launch.json'),(ConvertTo-Json -InputObject $config -Depth 16 -Compress),$encoding)
    $boot=@'
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'app/runtime/application_session.ps1')
. (Join-Path $PSScriptRoot 'app/runtime/application_entry.ps1')
if (-not (Test-ApplicationWorker)) {throw 'The application did not start inside its required boundary.'}
$config=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'launch.json') -Raw | ConvertFrom-Json
$optiInstalledVersion=[string]$config.Version
if ($config.Entry -ne 'app/onion/prepare_onion.ps1') {
    . (Join-Path $PSScriptRoot 'app/runtime/application_jobs.ps1')
    . (Join-Path $PSScriptRoot 'app/runtime/application_archive.ps1')
}
$parameters=@{}
foreach ($property in $config.Arguments.PSObject.Properties) {$parameters[$property.Name]=$property.Value}
if ($config.Batch) {Set-ApplicationBatchContext $config.Batch}
$code=1
try {& (Join-Path $PSScriptRoot $config.Entry) @parameters;$code=$LASTEXITCODE}
catch {Write-Host ('ERROR: '+$_.Exception.Message);$code=1}
if ($config.Batch) {
    try {
        $null=Invoke-ApplicationRpc -Operation Batch.Complete -Payload @{BatchId=$config.Batch.BatchId;CompletedJobIds=$global:OptiMiyooApplicationContext.Completed.ToArray()}
    } catch {Write-Host 'The batch could not be completed. Check DST before retrying.';$code=1}
}


exit $code
'@
    [IO.File]::WriteAllText((Join-Path $Session.CodePath 'boot.ps1'),($boot -replace '\r?\n',"`r`n"),$encoding)
}

function Write-ApplicationVerifiedReport([string]$Root,$Result,[switch]$PassThru) {
    $lease=$null
    $errors=New-Object 'Collections.Generic.List[string]'
    $saved=@{Csv=$null;Log=$null}
    $stamp=(Get-Date -Format 'yyyyMMdd_HHmmss_fff')+'_'+[Guid]::NewGuid().ToString('N').Substring(0,8)
    try {
        $paths=[ordered]@{
            CSV=(Join-Path $Root ('OptiMiyoo_'+$stamp+'.csv') -ErrorAction Stop)
            Log=(Join-Path $Root ('OptiMiyoo_'+$stamp+'.log') -ErrorAction Stop)
        }
        $lease=Open-SourcePolicyDirectoryLease $Root
        foreach ($kind in $paths.Keys) {
            $stream=$null;$writer=$null;$failure=$null
            try {
                $stream=[IO.File]::Open($paths[$kind],[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
                $writer=New-Object IO.StreamWriter($stream,(New-Object Text.UTF8Encoding($true)))
                if ($kind -eq 'Csv') {
                    # One ordered export list also supplies the header for an empty batch.
                    $fields=[ordered]@{
                        System='System';Source='Source';Playlist='Playlist';MediaFiles='DiskImages'
                        Result='Result';Original='Original';RemovedFiles='RemovedFiles';KeptFiles='KeptFiles'
                        RemovalFailures='RemovalFailures';Detail='Detail'
                    }
                    if ($Result.Results.Count) {
                        $Result.Results | ConvertTo-SafeReportRow -Columns $fields | ConvertTo-Csv -NoTypeInformation |
                            ForEach-Object {$writer.WriteLine($_)}
                    } else {
                        $header=[pscustomobject]$fields | ConvertTo-Csv -NoTypeInformation | Select-Object -First 1
                        $writer.WriteLine($header)
                    }
                } else {
                    $skipped=0
                    foreach($row in $Result.Results){if($row.Result -eq 'Skipped'){$skipped++}}
                    $writer.WriteLine(('OptiMiyoo verified results: {0} published; {1} skipped; {2} failed.' -f $Result.Written,$skipped,$Result.Failed))
                    if ($Result.Cancelled) {$writer.WriteLine('Batch cancelled.')}
                    $writer.WriteLine(('Source policy: '+$Result.SourcePolicy.ToUpperInvariant()))
                    $writer.WriteLine(('Originals in this batch: {0} removed | {1} kept | {2} removal failures' -f $Result.Removed,$Result.Kept,$Result.RemovalFailures))
                    $reasons=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
                    foreach($file in $Result.Sources){
                        if($file.State -ne 'Removed' -and $file.Reason){[void]$reasons.Add([string]$file.Reason)}
                    }
                    foreach ($reason in $reasons) {
                        $writer.WriteLine(('Originals kept: '+(ConvertTo-SafeExternalLine $reason)))
                    }
                    foreach ($row in $Result.Results) {$writer.WriteLine((ConvertTo-SafeExternalLine ($row.Source+': '+$row.Result+' / '+$row.Original+' / '+$row.Detail)))}
                }
                $writer.Flush();$stream.Flush($true)
            } catch {$failure=$_.Exception.Message}
            finally {
                # Close the raw stream even if writer construction failed.
                foreach ($resource in @($writer,$stream)) {
                    if ($resource) {
                        try {$resource.Dispose()} catch {if ($null -eq $failure) {$failure=$_.Exception.Message}}
                    }
                }
            }
            if ($null -eq $failure) {$saved[$kind]=$paths[$kind]}
            else {$errors.Add(($kind+': '+$failure))}
        }
    } catch {$errors.Add($_.Exception.Message)}
    finally {
        if ($lease) {try {$lease.Dispose()} catch {$errors.Add($_.Exception.Message)}}
    }
    $reportError=if($errors.Count){$errors -join ' | '}else{$null}
    if($PassThru){return [pscustomobject]@{Csv=$saved.Csv;Log=$saved.Log;Error=$reportError}}
    if ($null -ne $reportError) {
        Write-Warning ('Result file warning. '+(ConvertTo-SafeExternalLine $reportError))
    }
    if ($saved.Csv) {Write-Host ('Report: '+(ConvertTo-SafeExternalLine $saved.Csv))}
    if ($saved.Log) {Write-Host ('Log: '+(ConvertTo-SafeExternalLine $saved.Log))}
}

function Get-ApplicationBatchResultLines {
    param([Parameter(Mandatory=$true)]$Result,$ReportInfo)
    if($Result.Cancelled){'Batch cancelled. Completed outputs were kept; remaining originals were kept.'}
    else {'Batch finished.'}
    $skipped=0
    foreach($row in $Result.Results){if($row.Result -eq 'Skipped'){$skipped++}}
    'Published: {0} | Skipped: {1} | Failed: {2}' -f $Result.Written,$skipped,$Result.Failed
    if(-not $Result.Written){'No files were published.'}
    if($Result.Failed){'Some outputs could not be published. Review the details below.'}
    # Only the parent knows which prepared files reached DST.
    if($Result.Written -gt 0 -and -not ($Result.Cancelled -or $Result.Failed -or $skipped -or $Result.RemovalFailures) -and
       $Result.PSObject.Properties['Operation'] -and $Result.Operation -eq 'Playlist'){
        $system=ConvertTo-SafeExternalLine ([string]$Result.Results[0].System).ToUpperInvariant()
        "Copy this batch's files from DST to Roms/$system on your SD card."
        'Include .hidden if present, then refresh the game list in Onion.'
    }
    ''
    'Source policy: '+(ConvertTo-SafeExternalLine ([string]$Result.SourcePolicy).ToUpperInvariant())
    'Originals in this batch: {0} removed | {1} kept | {2} removal failures' -f $Result.Removed,$Result.Kept,$Result.RemovalFailures
    if($Result.RemovalFailures){'Some originals could not be removed. Review the details below.'}
    $reasons=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach($file in $Result.Sources){
        if($file.State -ne 'Removed' -and $file.Reason){[void]$reasons.Add([string]$file.Reason)}
    }
    foreach($reason in $reasons){
        'Originals kept: '+(ConvertTo-SafeExternalLine $reason)
    }
    if($ReportInfo){
        ''
        if($null -ne $ReportInfo.Error){'Result file warning. '+(ConvertTo-SafeExternalLine $ReportInfo.Error)}
        if($ReportInfo.Csv){'Report: '+(ConvertTo-SafeExternalLine $ReportInfo.Csv)}
        if($ReportInfo.Log){'Log: '+(ConvertTo-SafeExternalLine $ReportInfo.Log)}
    }
    if($Result.Results){
        ''
        'Output details:'
        foreach($item in $Result.Results){ConvertTo-SafeExternalLine ($item.Source+': '+$item.Result+' / '+$item.Detail)}
    }
}

function Get-ApplicationBatchResultModel {
    param([Parameter(Mandatory=$true)]$Result,$ReportInfo,[int]$Page=0,[long]$Anchor=-1)
    Get-ApplicationResultModel -SourceLines @(Get-ApplicationBatchResultLines $Result $ReportInfo) -Title 'Batch results' `
        -Page $Page -Anchor $Anchor -SectionHeadings @('Output details:')
}

function Read-ApplicationBatchResult {
    param([Parameter(Mandatory=$true)]$Result,$ReportInfo,[switch]$NoAnimation,[switch]$NoColor,
          [ValidateSet('CRT','Smooth')][string]$DisplayEffect='CRT',[ValidateSet('Main','Settings','Exit')][string]$Destination='Main')
    Read-ApplicationResult -Lines @(Get-ApplicationBatchResultLines $Result $ReportInfo) -Title 'Batch results' `
        -SectionHeadings @('Output details:') -Destination $Destination -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $DisplayEffect
}

function Show-ApplicationBatchResult {
    param([Parameter(Mandatory=$true)]$Result,$ReportInfo,[switch]$NoPause,[switch]$NoAnimation,[switch]$NoColor,
          [ValidateSet('CRT','Smooth')][string]$DisplayEffect='CRT')
    if($NoPause -or $Host.Name -ne 'ConsoleHost' -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected){
        Write-ApplicationResultText -Lines @(Get-ApplicationBatchResultLines $Result $ReportInfo)
        return $true
    }
    Read-ApplicationBatchResult -Result $Result -ReportInfo $ReportInfo -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $DisplayEffect
}

function Initialize-ApplicationVersion([string]$ApplicationRoot) {
    # Trusted prompts use the same installed version format as the packager.
    $stream=$null;$reader=$null
    try {
        $stream=[IO.File]::OpenRead((Join-Path $ApplicationRoot 'VERSION'))
        $reader=[IO.BinaryReader]::new($stream)
        $bytes=$reader.ReadBytes(65)
    } finally {
        if ($reader) {$reader.Dispose()} elseif ($stream) {$stream.Dispose()}
    }
    $invalid='Invalid installed application version.'
    if ($bytes.Length -lt 1 -or $bytes.Length -gt 64) {throw $invalid}
    $version=[Text.Encoding]::UTF8.GetString($bytes).Trim([char[]]" `t`r`n")
    $number='(?:0|[1-9][0-9]{0,5})'
    $pattern='\A{0}\.{0}\.{0}(?:(?<kind>[-+])(?<label>[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?\z' -f $number
    $parsed=[regex]::Match($version,$pattern)
    if (-not $parsed.Success) {throw $invalid}
    $label=$parsed.Groups['label'].Value
    if ($label.Length -gt 32 -or ($parsed.Groups['kind'].Value -eq '-' -and $label -match '(?:\A|\.)0[0-9]+(?:\.|\z)')) {
        throw $invalid
    }
    $script:AppVersion=$version
}

function Invoke-ApplicationHost {
    param([Parameter(Mandatory=$true)][string]$ApplicationRoot,[string]$Entry,[hashtable]$Arguments)
    $ErrorActionPreference='Stop'
    Assert-ApplicationRootIdentity -Path $ApplicationRoot
    $application=[IO.Path]::GetFullPath($ApplicationRoot)
    Initialize-ApplicationVersion $application
    $originalRoot=$application
    if ($Arguments.Root) {
        $rootProvider=$null;$rootDrive=$null
        $originalRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
            [string]$Arguments.Root,[ref]$rootProvider,[ref]$rootDrive)
        if ($rootProvider.Name -ne 'FileSystem') {throw 'The collection root must be a filesystem path.'}
        Assert-ApplicationRootIdentity -Path ([string]$Arguments.Root) -ResolvedPath $originalRoot
    }
    $originalArguments=$Arguments.Clone()
    $menu=($Entry -eq 'Playlist' -and -not $Arguments.System -and -not $Arguments.C64Convert -and -not $Arguments.ZXConvert -and -not $Arguments.PrepareOnion -and -not $Arguments.Preview)
    if ($Arguments.C64Convert) {$Entry='C64'}
    elseif ($Arguments.ZXConvert) {$Entry='ZX'}
    elseif ($Arguments.PrepareOnion) {$Entry='SD'}
    if ($Entry -eq 'SD') {
        $originalArguments.OnionRoot=$null
        if (-not [string]::IsNullOrWhiteSpace([string]$Arguments.OnionRoot)) {
            # Resolve against the caller's PowerShell location before capturing
            # the card path; the process working directory can be different.
            $onionProvider=$null;$onionDrive=$null
            $onionPath=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
                [string]$Arguments.OnionRoot,[ref]$onionProvider,[ref]$onionDrive)
            if ($onionProvider.Name -ne 'FileSystem') {throw 'The SD root must be a filesystem path.'}
            Assert-ApplicationRootIdentity -Path ([string]$Arguments.OnionRoot) -ResolvedPath $onionPath
            $originalArguments.OnionRoot=$onionPath
        }
    }
    Initialize-ApplicationSession
    [OptiMiyoo.ApplicationConsoleWindow]::EnsureRoom()
    $startPage='Main'
    if ($Arguments.StartPage) {$startPage=[string]$Arguments.StartPage}
    $explicitStorage=($Arguments.ContainsKey('Storage') -and $Arguments.Storage -in 'Auto','Zip','Loose','Folders')
    if (-not $explicitStorage -and $Entry -in 'C64','ZX') {
        $startPage=$Entry;$Entry='Playlist';$menu=$true
    }
    $consoleScreen=$null;$session=$null;$pendingSdReceipt=$null;$pendingBatchReceipt=$null
    $deferredFailures=New-Object 'System.Collections.Generic.List[string]'
    $deferredWarnings=New-Object 'System.Collections.Generic.List[string]'
    # One bounded diagnostic sink survives archive tasks and batch navigation.
    $archiveWarningSink=New-ApplicationArchiveWarningSink
    try {
        $interactiveScreen=(($menu -or $Arguments.Preview) -and $Host.Name -eq 'ConsoleHost' -and
            -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected)
        $displayEffect='CRT';if ($Arguments.DisplayEffect) {$displayEffect=[string]$Arguments.DisplayEffect}
        $NoAnimation=[bool]$originalArguments.NoAnimation;$NoColor=[bool]$originalArguments.NoColor
        $sdProgress={param($Stage,$Detail,$Completed,$Total,$Unit)
            # Losing a terminal frame must not interrupt a verified SD write.
            try {Show-OnionProgress -Stage $Stage -Detail $Detail -Completed $Completed -Total $Total -Unit $Unit}
            catch {Write-Verbose 'Could not refresh the SD progress display.'}
        }
        $again=$true;$exitCode=1;$selectedOnionRoot=$null;$resumeSelection=$null;$nextBatchSelection=$null
        if ($Entry -eq 'SD') {$selectedOnionRoot=$originalArguments.OnionRoot}
        while ($again) {
            if ($interactiveScreen -and -not $consoleScreen) {
                $consoleScreen=[OptiMiyoo.ApplicationConsoleWindow]::OpenScreen()
            }
            $again=$false;$session=$null;$broker=$null;$native=$null;$state=$null;$sd=$null;$sdResult=$null;$reportInfo=$null
            $sdOwner=[pscustomobject]@{Session=$null}
            $brokerOwner=[pscustomobject]@{Session=$null}
            $approvedSelection=$nextBatchSelection;$nextBatchSelection=$null
            $menuOnly=($menu -and $Entry -ne 'SD' -and -not $approvedSelection)
            $preparationCancellation=$null
            $showSdFailure=$false
            $progressDisplay=$false;$previousEffect=$script:DisplayEffect;$cancelled=$false;$sdPlan=$null
            try {
                if ($Entry -eq 'SD') {
                    $script:DisplayEffect=$displayEffect
                    Initialize-Display;$progressDisplay=$true
                    $null=& $sdProgress 'Preparing SD setup' 'Starting a protected setup session.' 0 -1 systems
                } else {Write-Host '';Write-Host 'Preparing isolated OptiMiyoo...' -ForegroundColor Cyan}
                $session=[OptiMiyoo.ApplicationSession]::Create()
                if($approvedSelection){
                    $session.NavigationEnabled=$true
                    $preparationSession=$session
                    $preparationTest=(Get-Command Test-ApplicationPreparationNavigation).ScriptBlock
                    $preparationCancellation=New-ApplicationSessionCancellationCheck $preparationSession $preparationTest
                    & $preparationCancellation
                }
                if ($Entry -eq 'SD' -and $selectedOnionRoot -and -not $Arguments.Preview) {
                    $sdNavigation={Test-ApplicationPreparationNavigation $session}
                    $sd=New-ApplicationSdSession -OnionRoot $selectedOnionRoot -WorkRoot $session.WorkPath -Progress $sdProgress -CancellationCheck $sdNavigation -SessionOwner $sdOwner
                    if($originalArguments.SelectionOnly) {
                        $sdPlan=ConvertTo-ApplicationSdSelection -Session $sd -EnableSystems $originalArguments.EnableSystems -DisableSystems $originalArguments.DisableSystems
                    } elseif($originalArguments.ContainsKey('EnableSystems') -or $originalArguments.ContainsKey('DisableSystems')) {
                        throw 'SD system selections require SelectionOnly.'
                    } elseif($menu) {
                        $sdPlan=Invoke-ApplicationSdChecklist -SdSession $sd -ApplicationSession $session
                        if($sdPlan -and $sdPlan.Choice -eq 'Exit'){$exitCode=0;break}
                        if($null -eq $sdPlan) {
                            # Finally closes the frozen snapshot and idle session;
                            # no worker starts and no card files are published.
                            $selected=Invoke-ApplicationSdFolderPrompt -Session $session -OwnConsole -DisplayEffect $displayEffect -NoAnimation:$NoAnimation -NoColor:$NoColor
                            if($selected -and $selected -isnot [string] -and $selected.Choice -eq 'Exit'){$exitCode=0;break}
                            $selectedOnionRoot=$selected
                            if(-not $selected){$Entry='Playlist';$startPage='Main'}
                            $again=$true
                            continue
                        }
                    }
                }
                # SD cancellation needs only the snapshot/checklist. Build the
                # isolated updater after Apply, once there is work to prepare.
                if ($Entry -eq 'SD') {
                    $null=& $sdProgress 'Preparing selected changes' 'Preparing the protected config updater.' 0 -1 systems
                }
                $staged=New-ApplicationStagedCode -ApplicationRoot $application -Session $session
                $receipts=New-ApplicationReceiptStore
                if ($Entry -ne 'SD' -and -not $Arguments.Preview -and -not $menuOnly) {
                    # No worker is alive in this fresh session while host-owned
                    # collection snapshots are copied into writable staging.
                    if($preparationCancellation){& $preparationCancellation}
                    $broker=New-ApplicationBrokerSession -OriginalRoot $originalRoot -WorkRoot $session.WorkPath -CancellationCheck $preparationCancellation -SessionOwner $brokerOwner
                    if($preparationCancellation){& $preparationCancellation}
                    $native=New-ApplicationJobBroker -ApplicationRoot $application -ReceiptStore $receipts
                }
                $existing='Ask';if ($originalArguments.Existing) {$existing=[string]$originalArguments.Existing}
                $state=[pscustomobject]@{Session=$session;Broker=$broker;Native=$native;Receipts=$receipts;ArchiveWarningSink=$archiveWarningSink;Existing=$existing;Grant=$null;Completed=$false;Result=$null;Pending=$null;BatchView=$null;ResumeSelection=$null;StopRequested=$false;NextOnionRoot=$null;MenuOnly=$menuOnly;NextBatchSelection=$null;DisplayEffect=$displayEffect;NoAnimation=[bool]$Arguments.NoAnimation;NoColor=[bool]$Arguments.NoColor}
                $worker=@{Root=$session.WorkPath;Existing=$existing;SourcePolicy='Keep';DisplayEffect=$displayEffect}
                foreach ($key in 'NoAnimation','NoColor','Preview') {if ($Arguments.ContainsKey($key)) {$worker[$key]=[bool]$Arguments[$key]}}
                if ($Entry -eq 'Playlist' -and $Arguments.Preview -and $Arguments.PreviewSection) {$worker.PreviewSection=[string]$Arguments.PreviewSection}
                if ($menuOnly) {$worker.StartPage=$startPage}
                if($menuOnly -and $resumeSelection){
                    foreach($key in 'Storage','SingleStorage'){if($resumeSelection[$key]){$worker[$key]=$resumeSelection[$key]}}
                }
                $batch=$null;$bootstrapEntry=$Entry
                if ($approvedSelection -or (-not $menu -and -not $Arguments.Preview -and $Entry -ne 'SD')) {
                    if($approvedSelection){
                        $selection=Get-ApplicationSelection ([pscustomobject]$approvedSelection)
                        $policy=[string]$approvedSelection.SourcePolicy
                        if($policy -notin 'Keep','Remove'){throw 'Approved batch policy is unavailable.'}
                        $bootstrapEntry=[string]$selection.Operation
                        $state.ResumeSelection=$approvedSelection.Clone()
                    }else{
                        $output=Resolve-ApplicationOutputSelection -Operation $Entry -Storage $Arguments.Storage -SingleStorage $Arguments.SingleStorage
                        $selection=Get-ApplicationSelection ([pscustomobject]@{Operation=$Entry;System=$Arguments.System;Storage=$output.Storage;SingleStorage=$output.SingleStorage})
                        $policy='Keep';if ($Arguments.SourcePolicy -eq 'Remove') {$policy='Remove'}
                    }
                    try {$batch=Start-ApplicationBrokerBatch -Session $broker @selection -SourcePolicy $policy -Existing $existing -CancellationCheck $preparationCancellation}
                    catch {
                        if($approvedSelection){
                            if($session.Failure){throw $session.Failure}
                            # Native verification wraps callback cancellation.
                            # A real error racing with Stop must remain an error.
                            $cause=$_.Exception
                            while($cause){
                                if($session.CancellationRequested -and $cause -is [OperationCanceledException]){throw [OperationCanceledException]::new('Application cancelled.')}
                                $cause=$cause.InnerException
                            }
                        }
                        throw
                    }
                    if ($bootstrapEntry -eq 'Playlist') {$worker.System=$selection.System;$worker.SingleStorage=$selection.SingleStorage}
                    else {[void]$worker.Remove('Preview')}
                    $worker.Storage=$selection.Storage
                }
                if ($Entry -eq 'SD') {
                    if (-not $sd) {throw 'Supply the SD root, or choose S from the main menu.'}
                    $worker=@{OnionRoot=$sd.StagedRoot;NoAnimation=$NoAnimation;NoColor=$NoColor;DisplayEffect=$displayEffect;PlainProgress=(-not $session.Interactive)}
                    if($sdPlan){foreach($key in $sdPlan.Keys){$worker[$key]=$sdPlan[$key]}}
                }
                $session.NavigationEnabled=($Entry -eq 'SD' -or $null -ne $batch)
                Write-ApplicationBootstrap $session $bootstrapEntry $worker $batch
                $operations=[string[]]@('Policy.Source','Policy.Overwrite','Batch.Begin','Batch.Jobs','Batch.Complete','Display.Preference','SD.Select','Native.Start','Native.Read','Native.Stop','Archive.Start','Archive.Read','Archive.Stop')
                if($menuOnly){$operations=[string[]]@('Policy.Source','Batch.Begin','SD.Select','Display.Preference')}
                if ($Arguments.Preview) {$operations=[string[]]@('Display.Preference')}
                # Only one renderer owns the console while the isolated worker runs.
                if ($progressDisplay) {$progressDisplay=$false;Restore-Display}
                $session.Start('boot.ps1',[string[]]$staged.Assemblies,$operations)
                $exitCode=Invoke-ApplicationHostLoop $state
                if ($native) {Close-ApplicationJobBroker $native}
                if ($broker) {Close-ApplicationArchiveSession $broker}
                if (-not $state.Pending -and $broker -and $broker.ActiveBatch) {
                    # A worker exit code is not evidence of a completed batch.
                    # With no handoff, verify no outputs and keep every original.
                    $state.Pending=@{BatchId=$broker.ActiveBatch.BatchId;CompletedJobIds=[string[]]@()}
                }
                if ($state.Pending) {
                    $pending=$state.Pending
                    $completionOptions=@{}
                    if($state.StopRequested){
                        $publicationSession=$session
                        $cancellationTest=(Get-Command Test-ApplicationBatchCancellation).ScriptBlock
                        $completionOptions.CancellationCheck=New-ApplicationSessionCancellationCheck $publicationSession $cancellationTest
                    }
                    $state.Result=Complete-ApplicationBrokerBatch -Session $broker @pending -ReceiptStore $receipts @completionOptions
                    $state.Completed=$true
                    if($session.Failure){throw $session.Failure}
                }
                if ($Entry -eq 'SD' -and $exitCode -eq 0) {
                    # Drain no more worker output over the parent's verified update panel.
                    if ($session.Interactive) {
                        try {[void]$session.PauseRelayForPublication()}
                        catch {
                            if ($session.Failure) {throw $session.Failure}
                            if ($session.CancellationRequested) {throw [OperationCanceledException]::new('Application cancelled.')}
                            throw
                        }
                    }
                    $script:DisplayEffect=$displayEffect
                    Initialize-Display;$progressDisplay=$true
                    # A fatal write or restore can leave recovery advice instead
                    # of a result object. Keep it readable before the launcher exits.
                    $showSdFailure=$menu -and $interactiveScreen -and -not $originalArguments.NoPause
                    $sdResult=Complete-ApplicationSdSession -Session $sd -Progress $sdProgress -ApplicationSession $session
                    $showSdFailure=$false
                    # Keep completed SD results through relay shutdown too. Back
                    # can arrive after the final save but before the menu resumes.
                    if (-not $sdResult.Cancelled -or $sdResult.Changed -or $sdResult.Failed -or
                        $sdResult.VerifiedBackups -or $sdResult.UnverifiedBackups) {
                        $pendingSdReceipt=$sdResult
                    }
                }
                if ($state.NextOnionRoot) {$selectedOnionRoot=$state.NextOnionRoot;$Entry='SD';$again=$true}
                if($state.NextBatchSelection){
                    if($exitCode -ne 0 -or $session.Failure -or $session.CancellationRequested){throw 'Approved batch handoff did not complete.'}
                    $nextBatchSelection=$state.NextBatchSelection.Clone();$state.NextBatchSelection=$null;$again=$true
                }
            } catch {
                $failure=$_;$nextBatchSelection=$null
                if($state){$state.NextBatchSelection=$null}
                if ($progressDisplay) {$progressDisplay=$false;try {Restore-Display} catch {}}
                if ($session -and $session.CancellationRequested -and -not $session.Failure -and $failure.Exception -is [OperationCanceledException]) {
                    $cancelled=$true;$exitCode=137
                } else {
                    $failureMessage='OptiMiyoo could not complete safely: '+(ConvertTo-SafeExternalLine $failure.Exception.Message)
                    if ($consoleScreen -or $showSdFailure) {$deferredFailures.Add($failureMessage)}
                    else {Write-Host $failureMessage -ForegroundColor Red}
                    $exitCode=1
                }
            }
            finally {
                try {if ($progressDisplay) {Restore-Display}} catch {}
                finally {
                    $script:DisplayEffect=$previousEffect
                    try {
                        # Attempt every independent service owner before propagating
                        # the first service-close error, including a terminating warning.
                        $serviceCleanupFailure=$null
                        try {if ($native) {Close-ApplicationJobBroker $native}}
                        catch {$serviceCleanupFailure=$_}
                        $brokerToClose=if($broker){$broker}else{$brokerOwner.Session}
                        try {if ($brokerToClose) {Close-ApplicationArchiveSession $brokerToClose}}
                        catch {if ($null -eq $serviceCleanupFailure) {$serviceCleanupFailure=$_}}
                        try {if ($brokerToClose) {Close-ApplicationBrokerSession $brokerToClose}}
                        catch {if ($null -eq $serviceCleanupFailure) {$serviceCleanupFailure=$_}}
                        try {if ($sdOwner.Session) {Close-ApplicationSdSession -Session $sdOwner.Session}}
                        catch {if ($null -eq $serviceCleanupFailure) {$serviceCleanupFailure=$_}}
                        if ($null -ne $serviceCleanupFailure) {throw $serviceCleanupFailure}
                    } finally {
                        try {
                            if ($session) {
                                $session.Dispose()
                                if ($session.CleanupWarning) {
                                    $cleanupWarning=ConvertTo-SafeExternalLine $session.CleanupWarning
                                    if ($consoleScreen) {$deferredWarnings.Add($cleanupWarning)}
                                    else {
                                        try {Write-Warning $cleanupWarning}
                                        catch [Management.Automation.ActionPreferenceStopException] {
                                            # The warning was emitted. Verified SD results still need to be shown.
                                            if(-not $sdResult){throw}
                                        }
                                    }
                                }
                            }
                        } catch {
                            if($null -eq $serviceCleanupFailure){throw}
                            $secondary='Additional relay cleanup error: '+(ConvertTo-SafeExternalLine $_.Exception.Message)
                            if($consoleScreen){$deferredWarnings.Add($secondary)}
                            else {try {Write-Warning $secondary -WarningAction Continue} catch {}}
                        } finally {
                            # Save any already verified result even if the relay
                            # or another service could not clean up.
                            if ($state -and $state.Result) {
                                $reportInfo=Write-ApplicationVerifiedReport $originalRoot $state.Result -PassThru
                                # Keep the verified result until it has been shown. Even a
                                # service or relay cleanup failure can follow publication.
                                $pendingBatchReceipt=$state.Result
                            }
                        }
                    }
                }
            }
            $navigation=if($session){$session.NavigationRequested}else{$null}
            if($navigation -and $exitCode -ne 1){$exitCode=0}
            if($cancelled -and -not $navigation){break}
            if ($state) {$displayEffect=$state.DisplayEffect}
            # NoPause writes directly to the primary screen. A subsequent
            # menu opens its own alternate screen without erasing the result.
            if ($originalArguments.NoPause -and $consoleScreen -and ($sdResult -or $pendingBatchReceipt)) {
                $consoleScreen.Dispose();$consoleScreen=$null
            }
            if ($state -and $state.Result) {
                $resultCancelled=$false
                if($null -ne $state.Result.PSObject.Properties['Cancelled']){$resultCancelled=[bool]$state.Result.Cancelled}
                # The final page uses verified results after the relay stops.
                if($resultCancelled){$again=$false;if($exitCode -ne 1){$exitCode=137}}
                if ($state.Result.Failed -or $state.Result.RemovalFailures) {$exitCode=1}
                if (-not $menu -or (-not $resultCancelled -and -not $navigation)) {
                    $pauseForResults=($menu -and $interactiveScreen -and -not $originalArguments.NoPause)
                    $returnToMenu=Show-ApplicationBatchResult -Result $state.Result -ReportInfo $reportInfo -NoPause:(-not $pauseForResults) `
                        -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $displayEffect
                    $pendingBatchReceipt=$null
                    if($pauseForResults){$again=$returnToMenu;if($again){$startPage='Main'}}
                }
            }
            if ($sdResult) {
                if ($sdResult.Cancelled) {$exitCode=137}
                if ($sdResult.Failed) {$exitCode=1}
                if (-not $menu -or -not $pendingSdReceipt -or (-not $sdResult.Cancelled -and -not $navigation)) {
                    $returnToMenu=Show-ApplicationSdResult -Result $sdResult -NoPause:($sdResult.Cancelled -or $navigation -or $originalArguments.NoPause -or -not $menu) `
                        -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $displayEffect
                    $pendingSdReceipt=$null
                    if ($menu) {$selectedOnionRoot=$null;$Entry='Playlist';$startPage='Main';$again=($returnToMenu -and -not $sdResult.Cancelled)}
                }
            }
            if ($pendingSdReceipt -or $pendingBatchReceipt) {
                # Read only after the worker and its relay have stopped. On exit
                # leave a copy on the caller's primary screen as well.
                $canResume=($navigation -eq 'Back' -and $exitCode -ne 1 -and -not $deferredFailures.Count)
                if ($interactiveScreen -and -not $originalArguments.NoPause) {
                    $destination=if(-not $canResume){'Exit'}elseif($pendingSdReceipt){'SD'}else{'Settings'}
                    if ($pendingSdReceipt) {
                        $resume=Read-ApplicationSdResult -Result $sdResult -Destination $destination `
                            -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $displayEffect
                    } else {
                        $resume=Read-ApplicationBatchResult -Result $pendingBatchReceipt -ReportInfo $reportInfo `
                            -Destination $destination -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $displayEffect
                    }
                    if ($canResume -and -not $resume) {$navigation='Exit';$canResume=$false}
                } elseif ($canResume) {
                    if ($pendingBatchReceipt) {Write-ApplicationResultText -Lines @(Get-ApplicationBatchResultLines $pendingBatchReceipt $reportInfo)}
                    else {Write-ApplicationResultText -Lines @(Get-ApplicationSdResultLines $sdResult)}
                }
                if ($canResume) {$pendingSdReceipt=$null;$pendingBatchReceipt=$null}
            }
            if($navigation) {
                $nextBatchSelection=$null
                if($state){$state.NextBatchSelection=$null}
                # Navigation never authorizes new writes. Unpublished staging is
                # discarded above; transactions already committed remain intact.
                $again=($navigation -eq 'Back' -and $menu -and $exitCode -ne 1 -and -not $deferredFailures.Count)
                if($again) {
                    if($sd -or $Entry -eq 'SD'){$Entry='Playlist';$startPage='SD';$selectedOnionRoot=$null;$resumeSelection=$null}
                    elseif($state -and $state.ResumeSelection){
                        $resumeSelection=$state.ResumeSelection;$Entry='Playlist'
                        $startPage=if($resumeSelection.Operation -eq 'Playlist'){'Storage:'+$resumeSelection.System}else{$resumeSelection.Operation}
                    } elseif($approvedSelection){
                        # Back during pre-worker snapshot/planning restores only
                        # the menu choices; the consumed grant is never reused.
                        $resumeSelection=$approvedSelection.Clone();$Entry='Playlist'
                        $startPage=if($resumeSelection.Operation -eq 'Playlist'){'Storage:'+$resumeSelection.System}else{$resumeSelection.Operation}
                    } else {$Entry='Playlist';$startPage='Main'}
                }
                if($exitCode -eq 137){$exitCode=0}
            }
        }
    } finally {
        # Stop the relay before restoring the caller's primary screen, even if
        # a broker cleanup or a later result prompt failed during unwinding.
        try {
            if ($session) {$session.Dispose()}
            if ($deferredFailures.Count -and $showSdFailure) {
                try {
                    $null=Read-ApplicationResult -Lines $deferredFailures.ToArray() -Title 'SD setup failed' -Destination Exit `
                        -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $displayEffect
                } catch {
                    # A broken display must not replace the error. The primary
                    # screen below still receives the full escaped message.
                }
            }
        }
        finally {
            try {if ($consoleScreen) {$consoleScreen.Dispose()}}
            finally {
                try {
                    foreach ($message in $deferredFailures) {Write-Host $message -ForegroundColor Red}
                    if ($pendingSdReceipt) {Write-ApplicationResultText -Lines @(Get-ApplicationSdResultLines $pendingSdReceipt)}
                    if ($pendingBatchReceipt) {Write-ApplicationResultText -Lines @(Get-ApplicationBatchResultLines $pendingBatchReceipt $reportInfo)}
                    foreach ($message in $deferredWarnings) {
                        if($null -ne $serviceCleanupFailure){Write-Warning $message -WarningAction Continue}
                        else {Write-Warning $message}
                    }
                } finally {
                    # Archive diagnostics are already escaped. Show them only
                    # after relay and primary-screen cleanup have been attempted.
                    foreach ($message in @(Get-ApplicationArchiveWarningLines $archiveWarningSink)) {
                        Write-Warning $message -WarningAction Continue
                    }
                }
            }
        }
    }
    return [int]$exitCode
}
