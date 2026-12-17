# The SD root comes from the original command line or the parent's own console.
# Child output can only request the exact extension patch computed here from
# frozen original bytes; it cannot supply a host path, replacement, or backup.
. (Join-Path $PSScriptRoot 'application_entry.ps1')
. (Join-Path $PSScriptRoot '../shared/compile_support.ps1')
. (Join-Path $PSScriptRoot '../onion/core_support.ps1')
. (Join-Path $PSScriptRoot 'application_prompts.ps1')
if(-not (Get-Variable ApplicationSdStates -Scope Script -ErrorAction SilentlyContinue)){$script:ApplicationSdStates=@{}}
$script:ApplicationSdCodeRoot=Split-Path -Parent $PSScriptRoot

function Initialize-ApplicationSdSupport {
    if(Get-Variable ApplicationSdModule -Scope Script -ErrorAction SilentlyContinue){return}
    $script:ApplicationSdModule=New-Module -Name OptiMiyooSdBroker -ArgumentList $script:ApplicationSdCodeRoot -ScriptBlock {
        param($codeRoot)
        . (Join-Path $codeRoot 'shared/compile_support.ps1')
        . (Join-Path $codeRoot 'onion/core_support.ps1')
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $codeRoot 'onion/prepare_onion.ps1'),[ref]$tokens,[ref]$errors)
        if($errors.Count){throw 'Installed SD helpers failed syntax validation.'}
        foreach($name in 'Initialize-OnionPathLease','Write-OnionBytesVerified') {
            $definitions=@($ast.EndBlock.Statements | Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $name})
            if($definitions.Count -ne 1){throw 'Installed SD helper is missing or ambiguous.'}
            . ([scriptblock]::Create($definitions[0].Extent.Text))
        }
        Initialize-OnionPathLease
        function Open-OptiInputLease([string]$Path,[string]$Root) {
            return [OptiMiyoo.OnionPathLease]::Open($Path,$Root,$false,$false,$false)
        }
    }
}

function Get-ApplicationSdState($Session) {
    if($null -eq $Session -or $Session.Id -isnot [string] -or -not $script:ApplicationSdStates.ContainsKey($Session.Id)){throw 'Unknown SD setup session.'}
    $state=$script:ApplicationSdStates[$Session.Id]
    if(-not [object]::ReferenceEquals($Session,$state.Handle) -or $state.Closed){throw 'SD setup session is closed or forged.'}
    return $state
}

function Read-ApplicationSdBytes([IO.Stream]$Stream,[long]$Maximum) {
    $length=$Stream.Length
    if($length -gt $Maximum -or $length -gt [int]::MaxValue){throw 'SD metadata exceeds its supported size.'}
    $Stream.Position=0
    try {
        # The leased config is seekable and has a known size. Read into the
        # result once, preserving the snapshot bound even if its length changes.
        $bytes=[byte[]]::new([int]$length)
        $offset=0
        while($offset -lt $bytes.Length){
            $read=$Stream.Read($bytes,$offset,$bytes.Length-$offset)
            if($read -le 0){throw 'SD metadata changed while reading.'}
            $offset+=$read
        }
        if($Stream.Length -ne $length -or $Stream.ReadByte() -ne -1){throw 'SD metadata changed while reading.'}
        return ,$bytes
    } finally {$Stream.Position=0}
}

function Add-ApplicationSdSnapshotFile($State,[string]$Relative,[long]$Maximum,[switch]$Config) {
    if($State.Files.ContainsKey($Relative) -or $State.UnavailableConfigs.ContainsKey($Relative)){return}
    # Callers supply only fixed installed profile config paths;
    # no path is taken from the child.
    $path=Join-Path $State.OriginalRoot $Relative.Replace('/',[IO.Path]::DirectorySeparatorChar)
    if(-not (Test-Path -LiteralPath $path)){return}
    $lease=$null;$output=$null;$unavailable=''
    try {
        try{$lease=[OptiMiyoo.OnionPathLease]::Open($path,$State.OriginalRoot,$false,$false,$false)}
        catch {
            $cause=$_.Exception
            while($cause -and $cause -isnot [ComponentModel.Win32Exception]){$cause=$cause.InnerException}
            if(-not $Config -or -not $cause -or $cause.NativeErrorCode -notin 32,33){throw}
            # Only an original sharing conflict is skippable. A linked or
            # wrong-type path must still fail even when it is also in use.
            Assert-PlainOnionPath $path $State.OriginalRoot
            $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SD config is linked or has the wrong type; left unchanged.'}
            $unavailable='Config is in use'
        }
        if($lease -and $Config -and $lease.Stream.Length -gt $Maximum){$unavailable='Config exceeds 1 MiB'}
        if($unavailable){
            # These records carry no captured bytes, lease or patch authority.
            # They exist only for the checklist and accurate skipped receipts.
            $State.UnavailableConfigs[$Relative]=[pscustomobject]@{Relative=$Relative;Folder=$Relative.Split('/')[1];Reason=$unavailable}
            return
        }
        if($lease.Stream.Length -gt $Maximum -or $State.TotalBytes+$lease.Stream.Length -gt 2147483648){throw 'SD snapshot exceeds its supported inspection size.'}
        $target=Join-Path $State.StagedRoot $Relative.Replace('/',[IO.Path]::DirectorySeparatorChar)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        $output=[IO.File]::Open($target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $bytes=$null
        # Use one pinned read for both the staged copy and patch authority.
        if($Config){$bytes=Read-ApplicationSdBytes $lease.Stream $Maximum;$output.Write($bytes,0,$bytes.Length)}
        else{$lease.Stream.CopyTo($output)}
        $output.Flush($true);$output.Dispose();$output=$null
        $State.TotalBytes+=$lease.Stream.Length
        $State.Files[$Relative]=[pscustomobject]@{Path=$path;Relative=$Relative;Lease=$lease;Bytes=$bytes;Config=[bool]$Config;OriginalValid=$false;Expected=$null;Changed=$false;Folder='';Extensions=@();OriginalTypeState='Unknown';OffWouldClearFilter=$false;FilterReason='';EnableLimitReason=''}
        $lease=$null
    }finally{
        # A failed staged flush can also fail during close; release the original
        # even before it has been registered in the session snapshot.
        try{if($output){$output.Dispose()}}finally{if($lease){$lease.Dispose()}}
    }
}

function New-ApplicationSdSession {
    param([Parameter(Mandatory=$true)][string]$OnionRoot,[Parameter(Mandatory=$true)][string]$WorkRoot,[scriptblock]$Progress,[scriptblock]$CancellationCheck,$SessionOwner=$null)
    if($null -ne $SessionOwner){
        $slot=$SessionOwner.PSObject.Properties['Session']
        if($null -eq $slot -or $slot.MemberType -ne [Management.Automation.PSMemberTypes]::NoteProperty -or $null -ne $slot.Value){throw 'SD startup requires a fresh caller-owned Session slot.'}
    }
    Assert-ApplicationRootIdentity -Path $OnionRoot
    Initialize-ApplicationSdSupport
    $original=[IO.Path]::GetFullPath($OnionRoot);$work=[IO.Path]::GetFullPath($WorkRoot)
    $originalPrefix=$original.TrimEnd('\','/')+'\';$workPrefix=$work.TrimEnd('\','/')+'\'
    if($originalPrefix.Equals($workPrefix,[StringComparison]::OrdinalIgnoreCase) -or $originalPrefix.StartsWith($workPrefix,[StringComparison]::OrdinalIgnoreCase) -or $workPrefix.StartsWith($originalPrefix,[StringComparison]::OrdinalIgnoreCase)){throw 'SD staging must be separate from the selected SD root.'}
    if(-not [IO.Directory]::Exists($work)){throw 'SD staging must already exist and belong to the application session.'}
    $state=[pscustomobject]@{Handle=$null;OriginalRoot=$original;StagedRoot=(Join-Path $work 'Onion');RootLease=$null;Files=@{};UnavailableConfigs=@{};TotalBytes=0L;Closed=$false;Completed=$false;SelectionFinalized=$false;BackupRoot=$null;VerifiedBackups=(New-Object 'Collections.Generic.List[object]');UnverifiedBackups=(New-Object 'Collections.Generic.List[object]')}
    $workLease=$null;$registered=$false;$startupFailure=$null
    try {
        if($CancellationCheck -and (& $CancellationCheck)){throw [OperationCanceledException]::new('SD setup cancelled.')}
        $state.RootLease=[OptiMiyoo.OnionPathLease]::Open($original,$original,$true,$false,$false)
        $emu=Join-Path $original 'Emu'
        $emuLease=[OptiMiyoo.OnionPathLease]::Open($emu,$original,$true,$false,$false);$emuLease.Dispose()
        $workLease=[OptiMiyoo.OnionPathLease]::Open($work,$work,$true,$false,$false)
        if(Test-Path -LiteralPath $state.StagedRoot){throw 'SD snapshot needs a fresh Onion staging folder.'}
        [void][IO.Directory]::CreateDirectory((Join-Path $state.StagedRoot 'Emu'))
        $profiles=@(Get-OnionSetupProfiles $script:ApplicationSdCodeRoot)
        for($index=0;$index -lt $profiles.Count;$index++) {
            $profile=$profiles[$index]
            $folder=$profile.Folder;if($profile.EmuFolder){$folder=$profile.EmuFolder}
            if($folder -notmatch '^[A-Z0-9]+$'){throw 'Invalid installed SD profile.'}
            if($Progress){$null=& $Progress 'Reading config files' $folder $index $profiles.Count 'systems'}
            if($CancellationCheck -and (& $CancellationCheck)){throw [OperationCanceledException]::new('SD setup cancelled.')}
            $relative='Emu/'+$folder+'/config.json'
            Add-ApplicationSdSnapshotFile $state $relative 1048576 -Config
            if(-not $state.Files.ContainsKey($relative)){continue}
            $file=$state.Files[$relative];$file.Folder=$folder
            # The original and its parents are already pinned. Validate the
            # captured bytes without reopening or rereading the SD card.
            # Invalid configs never receive authority for a replacement.
            $originalAssessment=$null
            try {
                $file.Extensions=[string[]]@(Get-OnionSetupExtensions $profile)
                $file.Expected=Get-OnionConfigPatch -Original $file.Bytes -Extensions $file.Extensions -OriginalAssessment ([ref]$originalAssessment)
                $file.OriginalValid=$true
            }
            catch [IO.InvalidDataException] {
                # A valid original can exceed the output cap only when enabling
                # more extensions. Keep and shrinking Off edits remain usable;
                # the oversized On edit still has no replacement authority.
                $limit=$_.Exception.Data['OptiMiyoo.SdConfigOutputLimit']
                $file.OriginalValid=($limit -is [bool] -and $limit)
                if($file.OriginalValid){$file.EnableLimitReason='Enabling these file types would exceed the 1 MiB config limit'}
                if($_.Exception.Data['OptiMiyoo.OnionFilterKeep'] -ceq 'Unfiltered'){$file.FilterReason=$_.Exception.Message}
                $file.Expected=$null
            }
            catch{$file.Expected=$null}
            # The checklist and unchanged receipts use this same frozen assessment.
            if($originalAssessment){
                $file.OriginalTypeState=$originalAssessment.State
                $file.OffWouldClearFilter=$originalAssessment.OffWouldClearFilter
            }
        }
        if($CancellationCheck -and (& $CancellationCheck)){throw [OperationCanceledException]::new('SD setup cancelled.')}
        if($Progress){$null=& $Progress 'Reading config files' 'Config files read and checked.' $profiles.Count $profiles.Count 'systems'}
        $handle=[pscustomobject]@{Id=([Guid]::NewGuid().ToString('N')+[Guid]::NewGuid().ToString('N'));StagedRoot=$state.StagedRoot}
        $state.Handle=$handle;$script:ApplicationSdStates[$handle.Id]=$state
        # Publish cleanup ownership before returning through a stoppable pipeline.
        if($null -ne $SessionOwner){$SessionOwner.Session=$handle}
        $registered=$true
        return $handle
    }catch{
        $startupFailure=$_
        throw
    }finally{
        # Engine Stop can interrupt registration or the return assignment.
        # A populated caller slot owns cleanup even before the flag is set.
        $callerReceived=($null -ne $SessionOwner -and $null -ne $state.Handle -and [object]::ReferenceEquals($SessionOwner.Session,$state.Handle))
        $cleanupFailures=New-Object 'Collections.Generic.List[object]'
        try {
            if(-not $registered -and -not $callerReceived){Close-ApplicationSdState $state}
        }catch{$cleanupFailures.Add($_)}
        finally{
            try{if($workLease){$workLease.Dispose()}}
            catch{
                $cleanupFailures.Add($_)
                # A standalone caller may lose the return value on a close error.
                if($registered -and -not $callerReceived){
                    try{Close-ApplicationSdState $state}
                    catch{$cleanupFailures.Add($_)}
                }
            }
        }
        if($cleanupFailures.Count){
            if($startupFailure){$startupFailure.Exception.Data['OptiMiyoo.SdCleanupFailures']=[string[]]@($cleanupFailures | ForEach-Object {$_.Exception.Message})}
            else{throw $cleanupFailures[0]}
        }
    }
}

function Get-ApplicationSdSelection {
    param([Parameter(Mandatory=$true)]$Session)
    $state=Get-ApplicationSdState $Session
    foreach($profile in @(Get-OnionSetupProfiles $script:ApplicationSdCodeRoot)) {
        $folder=$profile.Folder;if($profile.EmuFolder){$folder=$profile.EmuFolder}
        $relative='Emu/'+$folder+'/config.json';$status='Unavailable';$reason='No config found';$available=$false
        $onBlockReason='';$offBlockReason=''
        if($state.Files.ContainsKey($relative)) {
            $file=$state.Files[$relative];$reason='Invalid config'
            if($file.FilterReason -and -not $file.OriginalValid) {
                $status='Unfiltered';$reason=$file.FilterReason
            } elseif($file.OriginalValid) {
                $status=$file.OriginalTypeState
                $available=$true;$reason=''
                if($file.EnableLimitReason){$onBlockReason='On would exceed 1 MiB'}
                if($file.OffWouldClearFilter){$offBlockReason='Off would clear the filter'}
            }
        } elseif($state.UnavailableConfigs.ContainsKey($relative)) {
            $reason=$state.UnavailableConfigs[$relative].Reason
        }
        # Return display-only copies. Callers never receive bytes or leases.
        [pscustomobject]@{
            Id=[string]$profile.Folder;State=$status;OriginalState=$status;Available=$available;Intent='Keep';Reason=$reason
            OnBlockReason=$onBlockReason;OffBlockReason=$offBlockReason
        }
    }
}

function Set-ApplicationSdSelection {
    param([Parameter(Mandatory=$true)]$Session,[Parameter(Mandatory=$true)][object[]]$Items)
    $state=Get-ApplicationSdState $Session
    if($state.Completed -or $state.SelectionFinalized){throw 'SD selection has already been finalized.'}
    $profiles=@(Get-OnionSetupProfiles $script:ApplicationSdCodeRoot)
    # Startup already validated the pinned original bytes. Selection needs only
    # trusted IDs and availability, not the display-only extension state.
    $known=@(foreach($profile in $profiles) {
        $folder=$profile.Folder;if($profile.EmuFolder){$folder=$profile.EmuFolder}
        $relative='Emu/'+$folder+'/config.json'
        $available=$state.Files.ContainsKey($relative) -and $state.Files[$relative].OriginalValid
        [pscustomobject]@{Id=[string]$profile.Folder;Available=$available}
    })
    if($Items.Count -ne $known.Count){throw 'SD selection must include each installed system profile exactly once.'}
    # Checklist IDs and intents are protocol tokens, not linguistic text.
    $seen=[Collections.Hashtable]::new([StringComparer]::Ordinal);$expected=@{};$filterReasons=@{};$enable=New-Object 'Collections.Generic.List[string]';$disable=New-Object 'Collections.Generic.List[string]'
    foreach($item in $Items) {
        $id=[string]$item.Id;$match=@($known | Where-Object {[string]::Equals($_.Id,$id,[StringComparison]::Ordinal)})
        if($match.Count -ne 1 -or $seen.ContainsKey($id)){throw 'Unknown or duplicate SD selection.'}
        $seen[$id]=$true;$trusted=$match[0]
        if($item.Available -isnot [bool] -or $item.Available -ne $trusted.Available -or $item.Intent -isnot [string] -or (-not [string]::Equals($item.Intent,'Keep',[StringComparison]::Ordinal) -and -not [string]::Equals($item.Intent,'On',[StringComparison]::Ordinal) -and -not [string]::Equals($item.Intent,'Off',[StringComparison]::Ordinal))) {throw 'Invalid SD selection state.'}
        if(-not $trusted.Available -and $item.Intent -cne 'Keep'){throw 'Unavailable SD configs cannot be selected.'}
        $profile=@($profiles | Where-Object {[string]::Equals($_.Folder,$id,[StringComparison]::Ordinal)})[0]
        $folder=$profile.Folder;if($profile.EmuFolder){$folder=$profile.EmuFolder}
        $relative='Emu/'+$folder+'/config.json'
        if(-not $state.Files.ContainsKey($relative)){continue}
        $file=$state.Files[$relative];$patch=$null
        if($trusted.Available) {
            $extensions=@(Get-OnionSetupExtensions $profile)
            switch -CaseSensitive ($item.Intent) {
                'Keep' {$patch=$file.Bytes}
                # Startup already computed the exact On patch from the pinned bytes.
                'On' {
                    $patch=$file.Expected;$enable.Add($id)
                    if($file.EnableLimitReason){$filterReasons[$relative]=$file.EnableLimitReason}
                }
                'Off' {
                    try {
                        $patch=Get-OnionConfigPatch -Original $file.Bytes -Extensions @() -RemoveExtensions $extensions
                        $disable.Add($id)
                    } catch [IO.InvalidDataException] {
                        if($_.Exception.Data['OptiMiyoo.OnionFilterKeep'] -cne 'LastExtension'){throw}
                        $patch=$file.Bytes;$filterReasons[$relative]=$_.Exception.Message
                    }
                }
            }
        }
        $expected[$relative]=$patch
    }
    # Publish authority atomically only after the entire selection validates.
    foreach($relative in $expected.Keys){$state.Files[$relative].Expected=$expected[$relative]}
    foreach($relative in $filterReasons.Keys){$state.Files[$relative].FilterReason=$filterReasons[$relative]}
    $state.SelectionFinalized=$true
    return @{SelectionOnly=$true;EnableSystems=[string[]]$enable.ToArray();DisableSystems=[string[]]$disable.ToArray()}
}

function ConvertTo-ApplicationSdSelection {
    param([Parameter(Mandatory=$true)]$Session,[string[]]$EnableSystems=@(),[string[]]$DisableSystems=@())
    $items=@(Get-ApplicationSdSelection $Session);$seen=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($intent in 'On','Off') {
        $ids=$EnableSystems;if($intent -eq 'Off'){$ids=$DisableSystems}
        foreach($id in $ids) {
            $match=@($items | Where-Object {[string]::Equals($_.Id,$id,[StringComparison]::OrdinalIgnoreCase)})
            if($match.Count -ne 1 -or $seen.ContainsKey($id)){throw 'Unknown, duplicate or conflicting SD selection.'}
            $seen[$id]=$true
            if($match[0].State -cne 'Unfiltered'){$match[0].Intent=$intent}
        }
    }
    Set-ApplicationSdSelection -Session $Session -Items $items
}

function Invoke-ApplicationSdChecklist {
    param([Parameter(Mandatory=$true)]$SdSession,$ApplicationSession=$null)
    $items=@(Get-ApplicationSdSelection $SdSession);$message=''
    # Display is already owned by the parent; this session has no running worker.
    $controlC=$null
    try {
    if($Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected) {
        $controlC=[Console]::TreatControlCAsInput;[Console]::TreatControlCAsInput=$true
    }
    while($true) {
        $model=Get-OnionSetupChecklistModel -Items $items -Message $message
        $answer=Read-ApplicationConsoleChoice -Model $model -Session $ApplicationSession -EscapeValue ([string][char]27)
        $message=''
        if($answer -eq 'B' -or [string]::Equals($answer,([string][char]27),[StringComparison]::Ordinal)){return $null}
        if($answer -eq 'Q'){return [pscustomobject]@{Choice='Exit'}}
        if($answer -in '','A'){return (Set-ApplicationSdSelection -Session $SdSession -Items $items)}
        $number=0
        if(-not [int]::TryParse($answer,[ref]$number) -or $number -lt 1 -or $number -gt $items.Count+1){$message='Choose a number / A: Apply / B/Esc: Back / Q: Exit';continue}
        if($number -eq 1) {
            $targets=@($items | Where-Object {$_.Available})
            if(-not $targets.Count){$message='No valid installed configs are available to change.';continue}
        } else {
            $item=$items[$number-2]
            if(-not $item.Available){$message=$item.Id+': '+$item.Reason+'.';continue}
            $targets=@($item)
        }
        # A refused Off can leave every box checked. Toggle all can still
        # disable the other systems. If none can turn Off, let a second press
        # reset the request. A blocked On still counts toward the next toggle.
        $allChecked=($number -eq 1)
        $canDisable=$false
        $allRequestedOn=$true
        foreach($item in $targets){
            if($item.State -ne 'On'){$allChecked=$false}
            if(-not $item.OffBlockReason){$canDisable=$true}
            $requested=if($item.Intent -eq 'Keep'){$item.State}else{$item.Intent}
            if($requested -ne 'On'){$allRequestedOn=$false}
        }
        $next=if($allRequestedOn -or ($allChecked -and $canDisable)){'Off'}else{'On'}
        $blocked=0
        foreach($item in $targets){
            $item.Intent=$next
            $reason=if($next -eq 'On'){$item.OnBlockReason}else{$item.OffBlockReason}
            if($reason){
                $item.State=$item.OriginalState
                $blocked++
                $subject=if($blocked -gt 1){$blocked.ToString()+' systems'}else{$item.Id}
                $message=$subject+': '+$reason+'.'
            }else{
                $item.State=$next
            }
        }
    }
    } finally {if($null -ne $controlC){[Console]::TreatControlCAsInput=$controlC}}
}

function Test-ApplicationSdCancellation($ApplicationSession) {
    if(-not $ApplicationSession){return $false}
    if($ApplicationSession.Failure){throw $ApplicationSession.Failure}
    if($ApplicationSession.CancellationRequested){return $true}
    if(-not $ApplicationSession.Interactive){return $false}
    if(-not $ApplicationSession.HasExited -or -not $ApplicationSession.IsRelayPaused){throw 'SD publication requires the finished application relay to be paused.'}
    # The worker input thread has ended. Only the trusted parent consumes keys
    # here, at boundaries where no config backup, write or restoration is active.
    while([Console]::KeyAvailable){
        $key=[Console]::ReadKey($true)
        if([int]$key.KeyChar -eq 3 -or ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control))){
            $ApplicationSession.Stop()
            if($ApplicationSession.Failure){throw $ApplicationSession.Failure}
            return $true
        }
        if(($key.Modifiers -band ([ConsoleModifiers]::Control -bor [ConsoleModifiers]::Alt)) -ne 0){continue}
        $navigation=''
        if($key.Key -eq [ConsoleKey]::Escape){$navigation='Back'}
        elseif([char]::ToUpperInvariant($key.KeyChar) -eq 'Q'){$navigation='Exit'}
        elseif([char]::ToUpperInvariant($key.KeyChar) -eq 'B'){$navigation='Back'}
        if($navigation){
            $ApplicationSession.RequestNavigation($navigation)
            if($ApplicationSession.Failure){throw $ApplicationSession.Failure}
            return $true
        }
    }
    return $false
}

function Get-ApplicationSdFileTypeState([byte[]]$Bytes,[string[]]$Extensions) {
    # Reporting must not interrupt a verified write or its recovery path.
    if($null -eq $Bytes -or -not $Extensions.Count){return 'Unknown'}
    try{return (Get-OnionSetupExtensionState -Original $Bytes -Extensions $Extensions)}
    catch{return 'Unknown'}
}

# Fatal errors bypass the results page. Keep exact recovery paths visible
# there too, without suggesting an unverified backup or repeating the one
# already named in explicit restoration instructions.
function Get-ApplicationSdRecoverySummary($State,[int]$Changed,[string]$NamedBackup='') {
    $summary=' Completed config updates kept: '+$Changed+'.'
    foreach($backup in $State.UnverifiedBackups){
        $summary+=' Do not restore from incomplete or unverified backup: '+$backup.Path+'.'
    }
    foreach($backup in $State.VerifiedBackups){
        if(-not [StringComparer]::Ordinal.Equals($backup.Path,$NamedBackup)){
            $summary+=' Verified original config backup: '+$backup.Path+'.'
        }
    }
    return $summary
}

function New-ApplicationSdCleanupFailure($State,[int]$Changed,$Failures) {
    if(-not $State.VerifiedBackups.Count -and -not $State.UnverifiedBackups.Count){return $Failures[0]}
    $cause=$Failures[0].Exception
    $message='SD setup cleanup failed.'+(Get-ApplicationSdRecoverySummary $State $Changed)+' Cleanup error: '+$cause.Message
    $failure=[IO.IOException]::new($message,$cause)
    $failure.Data['OptiMiyoo.SdCleanupFailures']=[string[]]@($Failures | ForEach-Object {$_.Exception.Message})
    return $failure
}

function Complete-ApplicationSdSession {
    param([Parameter(Mandatory=$true)]$Session,[scriptblock]$Progress,$ApplicationSession=$null)
    $state=Get-ApplicationSdState $Session
    if($state.Completed){throw 'SD setup result has already been consumed.'}
    $state.Completed=$true
    $results=New-Object 'Collections.Generic.List[object]';$stagedLeases=New-Object 'Collections.Generic.List[object]'
    $changed=0;$failed=0;$skipped=0;$cancelled=$false;$backupSetLease=$null
    $primaryFailure=$null;$recoveryIncluded=$false;$cleanupFailures=New-Object 'Collections.Generic.List[object]'
    try {
        # Freeze and validate the entire selected snapshot before any original
        # write. Extra child files are never imported or executed.
        $checked=0
        foreach($file in $state.Files.Values) {
            if($Progress){$null=& $Progress 'Checking selected changes' $file.Relative $checked $state.Files.Count 'files'}
            if(Test-ApplicationSdCancellation $ApplicationSession){$cancelled=$true;break}
            $target=Join-Path $state.StagedRoot $file.Relative.Replace('/',[IO.Path]::DirectorySeparatorChar)
            $lease=[OptiMiyoo.OnionPathLease]::Open($target,$state.StagedRoot,$false,$false,$false);$stagedLeases.Add($lease)
            $bytes=Read-ApplicationSdBytes $lease.Stream 1048576
            if([OptiMiyoo.OnionPathLease]::SameBytes($bytes,$file.Bytes)){$checked++;continue}
            if($null -eq $file.Expected -or -not [OptiMiyoo.OnionPathLease]::SameBytes($bytes,$file.Expected)){throw 'SD sandbox proposed an unapproved config change; originals kept.'}
            $file.Changed=$true
            $checked++
        }
        if(-not $cancelled -and $Progress){$null=& $Progress 'Checking selected changes' 'All staged files verified.' $checked $state.Files.Count 'files'}
        $configs=@((@($state.Files.Values | Where-Object {$_.Config})+@($state.UnavailableConfigs.Values)) | Sort-Object Relative)
        for($index=0;-not $cancelled -and $index -lt $configs.Count;$index++) {
            $file=$configs[$index]
            if($Progress){$null=& $Progress 'Saving config changes' $file.Folder $index $configs.Count 'systems'}
            if(Test-ApplicationSdCancellation $ApplicationSession){$cancelled=$true;break}
            if($state.UnavailableConfigs.ContainsKey($file.Relative)){
                $skipped++;$results.Add([pscustomobject]@{System=$file.Folder;State='Kept';FileTypeState='Unknown';Failed=$false;Reason=$file.Reason});continue
            }
            if(-not $file.Changed){
                $before=$file.OriginalTypeState
                $reason=$file.FilterReason
                # With no explicit selection, setup tries enabling each installed config.
                if(-not $state.SelectionFinalized -and $file.EnableLimitReason){$reason=$file.EnableLimitReason}
                # A worker can skip a staged config it cannot read. Compare the
                # approved patch with the original before saying "Already on/off".
                if(-not $reason -and $null -ne $file.Expected -and -not [OptiMiyoo.OnionPathLease]::SameBytes($file.Expected,$file.Bytes)){
                    $reason=switch($before){
                        'On' {'Still on. Retry setup.'}
                        'Off' {'Still off. Retry setup.'}
                        'Partial' {'Still partly enabled. Retry setup.'}
                        default {'Change not applied. Retry setup.'}
                    }
                }
                $skipped++;$results.Add([pscustomobject]@{System=$file.Folder;State='Kept';FileTypeState=$before;Failed=$false;Reason=$reason});continue
            }
            $after=Get-ApplicationSdFileTypeState $file.Expected $file.Extensions
            # Reading a large config can take time. Honor a stop that arrived
            # during the read before starting this backup and write as a unit.
            if(Test-ApplicationSdCancellation $ApplicationSession){$cancelled=$true;break}
            $writeLease=$null;$backupLease=$null;$backupDirectoryLease=$null;$writeStarted=$false;$restored=$false;$writeFailure=$null
            $failureStep='Could not open config.json for writing.'
            try {
                $file.Lease.Dispose();$file.Lease=$null
                $writeLease=[OptiMiyoo.OnionPathLease]::Open($file.Path,$state.OriginalRoot,$false,$true,$false)
                $failureStep='Could not verify the original config before saving.'
                $current=Read-ApplicationSdBytes $writeLease.Stream 1048576
                if(-not [OptiMiyoo.OnionPathLease]::SameBytes($current,$file.Bytes)){throw 'Original SD config changed during setup.'}
                if(-not $state.BackupRoot){
                    $failureStep='Could not create the Backups folder.'
                    $backupSetLease=[OptiMiyoo.OnionPathLease]::CreateBackupSet($state.OriginalRoot)
                    $state.BackupRoot=$backupSetLease.DirectoryPath
                }
                $failureStep='Could not save an original config backup.'
                $backup=Join-Path (Join-Path $state.BackupRoot 'Emu') $file.Folder
                Assert-PlainOnionPath $backup $state.OriginalRoot
                $backupDirectoryLease=[OptiMiyoo.OnionPathLease]::CreateDirectory($backup,$state.OriginalRoot)
                $backupPath=Join-Path $backup 'config.json'
                $backupLease=[OptiMiyoo.OnionPathLease]::Open($backupPath,$state.OriginalRoot,$false,$true,$true)
                # Creating a filename is not proof of a recoverable backup. Keep
                # failed or partial writes explicitly excluded from recovery advice.
                $backupRecord=[pscustomobject]@{System=$file.Folder;Path=$backupPath};$state.UnverifiedBackups.Add($backupRecord)
                & $script:ApplicationSdModule {param($stream,$bytes)Write-OnionBytesVerified $stream $bytes 'SD backup'} $backupLease.Stream $file.Bytes
                [void]$state.UnverifiedBackups.Remove($backupRecord);$state.VerifiedBackups.Add($backupRecord)
                $failureStep='Could not save the selected change.'
                $writeStarted=$true
                & $script:ApplicationSdModule {param($stream,$bytes)Write-OnionBytesVerified $stream $bytes 'Updated config'} $writeLease.Stream $file.Expected
                $changed++;$results.Add([pscustomobject]@{System=$file.Folder;State='Updated';FileTypeState=$after;Failed=$false})
            }catch {
                $writeFailure=$_
                $failed++
                if($writeStarted -and $writeLease) {
                    try{& $script:ApplicationSdModule {param($stream,$bytes)Write-OnionBytesVerified $stream $bytes 'Restored config'} $writeLease.Stream $file.Bytes;$restored=$true}
                    catch{
                        $recovery='SD restoration failed; restore '+$file.Path+' from verified backup '+$backupPath+' before using this card.'
                        $recovery+=Get-ApplicationSdRecoverySummary $state $changed $backupPath
                        $recoveryIncluded=$true
                        throw $recovery
                    }
                }
                $result='Kept';if($restored){$result='Restored'}
                $cause=$writeFailure.Exception.GetBaseException()
                $detail=$cause.Message
                # Use system text for Windows I/O errors to avoid repeating paths.
                if($cause -is [ComponentModel.Win32Exception]){
                    $detail=[ComponentModel.Win32Exception]::new($cause.NativeErrorCode).Message
                }elseif(($cause.HResult -band -65536) -eq 0x80070000){
                    $detail=[ComponentModel.Win32Exception]::new($cause.HResult -band 65535).Message
                }
                $results.Add([pscustomobject]@{System=$file.Folder;State=$result;FileTypeState='Unknown';Failed=$true;Reason=($failureStep+' '+$detail)})
            }finally{
                # A buffered stream can fail again while closing after a real
                # write/restore error. Release every lease without replacing
                # the primary recovery advice with that secondary close error.
                foreach($resource in @($backupLease,$backupDirectoryLease,$writeLease)){
                    try{if($resource){$resource.Dispose()}}
                    catch{$cleanupFailures.Add($_)}
                }
            }
            if($cleanupFailures.Count){
                $recoveryIncluded=$true
                if($writeFailure){
                    # Closing a failed buffered backup may fail too. Preserve
                    # the write cause and the partial outcome the host must show.
                    $message='SD config update failed for '+$file.Path+'.'
                    if($restored){$message+=' Original settings were restored.'}
                    else{$message+=' This config was not updated.'}
                    $message+=Get-ApplicationSdRecoverySummary $state $changed
                    $message+=' Write error: '+$writeFailure.Exception.Message
                    throw [IO.IOException]::new($message,$writeFailure.Exception)
                }
                throw (New-ApplicationSdCleanupFailure $state $changed $cleanupFailures)
            }
        }
        if(-not $cancelled){$cancelled=Test-ApplicationSdCancellation $ApplicationSession}
        if(-not $cancelled -and $Progress){$null=& $Progress 'SD setup finished' ('Updated: {0}; skipped: {1}; failed: {2}.' -f $changed,$skipped,$failed) $configs.Count $configs.Count 'systems'}
        return [pscustomobject]@{Changed=$changed;Skipped=$skipped;Failed=$failed;Cancelled=$cancelled;BackupRoot=$state.BackupRoot;VerifiedBackups=$state.VerifiedBackups.ToArray();UnverifiedBackups=$state.UnverifiedBackups.ToArray();Results=$results.ToArray()}
    }catch{
        $primaryFailure=$_.Exception
        # A relay or input failure between saves, including the final stop
        # check, can bypass the result object after a backup was created.
        if(-not $recoveryIncluded -and ($state.VerifiedBackups.Count -or $state.UnverifiedBackups.Count)){
            $message=$primaryFailure.Message+(Get-ApplicationSdRecoverySummary $state $changed)
            $primaryFailure=[IO.IOException]::new($message,$primaryFailure)
            throw $primaryFailure
        }
        throw
    }finally{
        foreach($resource in @($stagedLeases.ToArray())+@($backupSetLease)){
            try{if($resource){$resource.Dispose()}}
            catch{$cleanupFailures.Add($_)}
        }
        if($cleanupFailures.Count){
            if($primaryFailure){
                $primaryFailure.Data['OptiMiyoo.SdCleanupFailures']=[string[]]@($cleanupFailures | ForEach-Object {$_.Exception.Message})
            }else{throw (New-ApplicationSdCleanupFailure $state $changed $cleanupFailures)}
        }
    }
}

function Close-ApplicationSdState($State) {
    $State.Closed=$true
    $failure=$null
    try{
        foreach($file in $State.Files.Values){
            if(-not $file.Lease){continue}
            try{$file.Lease.Dispose()}
            catch{if(-not $failure){$failure=$_}}
            finally{$file.Lease=$null}
        }
    }finally{
        try{if($State.RootLease){$State.RootLease.Dispose()}}
        catch{if(-not $failure){$failure=$_}}
        finally{
            $State.RootLease=$null
            if($State.Handle){$script:ApplicationSdStates.Remove($State.Handle.Id)}
        }
    }
    if($failure){throw $failure}
}

function Close-ApplicationSdSession {
    param([Parameter(Mandatory=$true)]$Session)
    Close-ApplicationSdState (Get-ApplicationSdState $Session)
}

function Get-ApplicationSdResultLines {
    param([Parameter(Mandatory=$true)]$Result)
    if($Result.Cancelled){'SD setup cancelled. Completed updates and backups were kept.'}
    else {'SD setup finished.'}
    'Updated: {0} | Skipped: {1} | Failed: {2}' -f $Result.Changed,$Result.Skipped,$Result.Failed
    if ($Result.Changed) {"Refresh Onion's game list."}
    elseif (-not $Result.Failed) {'No configs were changed.'}
    if ($Result.Failed) {'Some configs could not be updated.'}
    if ($Result.Results) {''}
    foreach ($item in $Result.Results) {
        $status=[string]$item.State
        if ($status -eq 'Kept') {$status='Unchanged'}
        if($item.Failed) {
            $status='Failed (no changes saved)'
            if($item.State -eq 'Restored'){$status='Failed (original settings restored)'}
        } elseif($item.State -eq 'Kept' -and $item.FileTypeState -cne 'Unknown' -and $item.Reason) {
            $status='Unchanged - '+$item.Reason
        } elseif($item.FileTypeState) {
            if($item.State -eq 'Updated') {
                switch($item.FileTypeState){'On'{$status='Enabled'}'Off'{$status='Disabled'}}
            } elseif($item.State -eq 'Kept') {
                switch($item.FileTypeState){
                    'On'{$status='Already on'}
                    'Off'{$status='Already off'}
                    'Partial'{$status='Unchanged (partly enabled)'}
                    'Unknown' {
                        $status='Unchanged (unverified)'
                        if(-not [string]::IsNullOrWhiteSpace($item.Reason)){$status+=' - '+$item.Reason}
                    }
                }
            }
        }
        ConvertTo-ApplicationPromptPath ($item.System+': '+$status)
        if($item.Failed -and -not [string]::IsNullOrWhiteSpace($item.Reason)){
            ConvertTo-ApplicationPromptPath ('  '+$item.Reason)
        }
    }
    if ($Result.VerifiedBackups) {
        ''
        'Verified original config backups:'
        foreach($backup in $Result.VerifiedBackups){ConvertTo-ApplicationPromptPath ($backup.System+': '+$backup.Path)}
    }
    if ($Result.UnverifiedBackups) {
        ''
        'Incomplete or unverified backups; do not restore:'
        foreach($backup in $Result.UnverifiedBackups){ConvertTo-ApplicationPromptPath ($backup.System+': '+$backup.Path)}
    }
}

function Get-ApplicationSdResultModel {
    param([Parameter(Mandatory=$true)]$Result,[int]$Page=0,[long]$Anchor=-1)
    Get-ApplicationResultModel -SourceLines @(Get-ApplicationSdResultLines $Result) -Title 'Onion SD setup / results' -Page $Page -Anchor $Anchor `
        -SectionHeadings @('Verified original config backups:','Incomplete or unverified backups; do not restore:')
}

function Read-ApplicationSdResult {
    param([Parameter(Mandatory=$true)]$Result,[switch]$NoAnimation,[switch]$NoColor,
          [ValidateSet('CRT','Smooth')][string]$DisplayEffect='CRT',[ValidateSet('Main','SD','Exit')][string]$Destination='Main')
    Read-ApplicationResult -Destination $Destination -Lines @(Get-ApplicationSdResultLines $Result) -Title 'Onion SD setup / results' `
        -SectionHeadings @('Verified original config backups:','Incomplete or unverified backups; do not restore:') `
        -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $DisplayEffect
}

function Show-ApplicationSdResult {
    param([Parameter(Mandatory=$true)]$Result,[switch]$NoPause,[switch]$NoAnimation,[switch]$NoColor,
          [ValidateSet('CRT','Smooth')][string]$DisplayEffect='CRT')
    if ($NoPause -or $Host.Name -ne 'ConsoleHost' -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Write-ApplicationResultText -Lines @(Get-ApplicationSdResultLines -Result $Result)
        return $true
    }
    Read-ApplicationSdResult -Result $Result -NoAnimation:$NoAnimation -NoColor:$NoColor -DisplayEffect $DisplayEffect
}

function Resolve-ApplicationSdInput([string]$Text,[switch]$Literal) {
    $choice=[pscustomobject]@{Path=$null;Error=$null}
    # Only surrounding ASCII spaces are prompt padding. Unicode whitespace can
    # be part of a real folder name and must not select a different sibling.
    # The interactive reader already removes prompt padding/quotes once. Its
    # literal result must retain any trailing space that was inside quotes.
    $candidate=$Text;if(-not $Literal){$candidate=$Text.Trim(' ').Trim('"')}
    if ([string]::IsNullOrWhiteSpace($candidate)) {
        $choice.Error='Enter your SD path, e.g. E:\ / B/Esc: Back / Q: Exit';return $choice
    }
    # IsPathRooted also accepts drive-relative B: and current-drive \folder.
    # The SD prompt must never resolve those against the app's working folder.
    $drive=($candidate -match '^[A-Za-z]:[\\/]')
    $unc=($candidate -match '^\\\\[^\\/]+[\\/][^\\/]+(?:[\\/]|$)')
    if ((-not $drive -and -not $unc) -or $candidate.StartsWith('\\?\') -or $candidate.StartsWith('\\.\') -or
        $candidate -match '[\x00-\x1f<>|"*?]' -or ($drive -and $candidate.Substring(2).Contains(':')) -or ($unc -and $candidate.Contains(':'))) {
        $choice.Error='Use a full SD path, e.g. E:\ / B/Esc: Back / Q: Exit';return $choice
    }
    try {Assert-ApplicationRootIdentity -Path $candidate;$choice.Path=[IO.Path]::GetFullPath($candidate)}
    catch {$choice.Error='Check the SD path / B/Esc: Back / Q: Exit'}
    # A final separator can hide whitespace loss until the folder is reopened
    # without it. If validation refused the path, diagnose the bare spelling
    # without ever returning that normalized path as a selection.
    $bare=$candidate.TrimEnd('\','/')
    $trailingWhitespace=[regex]::Match($bare,'\s+$').Value
    if($trailingWhitespace){
        if($choice.Path){$endingCheck=$choice.Path.TrimEnd('\','/')}
        else{try{$endingCheck=[IO.Path]::GetFullPath($bare)}catch{return $choice}}
        if(-not $endingCheck.EndsWith($trailingWhitespace,[StringComparison]::Ordinal)){
            $choice.Path=$null
            $choice.Error='Windows cannot preserve this path ending. Use another path / B/Esc: Back / Q: Exit'
        }
    }
    return $choice
}

function Get-ApplicationSdPlainPathLine([string]$Text,[int]$Columns,[int]$PreviousWidth=0) {
    $limit=[Math]::Max(0,$Columns-1)
    $prefix='INPUT > '
    $prefix=$prefix.Substring(0,[Math]::Min($prefix.Length,$limit))
    $visibleText=ConvertTo-SafeExternalLine $Text
    $viewport=Get-InputViewport $visibleText $visibleText.Length ($limit-$prefix.Length)
    $width=$prefix.Length+$viewport.Caret
    $erase=[Math]::Max(0,[Math]::Min($limit,$PreviousWidth)-$width)
    return [pscustomobject]@{
        Text=$prefix+$viewport.Text+(' '*$erase)+([string][char]8*$erase)
        Width=$width
    }
}

function Read-ApplicationSdConsolePath {
    param([string]$InitialText='', [string]$ErrorMessage='', $Session=$null)
    if($Host.Name -ne 'ConsoleHost' -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected){throw 'SD selection requires the parent console.'}
    $title='Onion SD setup';$prompt='SD drive or folder (e.g. E:\) / B/Esc: Back / Q: Exit'
    $promptColor='249;202;226'
    if ($ErrorMessage) {$prompt=$ErrorMessage;$promptColor='255;190;96'}
    $rows=@(Get-OnionSetupPathRows);$text=$InitialText;$dirty=$true
    [void](Update-DisplaySize)
    $layout=Get-MenuLayout -Rows $rows -Prompt $prompt
    $sparseIdle=(-not $NoAnimation -and $script:UiVT)
    $idleWatch=$null;$script:UiIdlePoseOverride=$null
    Reset-MioSparseCrt
    if($sparseIdle){Reset-MioIdleInput;$idleWatch=[Diagnostics.Stopwatch]::StartNew()}
    $plainLine=$null
    if(-not $script:UiVT){
        $plainLine=Get-ApplicationSdPlainPathLine $text ([Console]::WindowWidth)
        [Console]::WriteLine($title)
        foreach($line in @(Get-PlainMenuRows $rows -Prompt $prompt)){[Console]::WriteLine($line)}
        [Console]::Write($plainLine.Text)
    }
    try {while($true) {
        if(Update-DisplaySize -Throttled){$layout=Get-MenuLayout -Rows $rows -Prompt $prompt;$dirty=$true}
        $bunnyVisible=($script:UiVT -and $layout.Fits -and $layout.ShowMio)
        if($sparseIdle) {
            $pose=Get-MioIdlePose $idleWatch.Elapsed.TotalMilliseconds ($text.Length -gt 0 -or -not $bunnyVisible)
            if($pose -cne $script:UiIdlePoseOverride){$script:UiIdlePoseOverride=$pose;$dirty=$true}
        }
        if(Update-MioSparseCrt $script:UiEffectClock.Elapsed.TotalMilliseconds ($text.Length -gt 0) $bunnyVisible){$dirty=$true}
        if($script:UiVT -and $dirty){
            # Escape only the displayed copy; edits and path resolution use the
            # original characters, including valid Unicode filename controls.
            $visibleText=ConvertTo-SafeExternalLine $text
            Draw-MenuPanel $title $rows $prompt $visibleText $visibleText.Length 'wait' -PromptColor $promptColor;$dirty=$false
        }
        if([Console]::KeyAvailable) {
            $key=[Console]::ReadKey($true)
            if([int]$key.KeyChar -eq 3 -or ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control))) {
                if($Session){$Session.Stop()}
                throw [OperationCanceledException]::new('Application cancelled.')
            }
            if($sparseIdle){$idleWatch.Restart();Reset-MioIdleInput;$script:UiIdlePoseOverride='idle';$dirty=$true}
            if($key.Key -eq [ConsoleKey]::Escape){return $null}
            if($script:UiVT -and $key.Key -eq [ConsoleKey]::Enter -and (Update-DisplaySize)){
                $layout=Get-MenuLayout -Rows $rows -Prompt $prompt;$dirty=$true;continue
            }
            if($script:UiVT -and -not $layout.Fits){
                $command=[char]::ToUpperInvariant($key.KeyChar)
                if($command -eq 'Q' -or $command -eq 'B'){return [string]$command}
                continue
            }
            if($key.Key -eq [ConsoleKey]::Enter){
                $selected=$text.Trim(' ').Trim('"')
                return $selected
            }
            if($key.Key -eq [ConsoleKey]::Backspace){if($text.Length){$text=$text.Substring(0,(Get-InputCaretOffset $text $text.Length -1))}}
            elseif($key.KeyChar -ne [char]0 -and $text.Length -lt 32767){$text+=[string]$key.KeyChar}
            $dirty=$true
            if(-not $script:UiVT){
                $plainLine=Get-ApplicationSdPlainPathLine $text ([Console]::WindowWidth) $plainLine.Width
                [Console]::Write("`r"+$plainLine.Text)
            }
        }else{Wait-DisplayFrame 30}
    }} finally {
        if($plainLine){try {[Console]::WriteLine()} catch {}}
        $script:UiIdlePoseOverride=$null;Reset-MioSparseCrt;if($idleWatch){$idleWatch.Stop()}
    }
}

function Invoke-ApplicationSdFolderPrompt {
    param([Parameter(Mandatory=$true)]$Session,[switch]$NoAnimation,[switch]$NoColor,
          [ValidateSet('CRT','Smooth')][string]$DisplayEffect='CRT',[switch]$OwnConsole,[string]$InitialText='')
    $paused=$false;$display=$false;$selected=$null;$previousEffect=$script:DisplayEffect
    try {
        if($OwnConsole){
            if($Session.Failure){throw $Session.Failure}
            if($Session.CancellationRequested){throw [OperationCanceledException]::new('Application cancelled.')}
            if(-not $Session.CanPromptBeforeStart -and -not $Session.HasExited -and -not $Session.IsRelayPaused){throw 'SD selection requires the parent to own the console.'}
        }else{
            [void]$Session.PauseRelay();if(-not $Session.IsRelayPaused){throw 'The application relay did not surrender the parent console.'};$paused=$true
        }
        $script:DisplayEffect=$DisplayEffect
        Initialize-Display;$display=$true;$text=$InitialText;$message=''
        while ($true) {
            $selected=Read-ApplicationSdConsolePath -InitialText $text -ErrorMessage $message -Session $Session
            if ($null -eq $selected) {break}
            if([string]::Equals($selected,'B',[StringComparison]::OrdinalIgnoreCase)){$selected=$null;break}
            if([string]::Equals($selected,'Q',[StringComparison]::OrdinalIgnoreCase)){$selected=[pscustomobject]@{Choice='Exit'};break}
            $choice=Resolve-ApplicationSdInput $selected -Literal
            $text=$selected
            # Keep spaces inside pasted quotes literal on retry. Another Enter
            # must not turn a rejected value into a path or a B/Q command.
            if($selected.StartsWith(' ',[StringComparison]::Ordinal) -or $selected.EndsWith(' ',[StringComparison]::Ordinal)){$text='"'+$selected+'"'}
            if ($choice.Error) {$message=$choice.Error;continue}
            if (-not [IO.Directory]::Exists($choice.Path)) {
                $message='Folder not found. Check your SD path / B/Esc: Back / Q: Exit';continue
            }
            if (-not [IO.Directory]::Exists((Join-Path $choice.Path 'Emu'))) {
                $message='No Emu folder here. Choose your SD root / B/Esc: Back / Q: Exit';continue
            }
            $selected=$choice.Path;break
        }
    }finally {
        try{if($display){Restore-Display}}
        finally{$script:DisplayEffect=$previousEffect;if($paused -and -not $Session.CancellationRequested){if($Session.HasExited){throw 'The isolated application exited during SD selection.'};[void]$Session.ResumeRelay()}}
    }
    return $selected
}
