#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Root,
    [string]$System,
    [ValidateSet('Auto','Zip','Loose','Folders')][string]$Storage='Zip',
    [ValidateSet('Auto','Zip','Loose','Folders')][string]$SingleStorage='Auto',
    [ValidateSet('Keep','Remove')][string]$SourcePolicy='Keep',
    [ValidateSet('Ask','Overwrite','Skip')][string]$Existing='Ask',
    [string]$OnionRoot,
    [switch]$PrepareOnion,
    [switch]$NoPause,
    [switch]$NoAnimation,
    [switch]$NoColor,
    [ValidateSet('CRT','Smooth')][string]$DisplayEffect='CRT',
    [switch]$Preview,
    [ValidateSet('Tour','C64','ZX','Playlists','Results','Bunny','Setup')][string]$PreviewSection='Tour',
    [switch]$ZXConvert,
    [switch]$C64Convert,
    [ValidatePattern('^(Main|C64|ZX|SD|Storage:[A-Za-z0-9]+)$')][string]$StartPage='Main'
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../runtime/application_entry.ps1')
if (-not (Test-ApplicationWorker)) {
    exit (Enter-ApplicationHost -ApplicationRoot (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) -Entry Playlist -Arguments $PSBoundParameters)
}
$script:AppVersion=if ($optiInstalledVersion) {$optiInstalledVersion}else{'0.9.0'}
$ScriptDir=Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
. (Join-Path $ScriptDir 'shared/source_policy.ps1')
. (Join-Path $ScriptDir 'shared/archive_limits.ps1')
. (Join-Path $ScriptDir 'shared/zip_integrity.ps1')
. (Join-Path $ScriptDir 'shared/archive_sandbox.ps1')
. (Join-Path $ScriptDir 'shared/overwrite_prompt.ps1')
. (Join-Path $ScriptDir 'onion/core_support.ps1')
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Format-Duration([double]$Seconds) {
    if ($Seconds -lt 0 -or [double]::IsInfinity($Seconds) -or [double]::IsNaN($Seconds)) { return 'calculating...' }
    $span = [TimeSpan]::FromSeconds([Math]::Floor($Seconds))
    return ('{0:00}:{1:00}:{2:00}' -f [Math]::Floor($span.TotalHours), $span.Minutes, $span.Seconds)
}

function Confirm-Overwrite {
    if ($script:ExistingPolicy -eq 'Overwrite') { return $true }
    if ($script:ExistingPolicy -eq 'Skip') { return $false }
    foreach ($id in 2, 1, 0) { Write-Progress -Id $id -Activity 'Waiting for overwrite choice' -Completed }
    do {
        $choice=ConvertFrom-OverwriteAnswer (Read-ApplicationOverwriteChoice)
        switch ($choice) {
            'Overwrite' { return $true }
            'Skip' { return $false }
            'OverwriteAll' { $script:ExistingPolicy = 'Overwrite'; return $true }
            'SkipAll' { $script:ExistingPolicy = 'Skip'; return $false }
        }
    } while ($true)
}

function Move-OutputPath([string]$Source, [string]$Destination, [bool]$Folder) {
    if ($Folder) { [IO.Directory]::Move($Source, $Destination) }
    else { [IO.File]::Move($Source, $Destination) }
}

function Get-NaturalDiskKey([string]$Name,[switch]$CaseFolded) {
    # Compare digit count before value without converting a run to a number.
    if(-not $CaseFolded){$Name=$Name.ToLowerInvariant()}
    $match=[regex]::Match($Name,'\d+')
    if(-not $match.Success){return $Name}
    $key=[Text.StringBuilder]::new($Name.Length)
    $position=0
    while($match.Success){
        [void]$key.Append($Name,$position,$match.Index-$position)
        $digits=$match.Value
        if($digits -match '[^0-9]'){
            $normalized=$digits.ToCharArray()
            for($i=0;$i -lt $normalized.Length;$i++){
                $normalized[$i]=[char](48+[Globalization.CharUnicodeInfo]::GetDecimalDigitValue($normalized[$i]))
            }
            $digits=[string]::new($normalized)
        }
        $digits=$digits.TrimStart('0');if(-not $digits){$digits='0'}
        [void]$key.Append($digits.Length.ToString('D10',[Globalization.CultureInfo]::InvariantCulture)).Append($digits)
        $position=$match.Index+$match.Length
        $match=$match.NextMatch()
    }
    return $key.Append($Name,$position,$Name.Length-$position).ToString()
}

function Assert-PlainOutputParents([string]$Path, [string]$Root) {
    if ($ExecutionContext.InvokeCommand.GetCommand('Get-ApplicationValidationRoot',[Management.Automation.CommandTypes]::All)) {
        $Root=Get-ApplicationValidationRoot $Path $Root
    }
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $parent = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path))
    while ($parent -and $parent.Length -ge $rootFull.Length) {
        # Recheck each parent on every walk. Allow plain directories and missing parents.
        $attributes = $null
        try { $attributes = [IO.File]::GetAttributes($parent) }
        catch [IO.FileNotFoundException] {} catch [IO.DirectoryNotFoundException] {}
        if ($null -ne $attributes -and (-not ($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw "Output parent is a link or not a directory: $parent"
        }
        if ($parent.Equals($rootFull, [StringComparison]::OrdinalIgnoreCase)) { break }
        $parent = [IO.Path]::GetDirectoryName($parent)
    }
}

function Install-PlaylistSet([object[]]$Items, [bool]$Overwrite, [object[]]$Retired=@(), [scriptblock]$ValidateBackup=$null, [scriptblock]$ValidatePublication=$null, [Collections.Generic.List[IDisposable]]$PublicationLocks=$null) {
    # A playlist and its disk data are one replacement. Roll back both if either
    # install fails; never leave a new playlist pointing at missing/old data.
    $backups = New-Object 'System.Collections.Generic.List[object]'
    $retainedBackups = New-Object 'System.Collections.Generic.List[string]'
    $installed = New-Object 'System.Collections.Generic.List[object]'
    $locks = New-Object 'System.Collections.Generic.List[System.IDisposable]'
    if($null -ne $PublicationLocks){
        if($PublicationLocks.Count -ne 0){throw 'Publication requires an empty caller-owned output lease collection.'}
        $locks=$PublicationLocks
    }
    $locksTransferred=$false
    $targets = New-Object 'System.Collections.Generic.List[object]'
    $replaceTargets = New-Object 'System.Collections.Generic.List[object]'
    foreach ($item in $Items) { $targets.Add($item) }
    foreach ($item in $Retired) { $targets.Add($item) }
    $directoryLocks=New-Object 'System.Collections.Generic.List[System.IDisposable]'
    try {
        try {
            $parents=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            foreach ($item in $targets) {[void]$parents.Add([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($item.Destination)))}
            foreach ($item in $Items) {[void]$parents.Add([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($item.Staged)))}
            foreach ($parent in $parents) {
                # Missing retired outputs have no directory to change. Pin the nearest
                # existing ancestor so it cannot be redirected during the transaction.
                $parentAnchor=$parent
                while (-not (Test-Path -LiteralPath $parentAnchor)) {$parentAnchor=[IO.Path]::GetDirectoryName($parentAnchor)}
                $directoryLocks.Add((Open-SourcePolicyDirectoryLease $parentAnchor))
            }
            # Validate every existing path before moving anything.
            foreach ($item in $targets) {
                if (Test-Path -LiteralPath $item.Destination) {
                    if (-not $Overwrite) { throw 'An output appeared during processing. Original kept; rerun to choose overwrite.' }
                    $old = Get-Item -LiteralPath $item.Destination -Force
                    if ([bool]$old.PSIsContainer -ne [bool]$item.Folder) { throw "Output has the wrong type: $($item.Destination)" }
                    if ($old.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Output is a link: $($item.Destination)" }
                    $replaceTargets.Add($item)
                }
            }
            # Only retire paths that were present and validated above. A newly
            # appearing retired output belongs to someone else until checked.
            foreach ($item in $replaceTargets) {
                if (Test-Path -LiteralPath $item.Destination) {
                    # Keep the temporary name short enough for valid deep output paths.
                    $backup = Join-Path ([IO.Path]::GetDirectoryName($item.Destination)) ('.m3u_' + [Guid]::NewGuid().ToString('N').Substring(0,12) + '.backup')
                    $alternate=Move-SourcePolicyPublicationPath $item.Destination $backup ([bool]$item.Folder)
                    $captured=[pscustomobject]@{ Path = $item.Destination; Backup = $backup; Folder = [bool]$item.Folder; AlternatePath=$alternate; Guard=$null }
                    $backups.Add($captured)
                    if($ValidateBackup){$captured.Guard=& $ValidateBackup $captured.Path $captured.Backup $captured.Folder;if($null -eq $captured.Guard){throw 'Previous output verification did not return a guard.'}}
                    Write-Log ('BACKUP: {0} -> {1}' -f $item.Destination, $backup)
                }
            }
            if($ValidatePublication -and $backups.Count){
                # Only paths actually captured by this transaction are checked.
                # They are temporarily absent, but still need ownership protection.
                $capturedTargets=@($backups | ForEach-Object {[pscustomobject]@{Destination=$_.Path;Folder=$_.Folder;AlternatePath=$_.AlternatePath}})
                $capturedBackups=@($backups | ForEach-Object {[pscustomobject]@{Destination=$_.Backup;Folder=$_.Folder}})
                & $ValidatePublication $capturedTargets $capturedBackups | Out-Null
            }
            foreach ($item in $Items) {
                Move-OutputPath $item.Staged $item.Destination ([bool]$item.Folder)
                $installed.Add($item)
                if ($item.Folder) {
                    # Verify through retained member/ancestor leases, including
                    # exact names after acquisition. Keep them through backup
                    # removal and the caller's commit handoff, like file outputs.
                    Open-SourcePolicyOutputs @($item) -ForPublication -PublicationLocks $locks
                }
                if (-not $item.Folder) {
                    $lock = [IO.File]::Open($item.Destination, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
                    $locks.Add($lock)
                    $hash=Get-StreamHash $lock ([IO.Path]::GetFileName($item.Destination))
                    if ($hash -ne $item.Hash) { throw "Installed file did not match verified output: $($item.Destination)" }
                }
            }
        } catch {
            $message = $_.Exception.Message
            foreach ($lock in $locks) { $lock.Dispose() }
            $locks.Clear()
            foreach($backup in $backups){if($backup.Guard){$backup.Guard.Dispose();$backup.Guard=$null}}
            for ($i = $installed.Count - 1; $i -ge 0; $i--) {
                $item = $installed[$i]
                # A failed verification may mean another program replaced the
                # installed path. Retain anything moved back; cleanup must not
                # delete unverified data merely because it now has a temp name.
                $item | Add-Member -NotePropertyName PreserveStaging -NotePropertyValue $true -Force
                try {
                    Move-OutputPath $item.Destination $item.Staged ([bool]$item.Folder)
                    $message += " New output moved back to: $($item.Staged)."
                }
                catch { $message += " Could not move back new output: $($item.Destination)." }
            }
            for ($i = $backups.Count - 1; $i -ge 0; $i--) {
                $item = $backups[$i]
                try { Move-OutputPath $item.Backup $item.Path ([bool]$item.Folder) }
                catch { $message += " Could not restore previous output from: $($item.Backup)." }
            }
            throw $message
        }
        foreach ($item in $backups) {
            try {if($item.Guard){$item.Guard.Remove()}else{Remove-SourcePolicyOwnedPath $item.Backup ([IO.Path]::GetDirectoryName($item.Backup))}}
            catch {
                $retainedBackups.Add([string]$item.Backup)
                Write-Log ('Previous output backup could not be removed: ' + $item.Backup)
                Write-Notice 'WARNING' ('Could not remove previous output backup: ' + $item.Backup)
            }
        }
        $commitResult=[pscustomobject]@{ Locks = $locks; Replaced = ($backups.Count -gt 0); RetainedBackups = $retainedBackups.ToArray() }
        $locksTransferred=$true
        return $commitResult
    } finally {
        # Engine Stop bypasses catch. Production callers own this list before
        # invocation, so a Stop during the return cannot strand its leases.
        if(-not $locksTransferred){foreach($lock in $locks){$lock.Dispose()}}
        foreach($backup in $backups){if($backup.Guard){$backup.Guard.Dispose()}}
        foreach ($directoryLock in $directoryLocks) {$directoryLock.Dispose()}
    }
}



function Write-Log([string]$Message) {
    $Message=ConvertTo-SafeExternalText $Message
    if ($script:Log) {
        try { $script:Log.WriteLine(('[{0:HH:mm:ss}] {1}' -f (Get-Date), $Message)) }
        catch {
            $script:ReportProblem=$true
            try {$script:Log.Dispose()} catch {}; $script:Log=$null
            Write-Notice 'WARNING' 'Could not write the temporary log. Processing will continue; review the final results.'
        }
    }
}
function Assert-RelativeName([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name.StartsWith('/',[StringComparison]::Ordinal) -or $Name.Contains('\')) { throw "Unsupported relative path: $Name" }
    foreach ($part in $Name.Split('/')) {
        if ($part -eq '' -or $part -eq '.' -or $part -eq '..' -or $part -match '[<>:"|?*\x00-\x1f]' -or $part.EndsWith('.',[StringComparison]::Ordinal) -or $part.EndsWith(' ',[StringComparison]::Ordinal) -or $part -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') {
            throw "Unsafe or Windows-incompatible path: $Name"
        }
    }
}
function Assert-PlaylistName([string]$Name) {
    Assert-RelativeName $Name
    if ($Name.Contains('#') -or $Name.Contains('|') -or $Name.Contains(';')) { throw "Playlist name contains #, | or semicolon: $Name. Rename the file or ZIP member." }
}
function Get-SourceFiles([string]$Directory,[scriptblock]$CancellationCheck=$null) {
    $pending=[System.Collections.Generic.Stack[string]]::new()
    Initialize-SourcePolicyNative
    $pending.Push($Directory); [long]$found=0
    while ($pending.Count -gt 0) {
        if($CancellationCheck){& $CancellationCheck}
        $dir=$pending.Pop()
        Show-PreparationProgress 'Scanning SRC' $dir $found -1 'files'
        $entries=Get-OrderedSourceEntries $dir $CancellationCheck
        $inspected=0
        foreach ($item in $entries) {
            if($CancellationCheck -and $inspected++ % 128 -eq 0){& $CancellationCheck}
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                Write-Event 'WARNING' ('IGNORED LINK: '+$item.FullName)
                continue
            }
            if ($item.Attributes -band [IO.FileAttributes]::Directory) { $pending.Push($item.FullName) }
            else { $found++; Show-PreparationProgress 'Scanning SRC' $item.Name $found -1 'files'; $item }
        }
    }
}
function Get-StreamHash([IO.Stream]$Stream,[string]$Name='Disk data') {
    [long]$total=0; [long]$length=$Stream.Length-$Stream.Position
    $buffer=[byte[]]::new([Math]::Max(1L,[Math]::Min(1048576L,$length)))
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        Show-Stage 'Verifying SHA-256' $Name 0
        while (($n=$Stream.Read($buffer,0,$buffer.Length)) -gt 0) {
            [void]$sha.TransformBlock($buffer,0,$n,$buffer,0); $total+=$n
            if ($watch.ElapsedMilliseconds -ge 125) {
                Show-Stage 'Verifying SHA-256' ('{0} | {1:N1}/{2:N1} MiB' -f $Name,($total/1MB),($length/1MB)) (100*$total/[Math]::Max(1,$length))
                $watch.Restart()
            }
        }
        [void]$sha.TransformFinalBlock($buffer,0,0)
        if ($total -ne $length) {throw "Hash read was incomplete: $Name"}
        Show-Stage 'Verifying SHA-256' $Name 100
        return [BitConverter]::ToString($sha.Hash).Replace('-','')
    }
    finally { $sha.Dispose() }
}
function Get-VerifiedHash([string]$LiteralPath) {
    $stream=[IO.File]::Open($LiteralPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    $label=[IO.Path]::GetFileName($LiteralPath)
    if ($label.StartsWith('.m3u_')) {$label='New output for '+$script:UiGame}
    try {return [pscustomobject]@{Hash=(Get-StreamHash $stream $label)}}
    finally {$stream.Dispose()}
}
function Copy-Stream([IO.Stream]$InputStream,[IO.Stream]$OutputStream,[long]$Length,[string]$Name) {
    # Keep one byte of headroom for small files so an oversized first
    # read still fails before any of that chunk reaches the output.
    $capacity=if ($Length -ge 1MB) {1MB} else {[Math]::Max(0L,$Length)+1}
    $buffer=[byte[]]::new($capacity)
    [long]$total=0; $watch=[Diagnostics.Stopwatch]::StartNew()
    $action='Copying disk data'; if ($OutputStream -eq [IO.Stream]::Null) {$action='Reading archive contents'}
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        Write-Event 'FILE' ('{0} / {1:N2} MiB / {2}' -f $Name,($Length/1MB),$action)
        Show-Stage $action $Name 0
        while (($n=$InputStream.Read($buffer,0,$buffer.Length)) -gt 0) {
            if ($n -gt $Length-$total) {throw "Stream exceeds its declared size: $Name"}
            $OutputStream.Write($buffer,0,$n)
            [void]$sha.TransformBlock($buffer,0,$n,$buffer,0)
            $total+=$n
            if ($watch.ElapsedMilliseconds -ge 125) {
                Show-Stage $action ('{0} | {1:N1}/{2:N1} MiB' -f $Name,($total/1MB),($Length/1MB)) (100*$total/[Math]::Max(1,$Length))
                $watch.Restart()
            }
        }
        [void]$sha.TransformFinalBlock($buffer,0,0)
        if ($total -ne $Length) { throw "Incomplete stream: $Name" }
        Show-Stage $action $Name 100
        return [BitConverter]::ToString($sha.Hash).Replace('-','')
    } finally { $sha.Dispose() }
}
function Copy-FileVerified([string]$Source,[string]$Destination,[string]$Name) {
    $inputStream=$null; $outputStream=$null
    try {
        $inputStream=[IO.File]::Open($Source,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        if ($inputStream.Length -eq 0) { throw "Empty file: $Name" }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Destination))
        $outputStream=[IO.File]::Open($Destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $hash=Copy-Stream $inputStream $outputStream $inputStream.Length $Name
        $outputStream.Dispose(); $outputStream=$null
        if ((Get-VerifiedHash -LiteralPath $Destination).Hash -ne $hash) { throw "Copied file does not match source: $Name" }
        $inputStream.Position=0
        if ((Get-StreamHash $inputStream) -ne $hash) { throw "Source changed during copying: $Name" }
        Write-Event 'CHECK' ($Name+' / copy and source hashes match')
        return [pscustomobject]@{Hash=$hash; Length=$inputStream.Length}
    } finally {
        try {if ($outputStream) { $outputStream.Dispose() }}
        finally {if ($inputStream) { $inputStream.Dispose() }}
    }
}
function Get-ZipDisks([IO.Compression.ZipArchive]$Archive,[string]$ZipPath,[string]$System='',$MarkedCue=$null,[scriptblock]$CancellationCheck=$null) {
    Assert-ArchiveSandboxMemberBudget $Archive
    $extensions=[Collections.Generic.HashSet[string]]::new([string[]]@($script:DiskExtensions),[StringComparer]::OrdinalIgnoreCase)
    $seen=New-Object 'System.Collections.Generic.Dictionary[string,bool]' ([StringComparer]::OrdinalIgnoreCase)
    $disks=New-Object 'System.Collections.Generic.List[string]'
    $inspected=0
    foreach ($entry in $Archive.Entries) {
        if($CancellationCheck -and $inspected++ % 128 -eq 0){& $CancellationCheck}
        $directory=$entry.FullName.EndsWith('/',[StringComparison]::Ordinal)
        if ($directory -and $entry.Length -ne 0) {throw 'A ZIP directory entry contains data. Archive is malformed; source kept.'}
        $name=$entry.FullName.TrimEnd('/')
        Assert-RelativeName $name
        if ($seen.ContainsKey($name)) { throw "Duplicate ZIP path (including letter case): $name" }
        $seen.Add($name,$directory)
        if (-not $directory -and $extensions.Contains([IO.Path]::GetExtension($name))) {
            Assert-PlaylistName $name
            if ($entry.Length -eq 0) { throw "Empty media file: $name" }
            $disks.Add($name)
        }
    }
    $checkedParents=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $seen.get_Keys()) {
        $separator=$name.LastIndexOf([char]'/')
        if ($separator -lt 0 -or -not $checkedParents.Add($name.Substring(0,$separator))) {continue}
        $parts=$name.Split('/')
        for ($i=1; $i -lt $parts.Length; $i++) {
            $parent=($parts[0..($i-1)] -join '/')
            if ($seen.ContainsKey($parent) -and -not $seen[$parent]) {throw "ZIP path is both a file and a folder: $parent"}
        }
    }
    $tracks=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in @($disks | Where-Object {[IO.Path]::GetExtension($_) -eq '.cue'})) {
        if($CancellationCheck){& $CancellationCheck}
        $entry=$Archive.GetEntry($name)
        $text=if ($System -eq 'PS') {
            Read-PlayStationCueText $ZipPath $Archive $entry
        } elseif ($null -ne $MarkedCue) {
            $hasPreamble=$false
            Read-SandboxedZipText $ZipPath $Archive $entry 1MB -HasPreamble ([ref]$hasPreamble)
            if ($hasPreamble -and -not $MarkedCue.Value) {$MarkedCue.Value=$name}
        } else {Read-SandboxedZipText $ZipPath $Archive $entry 1MB}
        $lines=[regex]::Split($text,'\r\n|\r|\n')
        $parent=([string][IO.Path]::GetDirectoryName($name)).Replace('\','/')
        foreach ($track in @(Get-CueReferences @($lines) $name)) {
            # The bundled PS core discards directories from CUE FILE names.
            if ($System -eq 'PS' -and $track.Contains('/')) {
                throw ('PlayStation CUE FILE entries must use filenames without folders for PCSX ReARMed: '+$name+'. Put the CUE and its tracks in the same folder, then update the FILE entries before retrying.')
            }
            $relative=$track; if ($parent) {$relative=$parent+'/'+$track}
            $trackEntry=$Archive.GetEntry($relative)
            if ($null -eq $trackEntry -or $trackEntry.FullName.EndsWith('/',[StringComparison]::Ordinal)) {throw ('Missing CUE track or spelling/case mismatch: '+$relative)}
            if ($trackEntry.Length -eq 0) {throw ('Empty CUE track: '+$relative)}
            [void]$tracks.Add($relative)
        }
    }
    $disks=@($disks | Where-Object {-not $tracks.Contains($_)})
    $stems=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($disk in $disks) {
        if (-not $stems.Add([IO.Path]::ChangeExtension($disk,$null))) {throw "Multiple formats of the same game file in one ZIP: $disk. Keep one playable version."}
    }
    # The host can run in PowerShell 7 while its worker uses Windows PowerShell.
    # Compare natural keys ordinally so punctuation gets the same order in both.
    # Fold ASCII letters only because runtime Unicode case tables can differ.
    # Retain exact spelling as the last tie breaker. Member names cannot contain NUL.
    $ordered=New-Object 'System.Collections.Generic.SortedDictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($disk in $disks) {
        if ($disk -cmatch '[^\x00-\x7f]') {
            $folded=[regex]::Replace($disk,'[A-Z]',{param($letter) $letter.Value.ToLowerInvariant()})
        } else {$folded=$disk.ToLowerInvariant()}
        $key=(Get-NaturalDiskKey $folded -CaseFolded)+[char]0+$folded+[char]0+$disk
        $ordered.Add($key,$disk)
    }
    return @(Get-OrderedArchiveMedia @($ordered.Values) -ArchiveTitle ([IO.Path]::GetFileNameWithoutExtension($ZipPath)))
}
function Assert-ZipExtractionNames([IO.Compression.ZipArchive]$Archive) {
    Assert-ArchiveSandboxMemberBudget $Archive
    # Windows merges directory spellings such as Disks/ and disks/. A playlist
    # retaining both spellings would then fail on the case-sensitive handheld.
    # Include implicit parents, not just explicit ZIP directory entries.
    $directories=New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Archive.Entries) {
        $parent=$entry.FullName
        if ($parent.EndsWith('/',[StringComparison]::Ordinal)) {$parent=$parent.TrimEnd('/')}
        else {
            $separator=$parent.LastIndexOf([char]'/')
            if ($separator -lt 0) {continue}
            $parent=$parent.Substring(0,$separator)
        }
        # Reuse only an exact spelling: Windows can merge case variants even
        # when the handheld needs the selected folder to keep its original case.
        if ($directories.ContainsKey($parent) -and $directories[$parent].Equals($parent,[StringComparison]::Ordinal)) {continue}
        $parts=$parent.Split('/')
        for ($i=1; $i -le $parts.Length; $i++) {
            $name=$parts[0..($i-1)] -join '/'
            if ($directories.ContainsKey($name)) {
                if (-not $directories[$name].Equals($name,[StringComparison]::Ordinal)) {
                    throw "ZIP folders differ only by letter case: $($directories[$name]) / $name. Use identical folder spelling before extracting on Windows. Original kept."
                }
            } else {$directories.Add($name,$name)}
        }
    }
}
function Read-ZipContents([IO.Compression.ZipArchive]$Archive,[string]$Destination,[string]$ZipPath) {
    if($Destination) {Assert-ZipExtractionNames $Archive}
    Show-Stage 'Checking ZIP contents in sandbox' ([IO.Path]::GetFileName($ZipPath))
    $operation='Hash';if($Destination){$operation='Extract'}
    $manifest=Invoke-ArchiveSandbox -ZipPath $ZipPath -Archive $Archive -Profile Media -Operation $operation -Destination $Destination -Progress {param($index,$count,$done,$length) Show-Stage 'Checking ZIP contents in sandbox' ('Entry {0}/{1}' -f ($index+1),$count) (100*$done/[Math]::Max(1,$length))}
    Show-Stage 'Checking ZIP contents' 'Sandbox verification complete'
    return $manifest
}

function Assert-FolderManifest([string]$Directory,[hashtable]$Manifest) {
    $root=Get-Item -LiteralPath $Directory -Force -ErrorAction Stop
    if(-not $root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Output folder was replaced or linked.'}
    $prefix=[IO.Path]::GetFullPath($Directory).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $actualNames=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $pending=New-Object 'Collections.Generic.Stack[string]';$pending.Push($Directory)
    while($pending.Count -gt 0){
        foreach($entry in @(Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop)){
            if($entry.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Output folder contains a link.'}
            if($entry.PSIsContainer){$pending.Push($entry.FullName);continue}
            $full=[IO.Path]::GetFullPath($entry.FullName)
            if(-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or -not $actualNames.Add($full.Substring($prefix.Length).Replace('\','/'))){throw 'Output folder file names do not match source.'}
        }
    }
    if ($actualNames.Count -ne $Manifest.get_Count()) { throw 'Output folder file count does not match source.' }
    foreach ($name in $Manifest.get_Keys()) {
        if(-not $actualNames.Contains($name.Replace('\','/'))){throw 'Output folder file names do not match source.'}
        $path=Join-Path $Directory $name.Replace('/',[IO.Path]::DirectorySeparatorChar)
        $item=Get-Item -LiteralPath $path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint -or $item.Length -ne $Manifest[$name].Length -or (Get-VerifiedHash -LiteralPath $path).Hash -ne $Manifest[$name].Hash) {
            throw "Output folder content mismatch: $name"
        }
    }
}
function Get-PlaylistLines([string[]]$DiskNames,[string]$RelativeStem,[bool]$ZipMode,[bool]$LooseFiles=$false) {
    Assert-PlaylistName $RelativeStem
    $parent=([string][IO.Path]::GetDirectoryName($RelativeStem.Replace('/',[IO.Path]::DirectorySeparatorChar))).Replace('\','/')
    $depth=0; if ($parent) {$depth=@($parent -split '/').Count}
    $media=('../'*$depth)+'.hidden/'+$RelativeStem
    if ($LooseFiles) {$media=('../'*$depth)+'.hidden/';if($parent){$media+=$parent+'/'}}
    elseif ($ZipMode) {$media+='.zip#'} else {$media+='/'}
    foreach ($name in $DiskNames) {
        Assert-PlaylistName $name
        $line=$media+$name
        if ([Text.Encoding]::UTF8.GetByteCount($line) -gt 1000) {throw "Playlist path is too long: $name"}
        $line
    }
}
function Get-GeneratedPlaylistText([string[]]$Lines) {
    # Include the final LF: generated output must remain readable by the
    # existing-playlist ownership and source-dependency descriptor guards.
    $text=($Lines -join "`n")+"`n"
    if ([Text.Encoding]::UTF8.GetByteCount($text) -gt 1MB) {throw 'Generated playlist exceeds the supported 1 MiB text limit. Split this set into smaller playlists.'}
    if ([regex]::Split($text,'\r\n|\r|\n').Count -gt 16384) {throw 'Generated playlist exceeds the supported 16,384-line limit. Split this set into smaller playlists.'}
    return $text
}
function New-Playlist([string[]]$DiskNames,[string]$RelativeStem,[string]$Destination,[bool]$ZipMode,[bool]$LooseFiles=$false,[string[]]$OutputLines=$null) {
    $lines=@($OutputLines)
    if ($null -eq $OutputLines) {$lines=@(Get-PlaylistLines $DiskNames $RelativeStem $ZipMode $LooseFiles)}
    if ($lines.Count -lt 2) {throw 'A playlist requires at least two playable media files.'}
    if ($lines.Count -ne $DiskNames.Count) {throw 'Playlist paths do not match the planned media count.'}
    $text=Get-GeneratedPlaylistText $lines
    [IO.File]::WriteAllText($Destination,$text,(New-Object Text.UTF8Encoding($false)))
    Write-Log ('PLAYLIST ORDER: '+($DiskNames -join ' -> '))
    Write-Event 'ORDER' ('{0} media file(s) in this playlist:' -f $DiskNames.Count)
    for ($i=0;$i -lt $DiskNames.Count;$i++) {Write-Event ('MEDIA '+($i+1)) $DiskNames[$i]}
}

function Get-TapeGrouping([string]$Title,[string]$BareLabelExclusion='') {
    $pattern='(?i)\s*[\(\[]\s*(?:(?:tape|cassette)\s*(?<tape>\d+[a-z]?|[a-z])(?:\s*(?:of|/)\s*\d+)?(?:\s+side\s*(?<side>\d+|[a-z])(?:\s*(?:of|/)\s*\d+)?)?|side\s*(?<side>\d+|[a-z])(?:\s*(?:of|/)\s*\d+)?)\s*[\)\]]'
    $found=[regex]::Matches($Title,$pattern,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if ($found.Count -eq 0) {return $null}
    $errorText=$null;$tape='';$side=''
    foreach($part in $found){
        $number=$part.Groups['tape'].Value
        $letter=$part.Groups['side'].Value
        if(($number -and $tape) -or ($letter -and $side)){$errorText='Ambiguous tape/side tags. Keep one release per set or put it in a game ZIP.'}
        if(-not $tape){$tape=$number}
        if(-not $side){$side=$letter}
    }
    # Keep Unicode title spacing away from the separator of a prefix label.
    $name=[regex]::Replace($Title,$pattern,'',[Text.RegularExpressions.RegexOptions]::CultureInvariant).TrimEnd(' ')
    if($found[0].Index -eq 0){$name=$name.TrimStart()}
    # A folder or archive can supply the title for Tape 1 (Side A) or
    # (Tape 1) Side A. Only pair whole, complementary labels at an edge.
    # Compact letters inside brackets are explicit. Only the remaining
    # unbracketed part could be an ordinary title such as Taper or Sides.
    if($BareLabelExclusion -and $name -and $found.Count -eq 1 -and (-not $tape -or -not $side) -and
       -not [regex]::IsMatch($name,$BareLabelExclusion,[Text.RegularExpressions.RegexOptions]::CultureInvariant) -and
       ($found[0].Index -eq 0 -or $found[0].Index+$found[0].Length -eq $Title.Length)){
        $other=[regex]::Match('('+$name+')','\A'+$pattern+'\z',[Text.RegularExpressions.RegexOptions]::CultureInvariant)
        if($other.Success){
            if($side -and -not $other.Groups['side'].Success){$tape=$other.Groups['tape'].Value;$name=''}
            elseif($tape -and -not $other.Groups['tape'].Success){$side=$other.Groups['side'].Value;$name=''}
        }
    }
    $tag=$tape
    if($side){if($tag){$tag+='.'};$tag+=$side}
    [pscustomobject]@{Title=$name; Tag=$tag; Error=$errorText}
}

function Get-PlaylistMediaIdentity([string]$Relative,[switch]$ArchiveMember) {
    $parent=([string][IO.Path]::GetDirectoryName($Relative.Replace('/',[IO.Path]::DirectorySeparatorChar))).Replace('\','/')
    $title=[IO.Path]::GetFileNameWithoutExtension($Relative);$tag='';$tagged=$false;$usedFolderTitle=$false;$errorText=$null
    $joinedWord=''
    if ($parent -or $ArchiveMember) {
        # A folder can be a collection, not proof that an ordinary title
        # such as Disco or Taper is a disc/tape label. Compact numbers and
        # SideA/SideB are clear labels; other letters need a separator.
        # Check each marker in compound tape labels too.
        $joinedWord='(?i)\b(?:(?:disc|disk|tape|cassette)[a-z]|side[c-z])'
    }
    $allowBareLabel=$joinedWord -and -not [regex]::IsMatch($title,$joinedWord,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
    $tapeGrouping=$null
    if ([IO.Path]::GetExtension($Relative) -in '.tap','.t64') {
        $tapeGrouping=Get-TapeGrouping $title -BareLabelExclusion $joinedWord
        if ($null -eq $tapeGrouping -and $allowBareLabel) {
            # A bare Side A or Tape 1 Side A inside its game folder has the
            # same identity as Game (Side A) or Game (Tape 1 Side A).
            $bareGrouping=Get-TapeGrouping ('('+$title+')')
            if ($null -ne $bareGrouping -and -not $bareGrouping.Title) {
                $tapeGrouping=$bareGrouping
            }
        }
    }
    $pattern='(?i)\s*[\(\[]\s*(?:disc|disk|side)\s*(\d+[a-z]?|[a-z])(?:\s*(?:of|/)\s*\d+)?\s*[\)\]]'
    $found=[regex]::Matches($title,$pattern,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if ($null -ne $tapeGrouping) {
        $tag=$tapeGrouping.Tag;$tagged=$true;$title=$tapeGrouping.Title;$errorText=$tapeGrouping.Error
    } elseif ($found.Count -eq 1) {
        $tag=$found[0].Groups[1].Value.ToLowerInvariant();$tagged=$true
        $title=$title.Remove($found[0].Index,$found[0].Length).TrimEnd(' ')
        if($found[0].Index -eq 0){$title=$title.TrimStart()}
    } elseif ($allowBareLabel) {
        $bareLabel=[regex]::Match($title,'^(?i:disc|disk|side)\s*(\d+[a-z]?|[a-z])(?:\s*(?:of|/)\s*\d+)?$',([Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant))
        if ($bareLabel.Success) {
            $tag=$bareLabel.Groups[1].Value.ToLowerInvariant();$tagged=$true;$title=''
        }
    }
    if ($tagged -and -not $title -and $parent) {
        # Bare and bracketed labels inherit their game folder. At the root
        # of a ZIP, both forms share the unnamed archive-level set.
        $title=[IO.Path]::GetFileName($parent);$usedFolderTitle=$true
        $parent=([string][IO.Path]::GetDirectoryName($parent)).Replace('\','/')
    }
    if ($null -eq $tapeGrouping -and $found.Count -gt 1) {$errorText='Multiple disk tags in a loose filename. Put the complete game in one ZIP to specify its grouping.'}
    if(-not $usedFolderTitle -and $parent -and (Test-WindowsOrdinalName ([IO.Path]::GetFileName($parent)) $title)){
        $title=[IO.Path]::GetFileName($parent)
        $parent=([string][IO.Path]::GetDirectoryName($parent)).Replace('\','/')
    }
    $stem=$title;if($parent){$stem=$parent+'/'+$title}
    return [pscustomobject]@{Stem=$stem;Tag=$tag;Tagged=$tagged;Error=$errorText}
}

function Get-OrderedArchiveMedia([string[]]$Names,[string]$ArchiveTitle='') {
    # An archive can intentionally contain unrelated or untagged media. Only
    # use labels when every member describes the same unambiguous game set.
    # Disk 1 and tape side 1 can coexist; mixed disk/tape archives keep their order.
    if($Names.Count -lt 2){return $Names}
    # Conversion keeps the original filenames at the root of Game.zip.
    # A bare Disc 2 can then share the title of Game (Disc 1). Do not
    # infer that relationship across folders or after renaming the ZIP.
    if($ArchiveTitle){
        foreach($name in $Names){if($name.Contains('/')){$ArchiveTitle='';break}}
    }
    $members=New-Object 'System.Collections.Generic.List[object]';$stem=$null;$tapeSet=$null
    foreach($name in $Names) {
        $isTape=[IO.Path]::GetExtension($name) -in '.tap','.t64'
        if($null -eq $tapeSet){$tapeSet=$isTape}elseif($tapeSet -ne $isTape){return $Names}
        $identity=Get-PlaylistMediaIdentity $name -ArchiveMember
        if(-not $identity.Tagged -or $identity.Error){return $Names}
        if(-not $identity.Stem){$identity.Stem=$ArchiveTitle}
        if($null -eq $stem){$stem=$identity.Stem}
        elseif(-not (Test-WindowsOrdinalName $stem $identity.Stem)){return $Names}
        $members.Add([pscustomobject]@{Name=$name;Tag=$identity.Tag})
    }
    $tags=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $keys=[string[]]::new($Names.Count);$numeric=$true;$i=0
    foreach($member in $members) {
        $key=Get-NaturalDiskKey $member.Tag
        if(-not $tags.Add($key)){throw 'Ambiguous archive set: repeated disk/tape label. Separate alternate releases.'}
        $keys[$i++]=$key
        if($key -cnotmatch '^[0-9]+$'){$numeric=$false}
    }
    if($numeric){
        # As for loose sets, unique numeric keys cannot tie. Sort a copy
        # so the archive inventory keeps its original member order.
        $ordered=$Names.Clone()
        [Array]::Sort([Array]$keys,[Array]$ordered,[Collections.IComparer][StringComparer]::Ordinal)
        return $ordered
    }
    return @($members | Sort-Object @{Expression={Get-NaturalDiskKey $_.Tag}},@{Expression={Get-NaturalDiskKey $_.Name}} | ForEach-Object {$_.Name})
}

function Get-TapeSupportIssue([string[]]$Names,$Support) {
    $tapes=@($Names | Where-Object {[IO.Path]::GetExtension($_) -in '.tap','.t64'})
    if ($tapes.Count -eq 0) {return $null}
    if ($null -eq $Support -or -not $Support.CanBuild) {
        if ($null -eq $Support) {return 'Tape swapping UNVERIFIED for this system.'}
        return ('Tape swapping '+$Support.Status+': '+$Support.Reason)
    }
    foreach ($name in $tapes) {
        if ([IO.Path]::GetExtension($name) -notin $Support.Extensions) {
            return ('Tape swapping UNSUPPORTED for '+[IO.Path]::GetExtension($name)+' in the selected build.')
        }
    }
    return $null
}

function Get-Jobs([string]$SourceRoot, $Profile,[scriptblock]$CancellationCheck=$null) {
    $prefix=$SourceRoot.TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    $files=@(Get-SourceFiles $SourceRoot -CancellationCheck $CancellationCheck)
    Show-PreparationProgress 'Scanning SRC' 'Source file list collected.' $files.Count $files.Count 'files' -Force
    # PowerShell can ignore characters such as a soft hyphen during -in and
    # -eq. Only literal extensions may select a source for publication or removal.
    $extensions=[Collections.Generic.HashSet[string]]::new([string[]]$Profile.Extensions,[StringComparer]::OrdinalIgnoreCase)
    # Poll while selecting media even when every input is for another system.
    $zipInputs=[Collections.Generic.List[object]]::new()
    $cues=[Collections.Generic.List[object]]::new()
    $looseInputs=[Collections.Generic.List[object]]::new()
    $classified=0
    foreach ($file in $files) {
        if ($CancellationCheck -and $classified++ % 128 -eq 0) {& $CancellationCheck}
        $extension=$file.Extension
        if ([StringComparer]::OrdinalIgnoreCase.Equals($extension,'.zip')) {$zipInputs.Add($file)}
        if ($extensions.Contains($extension)) {
            $looseInputs.Add($file)
            if ([StringComparer]::OrdinalIgnoreCase.Equals($extension,'.cue')) {$cues.Add($file)}
        }
    }
    $zipFiles=@($zipInputs | Sort-Object FullName); $queued=0
    Show-PreparationProgress 'Grouping ZIP inputs' 'Each archive forms one input set.' 0 $zipFiles.Count 'ZIPs'
    foreach ($file in $zipFiles) {
        if($CancellationCheck -and $queued % 128 -eq 0){& $CancellationCheck}
        Show-PreparationProgress 'Grouping ZIP inputs' $file.Name $queued $zipFiles.Count 'ZIPs'
        $relative=$file.FullName.Substring($prefix.Length).Replace('\','/')
        [pscustomobject]@{System=$Profile.Folder; Source=$relative; SourceKey=('zip:'+$relative); Stem=$relative.Substring(0,$relative.Length-4); Zip=$file.FullName; Disks=@(); Error=$null}
        $queued++; Show-PreparationProgress 'Grouping ZIP inputs' $file.Name $queued $zipFiles.Count 'ZIPs'
    }
    $cueTracks=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    if ($extensions.Contains('.cue')) {
        $checkedCues=0
        Show-PreparationProgress 'Reading CUE references' 'Finding companion tracks.' 0 $cues.Count 'CUEs'
        foreach ($cue in $cues) {
            if($CancellationCheck){& $CancellationCheck}
            Show-PreparationProgress 'Reading CUE references' $cue.Name $checkedCues $cues.Count 'CUEs'
            try {
                foreach ($track in @(Get-CueFiles $cue.FullName)) {
                    [void]$cueTracks.Add([IO.Path]::GetFullPath((Join-Path $cue.DirectoryName $track)))
                }
            } catch {Write-Log ('CUE will be checked while processing: '+$cue.FullName)}
            $checkedCues++; Show-PreparationProgress 'Reading CUE references' $cue.Name $checkedCues $cues.Count 'CUEs'
        }
    }
    $groups=New-WindowsNameMap -InferredTitle
    # A companion may precede the CUE that names it. Filter only after reading every CUE.
    if ($cueTracks.Count) {
        $inspected=0
        $looseInputs=@(foreach ($file in $looseInputs) {
            if ($CancellationCheck -and $inspected++ % 128 -eq 0) {& $CancellationCheck}
            if (-not $cueTracks.Contains($file.FullName)) {$file}
        })
    }
    $looseFiles=@($looseInputs | Sort-Object FullName); $grouped=0
    Show-PreparationProgress 'Grouping loose media' 'Matching disk and tape labels.' 0 $looseFiles.Count 'files'
    foreach ($file in $looseFiles) {
        if($CancellationCheck -and $grouped % 128 -eq 0){& $CancellationCheck}
        $relative=$file.FullName.Substring($prefix.Length).Replace('\','/')
        $identity=Get-PlaylistMediaIdentity $relative;$stem=$identity.Stem
        if (-not $groups.ContainsKey($stem)) {
            # A loose title may equal a ZIP's displayed filename. Keep its
            # transaction identity separate while preserving visible names.
            $groups[$stem]=[pscustomobject]@{System=$Profile.Folder; Source=$stem; SourceKey=('files:'+$stem); Stem=$stem; Zip=$null; Disks=[Collections.Generic.List[object]]::new(); Error=$null}
        }
        $group=$groups[$stem]
        # An invariant title match can include distinct Windows spellings.
        # Keep every disk in the refused group so all original dependencies remain.
        if ([OptiMiyoo.MediaTitleComparer]::Literal.Compare($group.Stem,$stem) -ne 0) {
            $group.Error='Ambiguous game names: rename inputs that differ only in Unicode spelling.'
        } elseif ([StringComparer]::Ordinal.Compare($stem,$group.Stem) -lt 0) {
            # Keep one original spelling without relying on the edition's input sort.
            $group.Stem=$stem
            $group.Source=$stem
            $group.SourceKey='files:'+$stem
        }
        $group.Disks.Add([pscustomobject]@{Path=$file.FullName; Name=($file.BaseName+$file.Extension.ToLowerInvariant()); Tag=$identity.Tag; Tagged=$identity.Tagged})
        if ($identity.Error) {$group.Error=$identity.Error}
        $grouped++; Show-PreparationProgress 'Grouping loose media' $file.Name $grouped $looseFiles.Count 'files'
    }
    # A title named Values is a normal group, not the group collection.
    $orderedGroups=@($groups.get_Values() | Sort-Object Stem); $ordered=0
    Show-PreparationProgress 'Ordering game files' 'Checking file labels and playback order.' 0 $orderedGroups.Count 'sets'
    foreach ($group in $orderedGroups) {
        if($CancellationCheck -and $ordered % 128 -eq 0){& $CancellationCheck}
        if ($group.Disks.Count -gt 1) {
            $tags=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $keys=[string[]]::new($group.Disks.Count); $numeric=$true; $i=0
            foreach ($disk in $group.Disks) {
                if ($disk.Tagged) {$keys[$i]=Get-NaturalDiskKey $disk.Tag}
                if (-not $disk.Tagged -or -not $tags.Add($keys[$i])) {$group.Error='Ambiguous set: repeated disk number or mixed numbered/unnumbered files. Separate alternate releases.'}
                if ($keys[$i] -cnotmatch '^[0-9]+$') {$numeric=$false}
                $i++
            }
            if ($numeric -and -not $group.Error) {
                # Unique numeric keys already include the digit count. No two
                # can tie, so their order never depends on the full filename.
                $group.Disks=$group.Disks.ToArray()
                # Select the non-generic overload to sort the original disks in place.
                [Array]::Sort([Array]$keys,[Array]$group.Disks,[Collections.IComparer][StringComparer]::Ordinal)
            } else {
                $group.Disks=@($group.Disks | Sort-Object @{Expression={Get-NaturalDiskKey $_.Tag}},@{Expression={Get-NaturalDiskKey $_.Name}})
            }
        } else {
            $group.Disks=$group.Disks.ToArray()
        }
        $group
        $ordered++; Show-PreparationProgress 'Ordering game files' $group.Stem $ordered $orderedGroups.Count 'sets'
    }
}

function Assert-GameStem([string]$Stem) {
    Assert-PlaylistName $Stem
    foreach ($part in $Stem.Split('/')) {
        if ($part.StartsWith('.',[StringComparison]::Ordinal)) {throw 'A game or collection name starts with a dot and would be hidden. Rename that input folder/file.'}
    }
}

function Set-PlaylistSourceNameConflicts([object[]]$Jobs,[string]$PlaylistExtension,[scriptblock]$CancellationCheck=$null) {
    # A collection can overlap this system's folder, ZIP or playlist output.
    # The other playlist extension is an ordinary collection name here.
    $targets=New-WindowsNameMap; $checked=0
    Show-PreparationProgress 'Checking game names' 'Checking grouping and output paths.' 0 $Jobs.Count 'sets' -Force
    foreach ($job in $Jobs) {
        if ($CancellationCheck) {& $CancellationCheck}
        try {Assert-GameStem $job.Stem} catch {$job.Error=$_.Exception.Message}
        $key=$job.System+'/'+$job.Stem
        if ($targets.ContainsKey($key)) {$targets[$key].Error='Several inputs map to the same game.'; $job.Error='Several inputs map to the same game.'}
        else {$targets[$key]=$job}
        $checked++; Show-PreparationProgress 'Checking game names' $job.Source $checked $Jobs.Count 'sets'
    }
    $checked=0
    Show-PreparationProgress 'Checking game collections' 'Checking nested game names.' 0 $Jobs.Count 'sets'
    foreach ($job in $Jobs) {
        if ($CancellationCheck) {& $CancellationCheck}
        $parent=$job.System+'/'+$job.Stem
        while ($parent.Contains('/')) {
            $parent=$parent.Substring(0,$parent.LastIndexOf('/'))
            $candidates=@($parent)
            foreach ($suffix in $PlaylistExtension,'.zip') {
                if ($parent.EndsWith($suffix,[StringComparison]::OrdinalIgnoreCase)) {$candidates+=$parent.Substring(0,$parent.Length-$suffix.Length)}
            }
            foreach ($otherKey in $candidates) {
                if ($targets.ContainsKey($otherKey)) {
                    $job.Error='A game output overlaps another game/collection. Rename the input game or collection.'; $targets[$otherKey].Error=$job.Error
                }
            }
        }
        $checked++; Show-PreparationProgress 'Checking game collections' $job.Source $checked $Jobs.Count 'sets'
    }
}

function Add-CopiedFile([string]$Source,[string]$Name,[string]$Directory,[hashtable]$Manifest,[hashtable]$SourceHashes=@{}) {
    Assert-RelativeName $Name
    $sourceItem=Get-Item -LiteralPath $Source -Force
    if ($sourceItem.PSIsContainer -or ($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw "Missing regular source file: $Source"}
    Assert-PlainOutputParents $Source ([IO.Path]::GetPathRoot($Source))
    if ($Manifest.ContainsKey($Name)) {
        if ((Get-VerifiedHash -LiteralPath $Source).Hash -ne $Manifest[$Name].Hash) {throw "Two source files collide: $Name"}
    } else {
        $Manifest[$Name]=Copy-FileVerified $Source (Join-Path $Directory $Name.Replace('/',[IO.Path]::DirectorySeparatorChar)) $Name
    }
    $SourceHashes[[IO.Path]::GetFullPath($Source)]=$Manifest[$Name].Hash
}

function Get-SbiCompanions([string]$DiskPath) {
    # Ask the filesystem for this disc's sidecar rather than materializing every
    # sibling for every disc. -Filter uses filesystem wildcards (brackets are
    # literal); the exact check also rejects any legacy short-name matches.
    # Query afresh at each planning/copy boundary so changes are still detected.
    $parent=[IO.Path]::GetDirectoryName($DiskPath)
    $stem=[IO.Path]::GetFileNameWithoutExtension($DiskPath)
    foreach ($item in @(Get-ChildItem -LiteralPath $parent -File -Force -Filter ($stem+'.sbi'))) {
        if ([StringComparer]::OrdinalIgnoreCase.Equals($item.Extension,'.sbi') -and [StringComparer]::OrdinalIgnoreCase.Equals($item.BaseName,$stem)) {$item}
    }
}

function Get-SbiMemberName([string]$DiskName) {
    # Loose sidecars use the producer's disc spelling inside new game outputs.
    # Their physical source paths remain separate for Auto and source policy.
    return [IO.Path]::GetFileNameWithoutExtension($DiskName)+'.sbi'
}

function Get-CueReferences([string[]]$Lines,[string]$CuePath) {
    if ($Lines.Count -gt 16384) {throw "CUE has more than 16,384 lines: $CuePath"}
    $found=New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in $Lines) {
        if ($line.Length -gt 8192) {throw "CUE line exceeds 8,192 characters: $CuePath"}
        # Match ASCII command letters independently of the Windows culture.
        # Unquoted fields use ASCII separators so Unicode spaces stay in filenames.
        # Keep the existing quoted-field syntax and its literal captures.
        if ($line -cmatch '^\s*[Ff][Ii][Ll][Ee](?:\s+"([^"]+)"\s+|[ \t\r\n\f\v]+([^ \t\r\n\f\v]+)[ \t\r\n\f\v]+)\S+\s*$') {
            $name=$Matches[1]; if (-not $name) {$name=$Matches[2]}
            # Paths are copied unchanged. Backslashes and parent traversal are
            # rejected because the target is a Linux handheld.
            Assert-RelativeName $name
            if ($found.Count -ge 1024) {throw "CUE has more than 1,024 FILE references: $CuePath"}
            $found.Add($name)
        } elseif ($line -cmatch '^\s*[Ff][Ii][Ll][Ee]\b') {throw "Unrecognized CUE FILE line in $CuePath"}
    }
    if ($found.Count -eq 0) {throw "CUE contains no FILE entries: $CuePath"}
    return @($found)
}

function Read-PlayStationCueText([string]$Path,[IO.Compression.ZipArchive]$Archive=$null,[IO.Compression.ZipArchiveEntry]$Entry=$null) {
    if (($null -ne $Archive) -xor ($null -ne $Entry)) {throw 'A PlayStation ZIP CUE requires its archive and entry together.'}
    $stream=$null
    try {
        $name=$Path
        if ($null -ne $Archive) {
            $index=$Archive.Entries.IndexOf($Entry)
            if ($index -lt 0) {throw 'The PlayStation CUE entry does not belong to this archive.'}
            $name=$Entry.FullName
            if ($Entry.Length -gt 1MB) {throw ('CUE exceeds the text size limit: '+$name)}
            # Generic cached text has lost its original encoding. Read bounded
            # bytes through the existing sandbox before applying PS policy.
            [byte[]]$bytes=Invoke-ArchiveSandbox -ZipPath $Path -Archive $Archive -Operation Read -EntryIndex $index -MaximumBytes 1MB
            $stream=[IO.MemoryStream]::new($bytes,$false)
            $length=$Entry.Length
        } else {
            $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
            $length=$stream.Length
            if ($length -gt 1MB) {throw ('CUE exceeds the text size limit: '+$name)}
        }
        $prefix=New-Object byte[] 4
        $count=0
        while ($count -lt $prefix.Length) {
            $read=$stream.Read($prefix,$count,$prefix.Length-$count)
            if ($read -eq 0) {break}
            $count+=$read
        }
        $stream.Position=0
        $wideBom=($count -ge 2 -and (($prefix[0] -eq 255 -and $prefix[1] -eq 254) -or ($prefix[0] -eq 254 -and $prefix[1] -eq 255))) -or
                 ($count -ge 4 -and $prefix[0] -eq 0 -and $prefix[1] -eq 0 -and $prefix[2] -eq 254 -and $prefix[3] -eq 255)
        $unsafeEncoding=$wideBom
        if (-not $wideBom) {
            $text=Read-OptiBoundedText $stream 1MB ('CUE '+$name) $length
            $utf8Bom=$count -ge 3 -and $prefix[0] -eq 239 -and $prefix[1] -eq 187 -and $prefix[2] -eq 191
            if ($utf8Bom) {
                # PCSX reads 255 bytes at a time. A mark on one complete ignored
                # line cannot conceal a later FILE or change its chunk boundary.
                $first=[regex]::Match($text,'\A[ \t]*(?:(?i:REM|TITLE|PERFORMER|SONGWRITER|ISRC|FLAGS)(?:[ \t][^\r\n]*)?)?\r?\n')
                $unsafeEncoding=-not $first.Success -or [Text.Encoding]::UTF8.GetByteCount($first.Value) -gt 252
            }
        }
        if ($unsafeEncoding) {
            throw ('PlayStation CUE text must be UTF-8 without a byte-order mark for PCSX ReARMed: '+$name+'. Save the CUE as UTF-8 without a byte-order mark, then retry. Original files kept.')
        }
        # PCSX reads through LF. A bare CR between lines leaves the next
        # command inside the preceding record, even when our reader sees it.
        if ($text -cmatch '\r(?!\n|\z)') {
            throw ('PlayStation CUE line endings must use LF or CRLF for PCSX ReARMed: '+$name+'. Save with consistent line endings and retry. Original files kept.')
        }
        # The shared reader serves cores that accept mixed-case commands.
        # PCSX ReARMed compares the FILE token literally; keep filenames intact.
        foreach ($line in [regex]::Split($text,'\r\n|\r|\n')) {
            if ($line -cmatch '^\s*([Ff][Ii][Ll][Ee])\b' -and $Matches[1] -cne 'FILE') {
                throw ('PlayStation CUE FILE commands must use uppercase FILE for PCSX ReARMed: '+$name+'. Uppercase the FILE command without changing filename spelling, then retry. Original files kept.')
            }
            if ($line -cmatch '^\s*FILE\b') {
                # The core tokenizes commands at literal spaces before scanf.
                # Preserve literal filenames and harmless spacing after a quote.
                $indent=[regex]::Match($line,'^\s*').Value
                $quotedGap=[regex]::Match($line,'^ *FILE(\s+)"')
                if ($indent -cmatch '[^ ]' -or $line -cnotmatch '^ *FILE ' -or
                    ($quotedGap.Success -and $quotedGap.Groups[1].Value -cmatch '[^ \t\f\v]')) {
                    throw ('PlayStation CUE FILE commands require compatible ASCII spacing for PCSX ReARMed: '+$name+'. Use spaces before FILE and after the keyword, with ASCII whitespace before quoted filenames; keep filename spelling unchanged. Original files kept.')
                }
            }
            # PREGAP has its own time field. A tab can follow the required
            # space, but it cannot delimit the command for the core.
            if ($line -cmatch '^\s*[Pp][Rr][Ee][Gg][Aa][Pp](?=\s|$)' -and
                $line -cnotmatch '^ *PREGAP [ \t\f\v]*\S') {
                throw ('PlayStation CUE PREGAP requires uppercase PREGAP, ordinary space indentation and a space before its time for PCSX ReARMed: '+$name+'. Original files kept.')
            }
            if ($line -cmatch '^(\s*)([Tt][Rr][Aa][Cc][Kk]|[Ii][Nn][Dd][Ee][Xx])(?=\s|$)') {
                # PCSX matches these track commands literally after splitting at ordinary spaces.
                if ($Matches[2] -cnotin 'TRACK','INDEX') {
                    throw ('PlayStation CUE track commands must use uppercase TRACK and INDEX for PCSX ReARMed: '+$name+'. Capitalize the command keywords and keep the track values unchanged. Original files kept.')
                }
                if ($Matches[1] -cmatch '[^ ]' -or $line -cnotmatch '^ *(?:TRACK|INDEX) ') {
                    throw ('PlayStation CUE TRACK and INDEX commands require ordinary spaces before the keyword and immediately after it for PCSX ReARMed: '+$name+'. Keep the track values unchanged. Original files kept.')
                }
            }
            if ([Text.Encoding]::UTF8.GetByteCount($line) -gt 255) {
                # PCSX treats each 255-byte read as a new record. Keep byte
                # offsets while inspecting ASCII delimiters only. Never use
                # this projection as the filename or as returned CUE text.
                $record=[Text.Encoding]::ASCII.GetString([Text.Encoding]::UTF8.GetBytes($line))
                $record=$record -creplace '^(?: {255})+', ''
                $split=$false
                if ($record -cmatch '^ *FILE [ \t\f\v]*(?:"[^"]+|[^" \t\f\v]+)') {
                    # scanf needs the filename, not the closing quote or type.
                    $split=$Matches[0].Length -gt 255
                } elseif ($record -cmatch '^ *(?:TRACK|INDEX|PREGAP) ') {
                    $split=$record.TrimEnd().Length -gt 255
                }
                # Even a continuation of an ignored comment can become a command.
                for ($offset=255; -not $split -and $offset -lt $record.Length; $offset+=255) {
                    $chunk=$record.Substring($offset,[Math]::Min(255,$record.Length-$offset))
                    $split=$chunk -cmatch '^ *(?:FILE|TRACK|INDEX|PREGAP)(?: |$)'
                }
                if ($split) {
                    throw ('PlayStation CUE crosses a 255-byte PCSX ReARMed record boundary: '+$name+'. Shorten the line or filename and update matching FILE entries. Original files kept.')
                }
            }
        }
        return $text
    } finally {if ($stream) {$stream.Dispose()}}
}
function Get-CueFiles([string]$CuePath,$HasPreamble=$null) {
    $text=Read-OptiTextFile $CuePath 1MB ('CUE '+$CuePath) -HasPreamble $HasPreamble
    return @(Get-CueReferences ([regex]::Split($text,'\r\n|\r|\n')) $CuePath)
}

function Assert-GameOutputFolder([string]$Directory,[string[]]$ExpectedNames) {
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {return}
    $prefix=$Directory.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $allowedFiles=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $allowedFolders=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($name in $ExpectedNames){
        [void]$allowedFiles.Add($name)
        $parts=$name.Split('/')
        for($i=1;$i -lt $parts.Length;$i++){[void]$allowedFolders.Add(($parts[0..($i-1)] -join '/'))}
    }
    $pending=New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($Directory)
    while ($pending.Count -gt 0) {
        foreach ($entry in @(Get-ChildItem -LiteralPath $pending.Pop() -Force)) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Existing game output contains a link; output left alone.'}
            $relative=$entry.FullName.Substring($prefix.Length).Replace('\','/')
            if ($entry.PSIsContainer) {
                if(-not $allowedFolders.Contains($relative)){throw 'Existing game output contains an unowned folder; output left alone.'}
                $pending.Push($entry.FullName);continue
            }
            if ($entry.Extension -in '.m3u','.m3u8' -or
                -not $allowedFiles.Contains($relative)) {
                throw 'Existing output may contain another game or collection. Use an empty DST or rename the conflicting game; output left alone.'
            }
        }
    }
}

function Read-PlaylistLines([string]$Path,$Utf8Preamble=$null) {
    $text=Read-OptiTextFile $Path 1MB 'Existing playlist' -Utf8Preamble $Utf8Preamble
    $lines=[regex]::Split($text,'\r\n|\r|\n')
    if ($lines.Count -gt 16384) {throw 'Existing playlist exceeds the supported line count; output left alone.'}
    foreach ($line in $lines) {
        if ($line.Length -gt 8192) {throw 'Existing playlist contains an overlong line; output left alone.'}
    }
    return ,$lines
}

function Assert-OwnedPlaylist([string]$Path,[string]$Stem,[string[]]$Lines=$null,[string[]]$FlatLines=@(),[switch]$Utf8Preamble) {
    # Only retire a playlist generated for this exact game's hidden media.
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {return}
    $depth=@($Stem.Split('/')).Count-1
    $prefix=('../'*$depth)+'.hidden/'+$Stem
    $count=0
    $flatSet=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($flatLine in $FlatLines){[void]$flatSet.Add($flatLine)}
    if ($null -eq $Lines) {
        $detectedPreamble=$false;$Lines=Read-PlaylistLines $Path -Utf8Preamble ([ref]$detectedPreamble)
        if($detectedPreamble){$Utf8Preamble=$true}
    }
    if($Utf8Preamble){throw 'Existing playlist has a UTF-8 byte-order mark and cannot establish output ownership. Output left alone; use a separate DST.'}
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) {continue}
        if ($line.StartsWith($prefix+'/',[StringComparison]::Ordinal)) {$member=$line.Substring($prefix.Length+1)}
        elseif ($line.StartsWith($prefix+'.zip#',[StringComparison]::Ordinal)) {$member=$line.Substring($prefix.Length+5)}
        elseif ($flatSet.Contains($line)) {$count++;continue}
        else {throw 'Existing playlist does not point exclusively to this game. Output left alone; use an empty DST.'}
        Assert-RelativeName $member
        $count++
    }
    if ($count -eq 0) {throw 'Existing playlist is empty; output left alone.'}
}

function Get-GameMediaNames($Job,[ValidateSet('Auto','Zip','Loose','Folders')][string]$Storage='Zip',[ValidateSet('Auto','Zip','Loose','Folders')][string]$SingleStorage='Auto',[scriptblock]$CancellationCheck=$null) {
    $diskNames=@(); $contentNames=@(); $markedCue=$null; $looseCompanions=@(); $ambiguousSidecars=$false
    if ($Job.Zip) {
        $archive=Open-ArchiveWithBudget -Path $Job.Zip -Profile Media
        try {
            if ($Job.Profile.Folder -eq 'DOS') {
                $diskNames=@(Get-ZipDisks $archive $job.Zip $Job.Profile.Folder -MarkedCue ([ref]$markedCue) -CancellationCheck $CancellationCheck)
            } else {$diskNames=@(Get-ZipDisks $archive $job.Zip $Job.Profile.Folder -CancellationCheck $CancellationCheck)}
            $effectiveStorage=if ($diskNames.Count -gt 1) {$Storage} else {$SingleStorage}
            if ($Job.Profile.Folder -eq 'AMIGA' -and $diskNames.Count -gt 0 -and $effectiveStorage -in 'Auto','Zip') {
                Assert-ZipClassicDirectory -Path $Job.Zip
            }
            if ($Job.Profile.Folder -eq 'AMIGA' -and $diskNames.Count -gt 1 -and $effectiveStorage -in 'Auto','Zip') {
                Assert-ZipMemberUtf8Names -Path $Job.Zip -Archive $archive -MemberNames $diskNames
            }
            if ($effectiveStorage -in 'Loose','Folders') {Assert-ZipExtractionNames $archive}
            $contentNames=@($archive.Entries | Where-Object {-not $_.FullName.EndsWith('/',[StringComparison]::Ordinal)} | ForEach-Object {$_.FullName})
            if ($diskNames.Count -gt 1 -and $effectiveStorage -in 'Auto','Zip' -and $Job.System -in 'COMMODORE','VIC20') {
                # Keep the existing planner diagnostics for incompatible member names.
                $priorViceError=@($diskNames | Where-Object {
                    $_ -cmatch '[^\x00-\x7F]' -or ($_.Contains('/') -and ([IO.Path]::GetExtension($_) -in '.nib','.nbz'))
                }).Count -gt 0
                if (-not $priorViceError) {
                    $directories=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
                    [void]$directories.Add('')
                    $firstParentReady=$false
                    foreach ($entry in $archive.Entries) {
                        if ($entry.FullName.EndsWith('/',[StringComparison]::Ordinal)) {
                            # VICE's directory-record handler creates ancestors recursively.
                            $directory=$entry.FullName.TrimEnd('/')
                            while ($directory) {
                                [void]$directories.Add($directory)
                                $separator=$directory.LastIndexOf('/')
                                if ($separator -lt 0) {break}
                                $directory=$directory.Substring(0,$separator)
                            }
                        } elseif ([string]::Equals($entry.FullName,$diskNames[0],[StringComparison]::Ordinal)) {
                            $separator=$entry.FullName.LastIndexOf('/')
                            $parent=''; if ($separator -ge 0) {$parent=$entry.FullName.Substring(0,$separator)}
                            $firstParentReady=$directories.Contains($parent)
                        }
                    }
                    # Later M3U lines re-extract after all first-pass directories exist.
                    $missingParent=$false
                    foreach ($name in $diskNames) {
                        $separator=$name.LastIndexOf('/')
                        if ($separator -ge 0 -and -not $directories.Contains($name.Substring(0,$separator))) {$missingParent=$true;break}
                    }
                    if (-not $firstParentReady -or $missingParent) {
                        throw 'VICE cannot prepare this ZIP-member playlist because required archive folders are missing or created too late. Choose Folders or Loose files storage, or rebuild the ZIP with folder entries before their files.'
                    }
                }
            }
        } finally {Close-SandboxedZipArchive $archive}
    } else {
        $diskNames=@($Job.Disks | ForEach-Object {$_.Name})
        $looseCompanions=@(foreach ($disk in $Job.Disks) {
            if ([IO.Path]::GetExtension($disk.Name) -eq '.cue') {
                $references=if ($Job.Profile.Folder -eq 'PS') {
                    $text=Read-PlayStationCueText $disk.Path
                    @(Get-CueReferences ([regex]::Split($text,'\r\n|\r|\n')) $disk.Path)
                } elseif ($Job.Profile.Folder -eq 'DOS') {
                    $hasPreamble=$false
                    @(Get-CueFiles $disk.Path -HasPreamble ([ref]$hasPreamble))
                    if ($hasPreamble -and -not $markedCue) {$markedCue=$disk.Name}
                } else {@(Get-CueFiles $disk.Path)}
                $parent=[IO.Path]::GetDirectoryName($disk.Path)
                foreach ($reference in $references) {
                    # Keep descriptors literal; do not flatten a PS track path.
                    if ($Job.Profile.Folder -eq 'PS' -and $reference.Contains('/')) {
                        throw ('PlayStation CUE FILE entries must use filenames without folders for PCSX ReARMed: '+$disk.Name+'. Put the CUE and its tracks in the same folder, then update the FILE entries before retrying.')
                    }
                    [pscustomobject]@{Name=$reference;Path=(Join-Path $parent $reference.Replace('/',[IO.Path]::DirectorySeparatorChar));Playable=$false}
                }
            }
            $sidecars=@(Get-SbiCompanions $disk.Path)
            if ($sidecars.Count -gt 1) {$ambiguousSidecars=$true}
            foreach ($sbi in $sidecars) {[pscustomobject]@{Name=(Get-SbiMemberName $disk.Name);Path=$sbi.FullName;Playable=$false}}
        })
        $contentNames=@($diskNames)+@($looseCompanions | ForEach-Object {$_.Name})
    }
    return [pscustomobject]@{
        DiskNames=$diskNames;ContentNames=$contentNames;MarkedCue=$markedCue
        LooseCompanions=$looseCompanions;AmbiguousSidecars=$ambiguousSidecars
    }
}

function Get-PreservedMediaWrites($Job,$Media,[string]$SourceRoot,[string]$DestinationRoot) {
    $sourcePrefix=[IO.Path]::GetFullPath($SourceRoot).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    # Keep disk order and each descriptor's physical companions. Two CUEs in
    # different folders can name different tracks with the same filename.
    $members=@(
        foreach ($disk in $Job.Disks) {
            Assert-PlaylistName $disk.Name
            [pscustomobject]@{Name=$disk.Name;Path=$disk.Path;Playable=$true}
        }
        # Reuse the exact companions inspected in this pass. The worker's
        # later media inspection and source dependency checks still read fresh.
        if ($Media.AmbiguousSidecars) {throw 'Several SBI sidecars match one disc.'}
        $Media.LooseCompanions
    )
    $observedNames=[string]::Join([char]0,[string[]]@($members | ForEach-Object {$_.Name}))
    $expectedNames=[string]::Join([char]0,[string[]]$Media.ContentNames)
    if (-not [string]::Equals($observedNames,$expectedNames,[StringComparison]::Ordinal)) {
        throw 'Source media names changed while planning Auto output. Original kept; rerun the batch.'
    }
    $paths=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $legacyFiles=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $legacyFolders=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    $preserveStagingTree=$false
    $writes=@(foreach ($member in $members) {
        $sourcePath=[IO.Path]::GetFullPath($member.Path)
        if (-not $sourcePath.StartsWith($sourcePrefix,[StringComparison]::OrdinalIgnoreCase)) {throw 'Auto source file is outside SRC.'}
        $sourceRelativePath=$sourcePath.Substring($sourcePrefix.Length).Replace('\','/')
        Assert-RelativeName $sourceRelativePath
        if ($paths.ContainsKey($sourceRelativePath)) {
            $previous=$paths[$sourceRelativePath]
            if (-not [string]::Equals($previous.SourceRelativePath,$sourceRelativePath,[StringComparison]::Ordinal)) {
                throw ('Auto paths differ only by letter case: '+$sourceRelativePath+'. Use matching spelling or a separate batch.')
            }
            if (-not [string]::Equals($previous.MemberName,$member.Name,[StringComparison]::Ordinal)) {$preserveStagingTree=$true}
            continue
        }
        # The compact legacy staging layout keeps ordinary nested files within
        # the worker's path budget. Use physical paths only when flattening
        # would merge files or break a descriptor's relative track layout.
        if (-not $preserveStagingTree) {
            if (-not $legacyFiles.Add($member.Name) -or $legacyFolders.ContainsKey($member.Name)) {$preserveStagingTree=$true}
            $separator=$member.Name.LastIndexOf('/')
            while (-not $preserveStagingTree -and $separator -ge 0) {
                $folder=$member.Name.Substring(0,$separator)
                if ($legacyFiles.Contains($folder) -or ($legacyFolders.ContainsKey($folder) -and -not [string]::Equals($legacyFolders[$folder],$folder,[StringComparison]::Ordinal))) {
                    $preserveStagingTree=$true
                } else {$legacyFolders[$folder]=$folder}
                $separator=$folder.LastIndexOf('/')
            }
        }
        $relative='.hidden/'+$sourceRelativePath
        $write=[pscustomobject]@{
            Destination=(Join-Path $DestinationRoot $relative.Replace('/',[IO.Path]::DirectorySeparatorChar))
            Folder=$false;Role='Data';MemberName=$member.Name;Playable=$member.Playable
            SourcePath=$sourcePath;SourceRelativePath=$sourceRelativePath;StageName=$member.Name
        }
        $paths[$sourceRelativePath]=$write
        $write
    })
    if ($preserveStagingTree) {foreach ($write in $writes) {$write.StageName=$write.SourceRelativePath}}
    return $writes
}

function Get-PreservedPlaylistLines([string[]]$DiskNames,[string]$Stem,[string]$Root,[object[]]$Writes,[string]$ZipPath='') {
    $prefix=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $depth=@($Stem.Split('/')).Count-1
    $paths=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($write in $Writes) {
        if ($write.MemberName -and (-not $write.PSObject.Properties['Playable'] -or $write.Playable)) {$paths[$write.MemberName]=$write.Destination}
    }
    foreach ($name in $DiskNames) {
        Assert-PlaylistName $name
        $path=$ZipPath
        if (-not $path) {
            if (-not $paths.ContainsKey($name)) {throw 'A playlist image has no preserved output path.'}
            $path=$paths[$name]
        }
        $full=[IO.Path]::GetFullPath($path)
        if (-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {throw 'Preserved playlist media is outside DST.'}
        $relative=$full.Substring($prefix.Length).Replace('\','/')
        Assert-PlaylistName $relative
        $line=('../'*$depth)+$relative
        if ($ZipPath) {$line+='#'+$name}
        if ([Text.Encoding]::UTF8.GetByteCount($line) -gt 1000) {throw "Playlist path is too long: $name"}
        $line
    }
}

function Set-PlaylistOutputConflicts([object[]]$Jobs,[scriptblock]$CancellationCheck=$null) {
    # Index each planned target and visible candidate once. Case-insensitive equality and
    # ancestor lookups preserve the pairwise overlap rules without O(n^2) scans.
    $owners=New-WindowsNameMap
    $pathComparer=[OptiMiyoo.MediaTitleComparer]::Literal
    $writeOwners=[Collections.Generic.SortedDictionary[string,object]]::new($pathComparer)
    $visibleOwners=[Collections.Generic.SortedDictionary[string,object]]::new($pathComparer)
    $activeTargets=[Collections.Generic.SortedSet[string]]::new($pathComparer)
    $inspectedTargets=[Collections.Generic.SortedSet[string]]::new($pathComparer)
    $keys=[Collections.Generic.List[string]]::new()
    $visibleKeys=[Collections.Generic.List[string]]::new()
    Show-PreparationProgress 'Indexing output paths' 'Collecting installation and retirement paths.' 0 $Jobs.Count 'sets'
    for ($i=0;$i -lt $Jobs.Count;$i++) {
        if($CancellationCheck -and $i % 128 -eq 0){& $CancellationCheck}
        if ($Jobs[$i].OutputPlan) {
            $seenWrites=[Collections.Generic.SortedSet[string]]::new($pathComparer)
            foreach ($target in @($Jobs[$i].OutputPlan.Writes)) {
                $key=[IO.Path]::GetFullPath($target.Destination).TrimEnd('\','/')
                [void]$activeTargets.Add($key)
                if ($seenWrites.Add($key)) {
                    if (-not $writeOwners.ContainsKey($key)) {$writeOwners[$key]=[Collections.Generic.List[int]]::new()}
                    $writeOwners[$key].Add($i)
                }
            }
            $seenVisible=[Collections.Generic.SortedSet[string]]::new($pathComparer)
            if ($Jobs[$i].OutputPlan.PSObject.Properties['VisibleCandidates']) {
                foreach ($target in $Jobs[$i].OutputPlan.VisibleCandidates) {
                    $key=[IO.Path]::GetFullPath($target.Destination).TrimEnd('\','/')
                    if (-not $seenVisible.Add($key)) {continue}
                    if (-not $visibleOwners.ContainsKey($key)) {
                        $visibleOwners[$key]=[Collections.Generic.List[int]]::new()
                        $visibleKeys.Add($key)
                    }
                    $visibleOwners[$key].Add($i)
                }
            }
            $seen=[Collections.Generic.SortedSet[string]]::new($pathComparer)
            foreach ($target in (@($Jobs[$i].OutputPlan.Writes)+@($Jobs[$i].OutputPlan.Retired))) {
                $key=[IO.Path]::GetFullPath($target.Destination).TrimEnd('\','/')
                if (-not $seen.Add($key)) {continue}
                if (-not $activeTargets.Contains($key) -and $inspectedTargets.Add($key)) {
                    if ([OptiMiyoo.PlaylistRetirementPath]::IsPresent($key)) {
                        [void]$activeTargets.Add($key)
                    }
                }
                if (-not $owners.ContainsKey($key)) {
                    $owners[$key]=[Collections.Generic.List[int]]::new()
                    $keys.Add($key)
                }
                $owners[$key].Add($i)
            }
        }
        Show-PreparationProgress 'Indexing output paths' $Jobs[$i].Stem ($i+1) $Jobs.Count 'sets'
    }
    # Keep conflict messages in encounter order independently of path equality.
    foreach ($key in $visibleKeys) {
        if (-not $owners.ContainsKey($key)) {$keys.Add($key)}
    }
    $checked=0
    $message='Several input games write or retire overlapping output paths. Separate or rename the inputs; no conflicting game was written.'
    $visibleMessage='Several input games create conflicting visible output paths. Separate or rename the inputs; no conflicting game was written.'
    # Record each owner's latest conflict event before walking its members.
    # A shared ancestor can meet thousands of descendants; visiting its whole
    # owner list for every encounter would make this pass quadratic.
    $marks=[Collections.Generic.SortedDictionary[string,object]]::new($pathComparer)
    $markState=[pscustomobject]@{Sequence=0L}
    $markOwners={param($Map,[string]$Path,[string]$Kind,[string]$Reason)
        $markState.Sequence++
        $identity=$Kind+':'+$Path
        if(-not $marks.ContainsKey($identity)){$marks[$identity]=[pscustomobject]@{Owners=$Map[$Path];Sequence=0L;Message=''}}
        $marks[$identity].Sequence=$markState.Sequence;$marks[$identity].Message=$Reason
    }
    # Visible candidates reserve no output themselves. Reject only a different
    # job's write, which would make later ownership checks depend on job order.
    $rejectVisibleOverlap={param([string]$CandidatePath,[string]$WriterPath)
        $Candidates=$visibleOwners[$CandidatePath];$Writers=$writeOwners[$WriterPath]
        if ($Candidates.Count -gt 1 -or $Writers.Count -gt 1 -or $Candidates[0] -ne $Writers[0]) {
            & $markOwners $visibleOwners $CandidatePath 'visible' $visibleMessage
            & $markOwners $writeOwners $WriterPath 'write' $visibleMessage
        }
    }
    # The indexes are now complete. Adjacent siblings can reuse the same
    # ancestor list, without reusing any filesystem decisions between passes.
    # Every writer is in $owners. Retain the nearest-first conflict order.
    $lastDirectory=$null
    $candidateParents=[Collections.Generic.List[string]]::new()
    Show-PreparationProgress 'Checking output path conflicts' 'Checking shared paths and parent collections.' 0 $keys.Count 'paths'
    foreach ($key in $keys) {
        if($CancellationCheck -and $checked % 128 -eq 0){& $CancellationCheck}
        $participants=$null
        if ($owners.ContainsKey($key)) {$participants=$owners[$key]}
        # Legacy layout candidates can coincide without either ever existing.
        # They conflict only with an actual output or a planned write; retain
        # absent candidates in the index so write/retirement overlaps still fail.
        if ($null -ne $participants -and $participants.Count -gt 1 -and $activeTargets.Contains($key)) {& $markOwners $owners $key 'ordinary' $message}
        $isVisible=$visibleOwners.ContainsKey($key)
        $isWrite=$writeOwners.ContainsKey($key)
        if ($isVisible -and $isWrite) {& $rejectVisibleOverlap $key $key}
        $directory=[IO.Path]::GetDirectoryName($key)
        if (-not [StringComparer]::Ordinal.Equals($lastDirectory,$directory)) {
            $lastDirectory=$directory
            $candidateParents.Clear()
            $parent=$directory
            while ($parent) {
                if ($owners.ContainsKey($parent) -or $visibleOwners.ContainsKey($parent)) {$candidateParents.Add($parent)}
                $parent=[IO.Path]::GetDirectoryName($parent)
            }
        }
        foreach ($parent in $candidateParents) {
            if ($null -ne $participants -and $owners.ContainsKey($parent) -and ($activeTargets.Contains($key) -or $activeTargets.Contains($parent))) {
                $ancestors=$owners[$parent]
                if ($participants.Count -gt 1 -or $ancestors.Count -gt 1 -or $participants[0] -ne $ancestors[0]) {
                    & $markOwners $owners $key 'ordinary' $message
                    & $markOwners $owners $parent 'ordinary' $message
                }
            }
            if ($isVisible -and $writeOwners.ContainsKey($parent)) {& $rejectVisibleOverlap $key $parent}
            if ($isWrite -and $visibleOwners.ContainsKey($parent)) {& $rejectVisibleOverlap $parent $key}
        }
        $checked++; Show-PreparationProgress 'Checking output path conflicts' $key $checked $keys.Count 'paths'
    }
    $latest=New-Object long[] $Jobs.Count;$messages=New-Object string[] $Jobs.Count
    foreach($mark in $marks.Values){
        foreach($i in $mark.Owners){
            if($mark.Sequence -gt $latest[$i]){$latest[$i]=$mark.Sequence;$messages[$i]=$mark.Message}
        }
    }
    # Preserve the previous last-applicable-event diagnostic, including jobs
    # that already had an error when their output plan entered the index.
    for($i=0;$i -lt $Jobs.Count;$i++){if($latest[$i]){$Jobs[$i].Error=$messages[$i]}}
}

function Get-PlaylistOutputPlan($Job,[string]$SourceRoot,[string]$DestinationRoot,[string]$Storage,$Media,[string]$SingleStorage='Auto') {
    if ($Storage -notin 'Auto','Zip','Loose','Folders' -or $SingleStorage -notin 'Auto','Zip','Loose','Folders') {throw 'Unknown output storage choice.'}
    # Every layout checks the previous game folder, including its hidden copy.
    # The system 5.1 worker strips NEL and NBSP at the end of a full path.
    if($Job.Stem -cmatch '[\u0085\u00A0]\z'){
        throw 'Windows PowerShell cannot preserve the final space or line break in this game folder name. Rename the game before retrying. Original kept.'
    }
    $profile=$Job.Profile
    # DOSBox Pure parses the original first keyword, including any preamble.
    if ($profile.Folder -eq 'DOS' -and $Media.MarkedCue) {
        throw ('MS-DOS CUE text must be UTF-8 without a byte-order mark for DOSBox Pure: '+$Media.MarkedCue+'. Save the CUE as UTF-8 without a byte-order mark, then retry. Original files kept.')
    }
    $isMulti=$Media.DiskNames.Count -gt 1
    # Visible single games and hidden playlist media have independent layouts.
    if (-not $isMulti) {$Storage=$SingleStorage}
    $autoLayout=$Storage -eq 'Auto'
    if ($autoLayout) {$Storage=if ($Job.Zip) {'Zip'} else {'Loose'}}
    $zipMode=$Storage -eq 'Zip'
    $looseFiles=$Storage -eq 'Loose'
    $hasPlaylist=$isMulti
    $dataFolder=$Storage -eq 'Folders'
    if ($profile.Folder -eq 'PS') {
        # Auto preserves physical names; rebuilt loose sources already use .cue.
        $cueOutputNames=@($Media.DiskNames)
        if ($autoLayout -and -not $Job.Zip) {
            $cueOutputNames=@($Job.Disks | ForEach-Object {[IO.Path]::GetFileName($_.Path)})
        }
        foreach ($cueOutputName in $cueOutputNames) {
            $extension=[IO.Path]::GetExtension($cueOutputName)
            if ($extension.Equals('.cue',[StringComparison]::OrdinalIgnoreCase) -and -not $extension.Equals('.cue',[StringComparison]::Ordinal)) {
                throw ('PlayStation CUE output filenames must use lowercase .cue for PCSX ReARMed: '+$cueOutputName+'. Rename the CUE extension to .cue, then retry. Original files kept.')
            }
        }
    }
    $relativeData=$Job.Stem
    if ($hasPlaylist) {$relativeData='.hidden/'+$Job.Stem}
    if ($zipMode) {$relativeData+='.zip'}
    $sourcePrefix=[IO.Path]::GetFullPath($SourceRoot).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if ($Job.Zip -and $zipMode -and (-not $isMulti -or $autoLayout)) {
        $sourceZip=[IO.Path]::GetFullPath($Job.Zip)
        if (-not $sourceZip.StartsWith($sourcePrefix,[StringComparison]::OrdinalIgnoreCase)) {throw 'Source ZIP is outside SRC.'}
        $relativeData=$sourceZip.Substring($sourcePrefix.Length).Replace('\','/')
        if ($isMulti) {$relativeData='.hidden/'+$relativeData}
    }
    # Supported core readers match the .zip# member marker case-sensitively.
    if ($isMulti -and $autoLayout -and $Job.Zip -and $profile.ZipMemberPlaylist -and
        -not $relativeData.EndsWith('.zip',[StringComparison]::Ordinal)) {
        throw 'Auto needs a lowercase .zip extension for ZIP-member playlists on this system. Choose ZIPs storage or rename the source extension to .zip.'
    }
    if ($isMulti -and $zipMode -and $profile.Folder -eq 'AMIGA') {
        foreach ($name in $Media.DiskNames) {
            if ($name -cmatch '[^\x00-\x7F]') {
                throw 'Onion OS PUAE requires ASCII member names for Amiga multi-disc ZIP playlists. Choose Folders or Loose files storage, or use ASCII names inside the ZIP. Original kept.'
            }
        }
    }
    # VICE replaces non-ASCII ZIP entry bytes without updating member selectors.
    if ($isMulti -and $zipMode -and $profile.Folder -in 'COMMODORE','VIC20') {
        foreach ($name in $Media.DiskNames) {
            if ($name -cmatch '[^\x00-\x7F]') {
                throw 'ZIP-member playlists for COMMODORE and VIC20 require ASCII member names because VICE renames non-ASCII ZIP entries. Choose Folders or Loose files storage, or rename the archive members to ASCII.'
            }
            # VICE drops the directory after converting an explicit NIB/NBZ member.
            if ($name.Contains('/') -and ([IO.Path]::GetExtension($name) -in '.nib','.nbz')) {
                throw 'VICE cannot select NIB/NBZ images in ZIP subfolders. Choose Folders or Loose files storage, or place those members at the ZIP root.'
            }
        }
    }
    $flatBase=([string][IO.Path]::GetDirectoryName($Job.Stem.Replace('/',[IO.Path]::DirectorySeparatorChar))).Replace('\','/')
    if ($flatBase) {$flatBase+='/'}
    $flatBase='.hidden/'+$flatBase
    $flatWrites=New-Object 'System.Collections.Generic.List[object]'
    $members=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $Media.ContentNames) {
        Assert-RelativeName $name
        if (-not $members.Add($name)) {continue}
        $relative=$flatBase+$name
        Assert-RelativeName $relative
        $flatWrites.Add([pscustomobject]@{Destination=(Join-Path $DestinationRoot $relative.Replace('/',[IO.Path]::DirectorySeparatorChar));Folder=$false;Role='Data';MemberName=$name})
    }
    # Keep exact source-derived paths available when switching away from Auto.
    # They authorize only known media, never arbitrary old playlist references.
    $preservedWrites=@();$preservedZipPath='';$preservedLines=@()
    if ($Job.Zip) {
        $sourceZip=[IO.Path]::GetFullPath($Job.Zip)
        if (-not $sourceZip.StartsWith($sourcePrefix,[StringComparison]::OrdinalIgnoreCase)) {throw 'Source ZIP is outside SRC.'}
        $preservedZipPath=Join-Path $DestinationRoot ('.hidden/'+$sourceZip.Substring($sourcePrefix.Length)).Replace('/',[IO.Path]::DirectorySeparatorChar)
    } else {
        try {$preservedWrites=@(Get-PreservedMediaWrites $Job $Media $SourceRoot $DestinationRoot)}
        catch {if ($autoLayout) {throw}}
    }
    if ($preservedZipPath -or $preservedWrites.Count) {
        try {$preservedLines=@(Get-PreservedPlaylistLines $Media.DiskNames $Job.Stem $DestinationRoot $preservedWrites $preservedZipPath)}
        catch {if ($isMulti -and $autoLayout) {throw}}
    }
    Assert-RelativeName $relativeData
    $dataPath=Join-Path $DestinationRoot $relativeData.Replace('/',[IO.Path]::DirectorySeparatorChar)
    $m3uPath=Join-Path $DestinationRoot ($Job.Stem+$profile.Playlist).Replace('/',[IO.Path]::DirectorySeparatorChar)
    if ($looseFiles) {
        if ($flatWrites.Count -eq 0) {throw 'No files were found for loose output.'}
        $dataWrites=@($flatWrites.ToArray())
        if ($autoLayout) {
            $dataWrites=@($preservedWrites)
            if (-not $isMulti) {
                $hiddenPrefix=(Join-Path $DestinationRoot '.hidden')+[IO.Path]::DirectorySeparatorChar
                $dataWrites=@(foreach ($write in $preservedWrites) {
                    $relative=$write.Destination.Substring($hiddenPrefix.Length)
                    [pscustomobject]@{
                        Destination=(Join-Path $DestinationRoot $relative);Folder=$false;Role='Data';MemberName=$write.MemberName
                        SourcePath=$write.SourcePath;SourceRelativePath=$write.SourceRelativePath;StageName=$write.StageName;Playable=$write.Playable
                    }
                })
            }
        } elseif (-not $isMulti) {
            # Visible loose files share the collection folder, not a new game folder.
            # Historical flat ownership remains in .hidden via FlatDataWrites.
            $visibleBase=$flatBase.Substring('.hidden/'.Length)
            $dataWrites=@(foreach ($write in $flatWrites) {
                $relative=$visibleBase+$write.MemberName
                [pscustomobject]@{Destination=(Join-Path $DestinationRoot $relative.Replace('/',[IO.Path]::DirectorySeparatorChar));Folder=$false;Role='Data';MemberName=$write.MemberName}
            })
        }
        $dataPath=$dataWrites[0].Destination
        # Array.IndexOf uses ordinal string equality. PowerShell containment can
        # equate a companion's extension with a playable one across a soft hyphen.
        if ($Job.Zip -and [Array]::IndexOf([string[]]$Media.DiskNames,[string]$dataWrites[0].MemberName) -lt 0) {
            # Preserve archive write order and report the first playable member.
            $playableNames=[Collections.Generic.HashSet[string]]::new([string[]]$Media.DiskNames,[StringComparer]::Ordinal)
            foreach ($write in $dataWrites) {
                if ($playableNames.Contains($write.MemberName)) {$dataPath=$write.Destination;break}
            }
        }
        $relativeData=$dataPath.Substring($DestinationRoot.TrimEnd('\','/').Length+1).Replace('\','/')
    } else {
        $dataWrites=@([pscustomobject]@{Destination=$dataPath;Folder=$dataFolder;Role='Data';MemberName=$null})
    }
    $dataTargets=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $dataParents=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($write in $dataWrites){
        [void]$dataTargets.Add($write.Destination)
        $parent=[IO.Path]::GetDirectoryName($write.Destination)
        while($parent -and $parent.Length -ge $DestinationRoot.TrimEnd('\','/').Length){
            if(-not $dataParents.Add($parent)){break}
            $parent=[IO.Path]::GetDirectoryName($parent)
        }
    }
    $retired=New-Object 'System.Collections.Generic.List[object]'
    if (-not $hasPlaylist) {$retired.Add([pscustomobject]@{Destination=$m3uPath;Folder=$false})}
    foreach ($suffix in '', '.zip') {
        $oldPath=Join-Path $DestinationRoot ('.hidden/'+$Job.Stem+$suffix).Replace('/',[IO.Path]::DirectorySeparatorChar)
        if (-not $dataTargets.Contains($oldPath) -and -not $dataParents.Contains($oldPath)) {$retired.Add([pscustomobject]@{Destination=$oldPath;Folder=($suffix -eq '')})}
    }
    $lines=@();$playlistText=$null
    if ($hasPlaylist) {
        if ($autoLayout) {$lines=@($preservedLines)}
        else {$lines=@(Get-PlaylistLines $Media.DiskNames $Job.Stem $zipMode $looseFiles)}
        $playlistText=Get-GeneratedPlaylistText $lines
        # PUAE and VICE keep only twenty images in their disk-control storage.
        # Text-resource limits alone do not ensure every planned disc is retained.
        if ($profile.Folder -in 'AMIGA','COMMODORE','VIC20' -and $Media.DiskNames.Count -gt 20) {
            throw 'This system supports at most 20 media entries per playlist. Split this set into smaller playlists. Original kept.'
        }
        if ($profile.Folder -eq 'PS' -and $Media.DiskNames.Count -gt 8) {
            throw 'PlayStation supports at most 8 media entries per playlist with PCSX ReARMed. Split this set into smaller playlists. Original kept.'
        }
        if ($profile.Folder -eq 'MSX' -and $Media.DiskNames.Count -gt 10) {
            throw 'MSX supports at most 10 media entries per playlist with blueMSX. Split this set into smaller playlists. Original kept.'
        }
        if ($profile.Folder -eq 'SEGACD' -and $Media.DiskNames.Count -gt 8) {
            throw 'Sega CD supports at most 8 media entries per playlist with PicoDrive. Split this set into smaller playlists. Original kept.'
        }
    }
    $flatLines=@(Get-PlaylistLines $Media.DiskNames $Job.Stem $false $true)
    $writes=@($dataWrites)
    if ($hasPlaylist) {$writes+=[pscustomobject]@{Destination=$m3uPath;Folder=$false;Role='Playlist';MemberName=$null}}
    $visible=New-Object 'System.Collections.Generic.List[object]'
    $seen=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $relativeCandidates=[Collections.Generic.List[string]]::new()
    $relativeCandidates.Add($Job.Stem);$relativeCandidates.Add($Job.Stem+'.zip')
    foreach ($ext in $profile.Extensions) {$relativeCandidates.Add($Job.Stem+$ext)}
    if (-not $Job.Zip) {
        $sourcePrefixLength=$SourceRoot.TrimEnd('\','/').Length+1
        foreach ($disk in $Job.Disks) {$relativeCandidates.Add($disk.Path.Substring($sourcePrefixLength).Replace('\','/'))}
    }
    foreach ($relative in $relativeCandidates) {
        $candidate=Join-Path $DestinationRoot $relative.Replace('/',[IO.Path]::DirectorySeparatorChar)
        if ($dataTargets.Contains($candidate) -or $dataParents.Contains($candidate)) {continue}
        if ($dataFolder -and $candidate.StartsWith($dataPath+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {continue}
        if ($seen.Add($candidate)) {$visible.Add([pscustomobject]@{Destination=$candidate;Folder=($relative -eq $Job.Stem)})}
    }
    $plan=[pscustomobject]@{DiskNames=$Media.DiskNames;ContentNames=$Media.ContentNames;IsMulti=$isMulti;ZipMode=$zipMode;
        Storage=$Storage;LooseFiles=$looseFiles;PreserveZip=($zipMode -and [bool]$Job.Zip);PreserveLoose=($autoLayout -and -not $Job.Zip);DataWrites=$dataWrites;
        HasPlaylist=$hasPlaylist;
        PlaylistLines=$lines;PlaylistText=$playlistText;FlatPlaylistLines=$flatLines;FlatDataWrites=@($flatWrites.ToArray());
        PreservedPlaylistLines=$preservedLines;PreservedDataWrites=$preservedWrites;PreservedZipPath=$preservedZipPath;
        DataFolder=$dataFolder;RelativeData=$relativeData;DataPath=$dataPath;M3uPath=$m3uPath;
        Stem=$Job.Stem;Root=$DestinationRoot;Writes=$writes;Retired=@();VisibleCandidates=$visible.ToArray()}
    # Only an owning playlist can authorize retirement of old loose media.
    # Unknown side files and outputs with changed names are left alone.
    $writeTargets=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($write in $writes) {[void]$writeTargets.Add($write.Destination)}
    if (Test-Path -LiteralPath $m3uPath -PathType Leaf) {
        $owned=@{}
        try {$owned=Get-PlaylistOwnedMedia $m3uPath $Job.Stem $DestinationRoot $plan} catch {
            # Ownership is checked after an overwrite choice. Skip never needs
            # to parse or validate an unrelated existing playlist.
        }
        $folderTargets=@(@($writes)+@($retired.ToArray()) | Where-Object {$_.Folder})
        $retiredTargets=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($old in $retired) {[void]$retiredTargets.Add($old.Destination)}
        foreach ($old in (@($flatWrites.ToArray())+@($preservedWrites))) {
            if ($writeTargets.Contains($old.Destination) -or $retiredTargets.Contains($old.Destination) -or -not $owned.ContainsKey($old.Destination)) {continue}
            $covered=$false
            foreach ($target in $folderTargets) {
                if ($old.Destination.StartsWith($target.Destination+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {$covered=$true;break}
            }
            if (-not $covered) {
                $retired.Add([pscustomobject]@{Destination=$old.Destination;Folder=$false})
                [void]$retiredTargets.Add($old.Destination)
            }
        }
    }
    $plan.Retired=@($retired.ToArray() | Where-Object {-not $writeTargets.Contains($_.Destination)})
    return $plan
}

function Get-PlaylistOwnedMedia([string]$Path,[string]$Stem,[string]$Root,$Plan=$null) {
    $owned=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {return $owned}
    $extensions=[Collections.Generic.HashSet[string]]::new([string[]]@($script:DiskExtensions),[StringComparer]::OrdinalIgnoreCase)
    $utf8Preamble=$false;$lines=Read-PlaylistLines $Path -Utf8Preamble ([ref]$utf8Preamble)
    $depth=@($Stem.Split('/')).Count-1
    $prefix=('../'*$depth)+'.hidden/'+$Stem
    $references=New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $knownFiles=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    if ($Plan) {
        $layouts=@([pscustomobject]@{Lines=$Plan.FlatPlaylistLines;Writes=$Plan.FlatDataWrites;ZipPath=''})
        if ($Plan.PSObject.Properties['PreservedPlaylistLines']) {
            $layouts+=[pscustomobject]@{Lines=$Plan.PreservedPlaylistLines;Writes=$Plan.PreservedDataWrites;ZipPath=$Plan.PreservedZipPath}
        }
        foreach ($layout in $layouts) {
            $members=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($item in $layout.Writes) {
                if (-not $item.PSObject.Properties['Playable'] -or $item.Playable) {$members[$item.MemberName]=$item.Destination}
                $knownFiles[$item.Destination]=$item.MemberName
            }
            for ($i=0;$i -lt $layout.Lines.Count;$i++) {
                $member=$Plan.DiskNames[$i]
                $target=$layout.ZipPath;if (-not $target) {$target=$members[$member]}
                $references[$layout.Lines[$i]]=[pscustomobject]@{Destination=$target;MemberName=$member;Archive=[bool]$layout.ZipPath}
            }
        }
    }
    Assert-OwnedPlaylist $Path $Stem $lines @($references.Keys) -Utf8Preamble:$utf8Preamble
    $looseMedia=New-Object 'System.Collections.Generic.List[object]'
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) {continue}
        if ($references.ContainsKey($line)) {
            $reference=$references[$line];$member=$reference.MemberName;$target=$reference.Destination
            if (-not $extensions.Contains([IO.Path]::GetExtension($member))) {throw 'Existing loose playlist references media outside the selected system profile; output left alone.'}
            if (-not $owned.ContainsKey($target)) {$owned[$target]=[Collections.Generic.List[string]]::new()}
            $owned[$target].Add($member)
            if (-not $reference.Archive) {$looseMedia.Add($reference)}
            # A preserved file may also be part of the legacy per-game folder.
            # Keep that container ownership only for its normal exact stem;
            # replacement still verifies every file before retiring the folder.
            if ($reference.Archive -or -not $line.StartsWith($prefix+'/',[StringComparison]::Ordinal)) {continue}
        }
        $suffix='';$offset=$prefix.Length+1
        if ($line.StartsWith($prefix+'.zip#',[StringComparison]::Ordinal)) {$suffix='.zip';$offset=$prefix.Length+5}
        $target=Join-Path $Root ('.hidden/'+$Stem+$suffix).Replace('/',[IO.Path]::DirectorySeparatorChar)
        if (-not $owned.ContainsKey($target)) {$owned[$target]=[Collections.Generic.List[string]]::new()}
        $member=$line.Substring($offset)
        if (-not $extensions.Contains([IO.Path]::GetExtension($member))) {throw 'Existing playlist references media outside the selected system profile; output left alone.'}
        $owned[$target].Add($member)
    }
    foreach ($reference in $looseMedia) {
        $companions=[Collections.Generic.List[string]]::new()
        $companions.Add([IO.Path]::ChangeExtension($reference.Destination,'.sbi'))
        if ([IO.Path]::GetExtension($reference.MemberName) -eq '.cue' -and (Test-Path -LiteralPath $reference.Destination -PathType Leaf)) {
            $parent=[IO.Path]::GetDirectoryName($reference.Destination)
            foreach ($track in @(Get-CueFiles $reference.Destination)) {
                $companions.Add([IO.Path]::GetFullPath((Join-Path $parent $track.Replace('/',[IO.Path]::DirectorySeparatorChar))))
            }
        }
        foreach ($target in $companions) {
            if ($knownFiles.ContainsKey($target)) {
                $owned[$target]=[Collections.Generic.List[string]]::new()
                $owned[$target].Add($knownFiles[$target])
            }
        }
    }
    foreach ($target in @($owned.Keys)) {$owned[$target]=$owned[$target].ToArray()}
    return $owned
}

function New-PlaylistReferenceIndex([string]$Root) {
    # Explicit batch lifetime, never a module/global cache. Cached descriptors
    # remain read-locked; names and links are inventoried again on every check.
    # Match Windows path identity without merging distinct Unicode spellings.
    # Hashtable preserves the existing void Remove/Clear return contract.
    return [pscustomobject]@{Root=[IO.Path]::GetFullPath($Root).TrimEnd('\','/');
        Playlists=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));
        Cues=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));StandaloneCues=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));
        Exact=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));
        Folders=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));
        Guarded=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));
        MaximumDescriptors=4096;MaximumReferences=100000;MaximumReferenceCharacters=16777216;ReferenceCount=0;ReferenceCharacters=0;LimitReached=$false;Disabled=$false;Closed=$false}
}

function Assert-PlaylistReferenceCapacity($Index,[int]$AdditionalDescriptors) {
    if($Index.Playlists.Count+$Index.Cues.Count+$AdditionalDescriptors -gt $Index.MaximumDescriptors){
        $Index.LimitReached=$true;throw 'Playlist reference cache descriptor budget reached.'
    }
}

function Add-PlaylistReferenceKey($Index,$Entry,[string]$Kind,[string]$Path) {
    if($Entry.$Kind.Add($Path)){
        $Entry.ReferenceCount++;$Entry.ReferenceCharacters+=$Path.Length
        if($Index.ReferenceCount+$Entry.ReferenceCount -gt $Index.MaximumReferences -or
           $Index.ReferenceCharacters+$Entry.ReferenceCharacters -gt $Index.MaximumReferenceCharacters){
            $Index.LimitReached=$true;throw 'Playlist reference cache memory budget reached.'
        }
    }
}

function Open-PlaylistReferenceDescriptor([string]$Path,[string]$Root) {
    Assert-SourcePolicyPath $Path $Root
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::OpenReadForPublication($Path)
}

function Close-PlaylistReferenceDescriptor($Descriptor) {
    if($Descriptor){$Descriptor.Dispose()}
}

function New-PlaylistReferenceTargets([object[]]$Targets) {
    $result=[pscustomobject]@{Exact=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase));Folders=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase))}
    foreach($target in $Targets){[void]$result.Exact.Add($target.Destination);if($target.Folder){[void]$result.Folders.Add($target.Destination)}}
    return $result
}

function Test-PlaylistReferenceTarget([string]$Path,$Targets) {
    if($null -eq $Targets){return $false}
    if($Targets.Exact.Contains($Path)){return $true}
    if(-not $Targets.Folders.Count){return $false}
    $parent=[IO.Path]::GetDirectoryName($Path)
    while($parent){if($Targets.Folders.Contains($parent)){return $true};$parent=[IO.Path]::GetDirectoryName($parent)}
    return $false
}

function Get-PlaylistCueDependencies([string]$Path,[string]$Root) {
    Assert-PlainOutputParents $Path $Root
    if((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'A linked CUE prevents checking output ownership; outputs left alone.'}
    foreach($track in @(Get-CueFiles $Path)){
        $full=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetDirectoryName($Path)) $track.Replace('/',[IO.Path]::DirectorySeparatorChar)))
        Assert-PlainOutputParents $full $Root
        if((Test-Path -LiteralPath $full) -and ((Get-Item -LiteralPath $full -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'A linked CUE track prevents checking output ownership; outputs left alone.'}
        $full
    }
}

function Get-PlaylistIndexedCue($Index,[string]$Path,[int]$PendingDescriptors=0) {
    if(-not $Index.Cues.ContainsKey($Path)){
        Assert-PlaylistReferenceCapacity $Index (1+$PendingDescriptors)
        $cue=[pscustomobject]@{Descriptor=$null;Tracks=@();Users=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase))}
        $registered=$false
        try{
            if(Test-Path -LiteralPath $Path -PathType Leaf){
                $cue.Descriptor=Open-PlaylistReferenceDescriptor $Path $Index.Root
                $cue.Tracks=@(Get-PlaylistCueDependencies $Path $Index.Root)
            }
            $Index.Cues[$Path]=$cue
            $registered=$true
        }finally{if(-not $registered){Close-PlaylistReferenceDescriptor $cue.Descriptor}}
    }
    return $Index.Cues[$Path]
}

function Remove-StandaloneCueReference($Index,[string]$Path) {
    if(-not $Index.StandaloneCues.ContainsKey($Path)){return}
    $entry=$Index.StandaloneCues[$Path]
    foreach($kind in 'Exact','Folders','Guarded'){
        foreach($key in $entry.$kind){
            [void]$Index.$kind[$key].Remove($Path)
            if(-not $Index.$kind[$key].Count){$Index.$kind.Remove($key)}
        }
    }
    $Index.ReferenceCount-=$entry.ReferenceCount;$Index.ReferenceCharacters-=$entry.ReferenceCharacters
    $Index.StandaloneCues.Remove($Path)
    if($Index.Cues.ContainsKey($Path) -and -not $Index.Cues[$Path].Users.Count){Close-PlaylistReferenceDescriptor $Index.Cues[$Path].Descriptor;$Index.Cues.Remove($Path)}
}

function Add-StandaloneCueReference($Index,[string]$Path) {
    $entry=[pscustomobject]@{ReferenceCount=0;ReferenceCharacters=0;Exact=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase));Folders=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase));Guarded=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase))}
    try{
        $cue=Get-PlaylistIndexedCue $Index $Path
        Add-PlaylistReferenceKey $Index $entry Guarded $Path
        foreach($track in $cue.Tracks){
            Add-PlaylistReferenceKey $Index $entry Exact $track;Add-PlaylistReferenceKey $Index $entry Guarded $track
            $parent=[IO.Path]::GetDirectoryName($track)
            while($parent){Add-PlaylistReferenceKey $Index $entry Folders $parent;$parent=[IO.Path]::GetDirectoryName($parent)}
        }
        foreach($kind in 'Exact','Folders','Guarded'){
            foreach($key in $entry.$kind){
                if(-not $Index.$kind.ContainsKey($key)){$Index.$kind[$key]=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)}
                [void]$Index.$kind[$key].Add($Path)
            }
        }
        $Index.StandaloneCues[$Path]=$entry
        $Index.ReferenceCount+=$entry.ReferenceCount;$Index.ReferenceCharacters+=$entry.ReferenceCharacters
    }catch{
        if($Index.Cues.ContainsKey($Path) -and -not $Index.Cues[$Path].Users.Count){Close-PlaylistReferenceDescriptor $Index.Cues[$Path].Descriptor;$Index.Cues.Remove($Path)}
        throw
    }
}

function Remove-PlaylistReferenceEntry($Index,[string]$Path) {
    if(-not $Index.Playlists.ContainsKey($Path)){return}
    $entry=$Index.Playlists[$Path]
    foreach($kind in 'Exact','Folders','Guarded'){
        foreach($key in $entry.$kind){
            [void]$Index.$kind[$key].Remove($Path)
            if(-not $Index.$kind[$key].Count){$Index.$kind.Remove($key)}
        }
    }
    foreach($cue in $entry.Cues){
        if($Index.Cues.ContainsKey($cue)){
            [void]$Index.Cues[$cue].Users.Remove($Path)
            if(-not $Index.Cues[$cue].Users.Count -and -not $Index.StandaloneCues.ContainsKey($cue)){Close-PlaylistReferenceDescriptor $Index.Cues[$cue].Descriptor;$Index.Cues.Remove($cue)}
        }
    }
    $Index.ReferenceCount-=$entry.ReferenceCount;$Index.ReferenceCharacters-=$entry.ReferenceCharacters
    $Index.Playlists.Remove($Path)
    Close-PlaylistReferenceDescriptor $entry.Descriptor
}

function Reset-PlaylistReferenceIndexTargets($Index,[object[]]$Targets) {
    if($null -eq $Index -or $Index.Disabled){return}
    if($Index.Closed){throw 'Playlist reference index is closed.'}
    # Release only the paths about to change, including descendants of retired
    # folders. The next check opens their new bytes and reconstructs references.
    $exact=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $folders=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($target in $Targets){
        [void]$exact.Add($target.Destination)
        if($target.Folder){[void]$folders.Add($target.Destination.TrimEnd('\','/'))}
    }
    $affected=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $separator=[IO.Path]::DirectorySeparatorChar
    foreach($entries in $Index.Playlists,$Index.Cues){
        foreach($path in $entries.Keys){
            if($exact.Contains($path)){[void]$affected.Add($path);continue}
            if(-not $folders.Count){continue}
            for($end=$path.LastIndexOf($separator);$end -ge 0;$end=$path.LastIndexOf($separator,$end-1)){
                if($folders.Contains($path.Substring(0,$end))){[void]$affected.Add($path);break}
                if($end -eq 0){break}
            }
        }
    }
    foreach($path in $affected){
        if($Index.Cues.ContainsKey($path)){
            $cue=$Index.Cues[$path]
            foreach($owner in @($cue.Users)){Remove-PlaylistReferenceEntry $Index $owner}
            Remove-StandaloneCueReference $Index $path
            if($Index.Cues.ContainsKey($path)){Close-PlaylistReferenceDescriptor $Index.Cues[$path].Descriptor;$Index.Cues.Remove($path)}
        }
        Remove-PlaylistReferenceEntry $Index $path
    }
}

function Close-PlaylistReferenceIndex($Index) {
    if($null -eq $Index -or $Index.Closed){return}
    $Index.Closed=$true
    $failure=$null
    try {
        foreach($entry in @($Index.Playlists.Values)+@($Index.Cues.Values)){
            try {Close-PlaylistReferenceDescriptor $entry.Descriptor}
            catch {if($null -eq $failure){$failure=$_}}
        }
    } finally {
        foreach($kind in 'Playlists','Cues','StandaloneCues','Exact','Folders','Guarded'){$Index.$kind.Clear()}
        $Index.ReferenceCount=0;$Index.ReferenceCharacters=0
    }
    if($failure){throw $failure}
}

function Add-PlaylistReferenceEntry($Index,[string]$Path) {
    $entry=[pscustomobject]@{Descriptor=$null;ReferenceCount=0;ReferenceCharacters=0;Exact=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase));Folders=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase));Guarded=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase));Cues=([Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase))}
    $registered=$false
    try {
        Assert-PlaylistReferenceCapacity $Index 1
        $entry.Descriptor=Open-PlaylistReferenceDescriptor $Path $Index.Root
        $referenceBudget=New-OptiPlaylistReferenceBudget;$utf8Preamble=$false;$lineNumber=0
        foreach($line in (Read-PlaylistLines $Path -Utf8Preamble ([ref]$utf8Preamble))){
            $literalPreamble=$utf8Preamble -and $lineNumber -eq 0;$lineNumber++
            foreach($candidate in (Get-OptiPlaylistGuardCandidates $line $referenceBudget -Utf8Preamble:$literalPreamble -EmptyLabelError 'An existing playlist has a label without a filename; output kept.')){
                $candidate=$candidate.Replace('\',[IO.Path]::DirectorySeparatorChar).Replace('/',[IO.Path]::DirectorySeparatorChar)
                if($candidate.StartsWith('\\?\',[StringComparison]::Ordinal) -or $candidate.StartsWith('\\.\',[StringComparison]::Ordinal)){throw 'An existing playlist has an unsupported device path; output kept.'}
                $colon=$candidate.IndexOf(':');if($colon -ge 0 -and ($colon -ne 1 -or $candidate.IndexOf(':',2) -ge 0)){throw 'An existing playlist has an unsupported stream or path syntax; output kept.'}
                try {
                    if($candidate.StartsWith('\',[StringComparison]::Ordinal) -and -not $candidate.StartsWith('\\',[StringComparison]::Ordinal)){$full=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetPathRoot($Path),$candidate.TrimStart('\')))}
                    elseif([IO.Path]::IsPathRooted($candidate)){$full=[IO.Path]::GetFullPath($candidate)}
                    else{$full=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($Path),$candidate))}
                } catch {throw ('Cannot verify an existing playlist reference: '+$Path)}
                Add-PlaylistReferenceKey $Index $entry Exact $full
                if([IO.Path]::GetExtension($full) -eq '.cue'){
                    if(-not $full.StartsWith($Index.Root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw ('An existing playlist references a CUE outside DST: '+$Path+'. Output left alone; use a separate DST.')}
                    # A literal Game.zip#Disc.cue candidate may instead name an
                    # archive member. Follow it only if that literal file exists;
                    # the archive-prefix candidate still protects its container.
                    if($candidate.Contains('#') -and -not (Test-Path -LiteralPath $full -PathType Leaf)){continue}
                    Add-PlaylistReferenceKey $Index $entry Cues $full
                    $null=Get-PlaylistIndexedCue $Index $full 1
                    Add-PlaylistReferenceKey $Index $entry Guarded $full
                    foreach($track in $Index.Cues[$full].Tracks){Add-PlaylistReferenceKey $Index $entry Exact $track;Add-PlaylistReferenceKey $Index $entry Guarded $track}
                }
            }
        }
        foreach($dependency in $entry.Exact){
            $parent=[IO.Path]::GetDirectoryName($dependency)
            while($parent){Add-PlaylistReferenceKey $Index $entry Folders $parent;$parent=[IO.Path]::GetDirectoryName($parent)}
        }
        foreach($kind in 'Exact','Folders','Guarded'){
            foreach($key in $entry.$kind){
                if(-not $Index.$kind.ContainsKey($key)){$Index.$kind[$key]=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)}
                [void]$Index.$kind[$key].Add($Path)
            }
        }
        foreach($cue in $entry.Cues){[void]$Index.Cues[$cue].Users.Add($Path)}
        $Index.Playlists[$Path]=$entry
        $Index.ReferenceCount+=$entry.ReferenceCount;$Index.ReferenceCharacters+=$entry.ReferenceCharacters
        $registered=$true
    } finally {
        # Engine Stop bypasses catch while descriptor parsing still owns a lease.
        if(-not $registered){
            Close-PlaylistReferenceDescriptor $entry.Descriptor
            foreach($cuePath in @($Index.Cues.Keys)){
                if(-not $Index.Cues[$cuePath].Users.Count -and -not $Index.StandaloneCues.ContainsKey($cuePath)){Close-PlaylistReferenceDescriptor $Index.Cues[$cuePath].Descriptor;$Index.Cues.Remove($cuePath)}
            }
        }
    }
}

function Update-PlaylistReferenceIndex($Index,[string]$OwnPlaylist,$ReplacedTargets=$null,$PrivateTargets=$null) {
    if($Index.Closed){throw 'Playlist reference index is closed.'}
    $playlists=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $cueFiles=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $links=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $pending=[Collections.Generic.Stack[string]]::new();$pending.Push($Index.Root);$count=0
    # Directory metadata or a watcher cannot prove that no new foreign playlist
    # appeared. Keep this fresh traversal, including links and hidden folders.
    while($pending.Count){
        $directory=$pending.Pop();Assert-PlainOutputParents ([IO.Path]::Combine($directory,'_')) $Index.Root
        foreach($file in [IO.DirectoryInfo]::new($directory).GetFileSystemInfos()){
            if(++$count -gt 100000){throw 'Output ownership inspection exceeds its entry limit.'}
            # Exact includes private files and folders. Prune a private folder
            # before pushing it, so its children are never in this traversal.
            # Replaced CUEs below still need the separate ancestor test.
            if($PrivateTargets -and $PrivateTargets.Exact.Contains($file.FullName)){continue}
            $folder=[bool]($file.Attributes -band [IO.FileAttributes]::Directory)
            if($file.Attributes -band [IO.FileAttributes]::ReparsePoint){
                if($folder -or $file.Extension -in '.m3u','.m3u8','.cue'){throw 'An output link prevents checking playlist or CUE ownership. Output left alone.'}
                [void]$links.Add($file.FullName);continue
            }
            if($folder){$pending.Push($file.FullName);continue}
            if($file.Extension -in '.m3u','.m3u8'){[void]$playlists.Add($file.FullName)}
            elseif($file.Extension -eq '.cue'){[void]$cueFiles.Add($file.FullName)}
        }
    }
    foreach($path in @($Index.Playlists.Keys)){if(-not $playlists.Contains($path)){Remove-PlaylistReferenceEntry $Index $path}}
    foreach($path in @($Index.StandaloneCues.Keys)){
        if(-not $cueFiles.Contains($path) -or (Test-PlaylistReferenceTarget $path $ReplacedTargets)){Remove-StandaloneCueReference $Index $path}
    }
    foreach($path in @($Index.Cues.Keys)){
        # A reference to a missing CUE must gain its tracks when that CUE appears.
        if(-not $Index.Cues[$path].Descriptor -and $cueFiles.Contains($path)){
            foreach($owner in @($Index.Cues[$path].Users)){Remove-PlaylistReferenceEntry $Index $owner}
            $Index.Cues.Remove($path)
        }
    }
    foreach($path in $playlists){
        if(-not $path.Equals($OwnPlaylist,[StringComparison]::OrdinalIgnoreCase) -and -not $Index.Playlists.ContainsKey($path)){Add-PlaylistReferenceEntry $Index $path}
    }
    foreach($path in $cueFiles){
        # Only a descriptor actually replaced by this transaction is exempt.
        # Its foreign playlist users, if any, retain their separate ownership.
        # Retained descriptors passed this refresh's replacement check above.
        if(-not $Index.StandaloneCues.ContainsKey($path) -and -not (Test-PlaylistReferenceTarget $path $ReplacedTargets)){Add-StandaloneCueReference $Index $path}
    }
    foreach($path in $links){
        if($Index.Guarded.ContainsKey($path)){
            foreach($owner in $Index.Guarded[$path]){if(-not $owner.Equals($OwnPlaylist,[StringComparison]::OrdinalIgnoreCase)){throw 'A linked CUE or CUE track prevents checking another playlist dependency; outputs left alone.'}}
        }
    }
}

function Assert-NoForeignPlaylistReferences($Plan,[object[]]$Targets,$ReferenceIndex=$null,[switch]$ProtectedPublication,[object[]]$PrivateTargets=@()) {
    # Captured DOS names remain references to the previous output while its
    # ordinary pathname is absent. Folder aliases protect every old descendant.
    $Targets=@(Get-SourcePolicyPublicationTargets $Targets)
    $existing=@($Targets)
    if(-not $ProtectedPublication){$existing=@($Targets | Where-Object {Test-Path -LiteralPath $_.Destination})}
    if ($existing.Count -eq 0) {return}
    if($ProtectedPublication -and ($null -eq $ReferenceIndex -or $ReferenceIndex.Disabled -or $ReferenceIndex.Closed)){throw 'Output ownership could not remain protected through publication. Split the destination collection into smaller batches or use a separate DST; previous output kept.'}
    $replacedTargets=New-PlaylistReferenceTargets $Targets
    $privatePaths=$null
    if($ProtectedPublication){$privatePaths=New-PlaylistReferenceTargets $PrivateTargets}
    if($null -ne $ReferenceIndex -and -not $ReferenceIndex.Disabled){
        if(-not $ReferenceIndex.Root.Equals([IO.Path]::GetFullPath($Plan.Root).TrimEnd('\','/'),[StringComparison]::OrdinalIgnoreCase)){throw 'Playlist reference index belongs to a different destination.'}
        try {Update-PlaylistReferenceIndex $ReferenceIndex $Plan.M3uPath $replacedTargets $privatePaths}
        catch {
            if(-not $ReferenceIndex.LimitReached){throw}
            # Retained handles, keys, and path text are bounded. Large trees
            # keep the original scanner for the remainder of this batch.
            Close-PlaylistReferenceIndex $ReferenceIndex;$ReferenceIndex.Disabled=$true
            if($ProtectedPublication){throw 'Output ownership exceeds its protected descriptor budget. Split the destination collection into smaller batches or use a separate DST; previous output kept.'}
        }
        if(-not $ReferenceIndex.Disabled){
            foreach($target in $existing){
                $tables=@($ReferenceIndex.Exact);if($target.Folder){$tables+=,$ReferenceIndex.Folders}
                foreach($table in $tables){
                    if($table.ContainsKey($target.Destination)){
                        $cueOwner=$null
                        foreach($owner in $table[$target.Destination]){
                            if($owner.Equals($Plan.M3uPath,[StringComparison]::OrdinalIgnoreCase)){continue}
                            if($ReferenceIndex.StandaloneCues.ContainsKey($owner)){$cueOwner=$owner;continue}
                            throw ('Another playlist uses this output: '+$owner+'. Output left alone; use a separate DST.')
                        }
                        if($cueOwner){throw ('Another CUE uses this output: '+$cueOwner+'. Output left alone; use a separate DST.')}
                    }
                }
            }
            return
        }
    }
    $exactTargets=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $folderTargets=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($target in $existing){[void]$exactTargets.Add($target.Destination);if($target.Folder){[void]$folderTargets.Add($target.Destination)}}
    $pending=New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($Plan.Root);$count=0
    while ($pending.Count -gt 0) {
        foreach ($file in @(Get-ChildItem -LiteralPath $pending.Pop() -Force)) {
            if(++$count -gt 100000){throw 'Output ownership inspection exceeds its entry limit.'}
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                if ($file.PSIsContainer -or $file.Extension -in '.m3u','.m3u8','.cue') {throw 'An output link prevents checking playlist or CUE ownership. Output left alone.'}
                continue
            }
            if ($file.PSIsContainer) {$pending.Push($file.FullName);continue}
            if($file.Extension -eq '.cue'){
                if(Test-PlaylistReferenceTarget $file.FullName $replacedTargets){continue}
                foreach($dependency in @(Get-PlaylistCueDependencies $file.FullName $Plan.Root)){
                    $used=$exactTargets.Contains($dependency);$parent=[IO.Path]::GetDirectoryName($dependency)
                    while(-not $used -and $parent){$used=$folderTargets.Contains($parent);$parent=[IO.Path]::GetDirectoryName($parent)}
                    if($used){throw ('Another CUE uses this output: '+$file.FullName+'. Output left alone; use a separate DST.')}
                }
                continue
            }
            if ($file.Extension -notin '.m3u','.m3u8' -or $file.FullName.Equals($Plan.M3uPath,[StringComparison]::OrdinalIgnoreCase)) {continue}
            $referenceBudget=New-OptiPlaylistReferenceBudget;$utf8Preamble=$false;$lineNumber=0
            foreach ($line in (Read-PlaylistLines $file.FullName -Utf8Preamble ([ref]$utf8Preamble))) {
                $literalPreamble=$utf8Preamble -and $lineNumber -eq 0;$lineNumber++
                foreach($candidate in (Get-OptiPlaylistGuardCandidates $line $referenceBudget -Utf8Preamble:$literalPreamble -EmptyLabelError 'An existing playlist has a label without a filename; output kept.')){
                    $candidate=$candidate.Replace('\',[IO.Path]::DirectorySeparatorChar).Replace('/',[IO.Path]::DirectorySeparatorChar)
                    if($candidate.StartsWith('\\?\',[StringComparison]::Ordinal) -or $candidate.StartsWith('\\.\',[StringComparison]::Ordinal)){throw 'An existing playlist has an unsupported device path; output kept.'}
                    $colon=$candidate.IndexOf(':');if($colon -ge 0 -and ($colon -ne 1 -or $candidate.IndexOf(':',2) -ge 0)){throw 'An existing playlist has an unsupported stream or path syntax; output kept.'}
                    try {
                        if($candidate.StartsWith('\',[StringComparison]::Ordinal) -and -not $candidate.StartsWith('\\',[StringComparison]::Ordinal)){$full=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetPathRoot($file.DirectoryName),$candidate.TrimStart('\')))}
                        elseif ([IO.Path]::IsPathRooted($candidate)) {$full=[IO.Path]::GetFullPath($candidate)}
                        else {$full=[IO.Path]::GetFullPath([IO.Path]::Combine($file.DirectoryName,$candidate))}
                    } catch {throw ('Cannot verify an existing playlist reference: '+$file.FullName)}
                    $references=@($full)
                    if([IO.Path]::GetExtension($full) -eq '.cue'){
                        if(-not $full.StartsWith($Plan.Root.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw ('An existing playlist references a CUE outside DST: '+$file.FullName+'. Output left alone; use a separate DST.')}
                        if(Test-Path -LiteralPath $full -PathType Leaf){$references+=@(Get-PlaylistCueDependencies $full $Plan.Root)}
                    }
                    foreach($dependency in $references){
                        $used=$exactTargets.Contains($dependency)
                        $parent=[IO.Path]::GetDirectoryName($dependency)
                        while(-not $used -and $parent){$used=$folderTargets.Contains($parent);$parent=[IO.Path]::GetDirectoryName($parent)}
                        if($used){throw ('Another playlist uses this output: '+$file.FullName+'. Output left alone; use a separate DST.')}
                    }
                }
            }
        }
    }
}

function Assert-PlaylistOutputOwnership($Plan,[string[]]$ExpectedNames,$ReferenceIndex=$null) {
    foreach($old in $Plan.Retired){
        if(-not $old.Folder -or -not (Test-Path -LiteralPath $old.Destination)){continue}
        foreach($write in $Plan.Writes){
            if($write.Destination.StartsWith($old.Destination+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){
                throw 'This output layout overlaps an existing game folder. Use a clean/separate DST or move that old output first; existing files are left alone.'
            }
        }
    }
    $owned=Get-PlaylistOwnedMedia $Plan.M3uPath $Plan.Stem $Plan.Root $Plan
    foreach ($candidate in $Plan.VisibleCandidates) {
        if (Test-Path -LiteralPath $candidate.Destination) {
            throw ('A previous or unrelated visible output may conflict: '+$candidate.Destination+'. Use a clean/separate DST, or review and move the old output before rerunning; output left alone.')
        }
    }
    $targets=@($Plan.Writes)+@($Plan.Retired)
    $flatTargets=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($flat in $Plan.FlatDataWrites){[void]$flatTargets.Add($flat.Destination)}
    if ($Plan.PSObject.Properties['PreservedDataWrites']) {foreach ($preserved in $Plan.PreservedDataWrites) {[void]$flatTargets.Add($preserved.Destination)}}
    $hiddenRoot=(Join-Path $Plan.Root '.hidden')+[IO.Path]::DirectorySeparatorChar
    foreach ($target in $targets) {
        Assert-PlainOutputParents $target.Destination $Plan.Root
        if (-not (Test-Path -LiteralPath $target.Destination)) {continue}
        $item=Get-Item -LiteralPath $target.Destination -Force
        if ([bool]$item.PSIsContainer -ne [bool]$target.Folder -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'An existing output is a link or has the wrong file/folder type.'}
        $expected=[Collections.Generic.List[string]]::new()
        if ($ExpectedNames) {$expected.AddRange($ExpectedNames)}
        if ($target.Destination.StartsWith($hiddenRoot,[StringComparison]::OrdinalIgnoreCase)) {
            if (-not $owned.ContainsKey($target.Destination)) {throw ('Existing hidden media has no matching owning playlist: '+$target.Destination+'. Use a clean/separate DST; output left alone.')}
            if($flatTargets.Contains($target.Destination) -and -not $target.Folder){continue}
            $expected.AddRange([string[]]$owned[$target.Destination])
            $oldArchive=$null
            try {
                if (-not $target.Folder) {
                    $oldArchive=Open-ArchiveWithBudget -Path $target.Destination -Profile Media
                    $null=Get-ZipDisks $oldArchive $target.Destination
                }
                foreach ($name in $owned[$target.Destination]) {
                    if ([IO.Path]::GetExtension($name) -eq '.cue') {
                        if ($target.Folder) {
                            $cue=Join-Path $target.Destination $name.Replace('/',[IO.Path]::DirectorySeparatorChar)
                            $tracks=@(Get-CueFiles $cue)
                        } else {
                            $cueEntry=$oldArchive.GetEntry($name)
                            if ($null -eq $cueEntry) {throw 'An existing playlist references a missing CUE; output left alone.'}
                            $text=Read-SandboxedZipText $target.Destination $oldArchive $cueEntry 1MB
                            $tracks=@(Get-CueReferences ([regex]::Split($text,'\r\n|\r|\n')) $name)
                        }
                        foreach ($track in $tracks) {
                            $parent=([string][IO.Path]::GetDirectoryName($name)).Replace('\','/')
                            if ($parent) {$track=$parent+'/'+$track}
                            $expected.Add($track)
                        }
                    }
                    $expected.Add([IO.Path]::ChangeExtension($name,'.sbi'))
                }
                if ($oldArchive) {
                    $expectedNameSet=[Collections.Generic.HashSet[string]]::new($expected,[StringComparer]::OrdinalIgnoreCase)
                    foreach ($entry in $oldArchive.Entries) {
                        if ($entry.FullName.EndsWith('/',[StringComparison]::Ordinal)) {continue}
                        if ([IO.Path]::GetExtension($entry.FullName) -in '.m3u','.m3u8' -or -not $expectedNameSet.Contains($entry.FullName)) {
                            throw 'Existing hidden ZIP may contain another game or unowned files. Use a clean/separate DST; output left alone.'
                        }
                    }
                }
            } finally {if ($oldArchive) {Close-SandboxedZipArchive $oldArchive}}
        }
        if ($target.Folder) {Assert-GameOutputFolder $target.Destination $expected.ToArray()}
    }
    Assert-NoForeignPlaylistReferences $Plan $targets $ReferenceIndex
}

function Copy-LooseSet($Job,[string]$Directory,[hashtable]$SourceHashes=@{},[object[]]$PreservedWrites=@()) {
    $manifest=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    if ($PreservedWrites.Count) {
        foreach ($write in $PreservedWrites) {Add-CopiedFile $write.SourcePath $write.StageName $Directory $manifest $SourceHashes}
        return $manifest
    }
    foreach ($disk in $Job.Disks) {
        Assert-PlaylistName $disk.Name
        Add-CopiedFile $disk.Path $disk.Name $Directory $manifest $SourceHashes
        $parent=[IO.Path]::GetDirectoryName($disk.Path)
        if ([IO.Path]::GetExtension($disk.Name) -eq '.cue') {
            foreach ($name in @(Get-CueFiles $disk.Path)) {
                Add-CopiedFile (Join-Path $parent $name.Replace('/',[IO.Path]::DirectorySeparatorChar)) $name $Directory $manifest $SourceHashes
            }
        }
        $sbiFiles=@(Get-SbiCompanions $disk.Path)
        if ($sbiFiles.Count -gt 1) {throw 'Several SBI sidecars match one disc.'}
        foreach ($sbi in $sbiFiles) {Add-CopiedFile $sbi.FullName (Get-SbiMemberName $disk.Name) $Directory $manifest $SourceHashes}
    }
    return $manifest
}

function New-PlaylistZip([string]$Directory,[string]$Destination,[hashtable]$Manifest) {
    $stream=$null;$archive=$null
    try {
        $stream=[IO.File]::Open($Destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $archive=New-Object IO.Compression.ZipArchive($stream,[IO.Compression.ZipArchiveMode]::Create,$true)
        foreach ($name in @($Manifest.get_Keys() | Sort-Object)) {
            Assert-RelativeName $name
            $source=$null;$output=$null
            try {
                $source=[IO.File]::Open((Join-Path $Directory $name.Replace('/',[IO.Path]::DirectorySeparatorChar)),[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
                $entry=$archive.CreateEntry($name,[IO.Compression.CompressionLevel]::Optimal)
                $output=$entry.Open()
                $hash=Copy-Stream $source $output $source.Length $name
                if($source.Length -ne $Manifest[$name].Length -or $hash -cne $Manifest[$name].Hash){throw 'Staged media changed while creating the ZIP.'}
            } finally {try {if($output){$output.Dispose()}} finally {if($source){$source.Dispose()}}}
        }
    } finally {try {if($archive){$archive.Dispose()}} finally {if($stream){$stream.Dispose()}}}
    $archive=Open-ArchiveWithBudget -Path $Destination -Profile Media
    try {
        $actual=Read-ZipContents $archive '' $Destination
        if($actual.get_Count() -ne $Manifest.get_Count()){throw 'Created ZIP file count differs from the source.'}
        foreach($name in $Manifest.get_Keys()){if(-not $actual.ContainsKey($name) -or $actual[$name].Length -ne $Manifest[$name].Length -or $actual[$name].Hash -cne $Manifest[$name].Hash){throw ('Created ZIP content mismatch: '+$name)}}
    } finally {$archive.Dispose()}
    return (Get-VerifiedHash -LiteralPath $Destination).Hash
}

function Get-JobSourcePaths($Job) {
    if ($Job.Zip) {return $Job.Zip}
    foreach ($disk in $Job.Disks) {
        $disk.Path
        $parent=[IO.Path]::GetDirectoryName($disk.Path)
        if ([IO.Path]::GetExtension($disk.Name) -eq '.cue') {
            foreach ($name in @(Get-CueFiles $disk.Path)) {Join-Path $parent $name.Replace('/',[IO.Path]::DirectorySeparatorChar)}
        }
        foreach ($sbi in @(Get-SbiCompanions $disk.Path)) {$sbi.FullName}
    }
}

function Assert-CueTargets([string[]]$Names,[string]$Directory) {
    foreach ($name in $Names) {
        if ([IO.Path]::GetExtension($name) -ne '.cue') {continue}
        $cue=Join-Path $Directory $name.Replace('/',[IO.Path]::DirectorySeparatorChar)
        foreach ($track in @(Get-CueFiles $cue)) {
            $path=Join-Path ([IO.Path]::GetDirectoryName($cue)) $track.Replace('/',[IO.Path]::DirectorySeparatorChar)
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {throw "Missing CUE track: $track"}
            # Linux is case-sensitive; even Windows must verify the spelling.
            $partPath=[IO.Path]::GetDirectoryName($cue)
            foreach ($part in $track.Split('/')) {
                # The filesystem filter narrows the lookup. The ordinal check
                # still requires the exact long name, including its case.
                $matches=@(Get-ChildItem -LiteralPath $partPath -Force -Filter $part | Where-Object {[string]::Equals($_.Name,$part,[StringComparison]::Ordinal)})
                if ($matches.Count -ne 1) {throw "CUE track spelling/case does not match: $track"}
                $partPath=Join-Path $partPath $part
            }
        }
    }
}

function Assert-NoMediaNesting($Job,[string]$DestinationRoot,[bool]$ZipMode) {
    # An older run may have produced a game where this run wants a collection.
    # Never replace a folder containing another game's media.
    $parts=$Job.Stem.Split('/')
    for ($i=1;$i -lt $parts.Length;$i++) {
        $ancestor=($parts[0..($i-1)] -join '/')
        foreach ($ext in '.m3u','.m3u8') {
            if (Test-Path -LiteralPath (Join-Path $DestinationRoot ($ancestor+$ext)) -PathType Leaf) {throw "A parent collection is already a game: $ancestor"}
        }
    }
    $visibleChild=Join-Path $DestinationRoot $Job.Stem
    if (-not $ZipMode -and (Test-Path -LiteralPath $visibleChild -PathType Container)) {
        if (@(Get-ChildItem -LiteralPath $visibleChild -File -Recurse -Force | Where-Object {$_.Extension -in '.m3u','.m3u8'}).Count -gt 0) {throw 'This output game overlaps an existing collection. Rename the input game or collection.'}
    }
}

# All workers share the same display and cleanup reporting.
. (Join-Path $ScriptDir 'ui/display.ps1')

# The launcher owns navigation; workers run in a fresh script scope for each batch.
# Back never starts a worker or touches SRC/DST.
function Read-MenuChoice([string]$Prompt,[string]$Notice='') {
    if ($Notice) {Write-MenuLine $Notice}
    if ($script:UiMenuActive) {
        try {return Read-DisplayInput $Prompt $script:UiMenuTitle $script:UiMenuLines.ToArray() $script:UiMenuMood}
        finally {$script:UiMenuActive=$false}
    }
    Clear-DisplayPanel
    try {[Console]::CursorVisible=$true} catch {}
    $controls=@();if($script:UiPlainMenuControls){$controls=$script:UiPlainMenuControls.ToArray();$script:UiPlainMenuControls.Clear()}
    foreach($line in @(Get-PlainMenuRows $controls -Prompt $Prompt)){Write-Host ('  '+$line)}
    return Read-PlainMenuInput $Prompt -PromptShown
}

function Show-MenuTitle([string]$Path) {
    [void](Update-DisplaySize)
    $script:UiMenuActive=$script:UiVT
    $script:UiMenuTitle=$Path; $script:UiMenuMood='idle'
    $script:UiMenuLines=New-Object 'System.Collections.Generic.List[string]'
    $script:UiPlainMenuControls=New-Object 'System.Collections.Generic.List[string]'
    if ($script:UiMenuActive) {return}
    Write-Host ''
    Write-RetroStripe
    Write-Host ('  '+(Color-Text ('OptiMiyoo / '+$Path) '249;172;204'))
    Write-Host '  SRC -> DST | One system per batch'
    Write-Host ''
}

function Write-MenuLine([string]$Text='', [string]$Compact='') {
    if ($script:UiMenuActive) {
        if ($Compact) {$Text=$Compact}
        $script:UiMenuLines.Add($Text)
    } else {
        $parts=Get-MenuControlParts @($Text)
        if($parts.ControlRows.Count -and $null -ne $script:UiPlainMenuControls){$script:UiPlainMenuControls.Add($Text)}
        else {Write-Host (ConvertTo-SafeExternalText $Text)}
    }
}

function Invoke-OptiMenu([object[]]$Profiles) {
    $page=$StartPage; $profile=$null; $lastCode=0; $notice=''
    $storageChoices=@{Auto='1';Zip='2';Folders='3';Loose='4'}
    $converterOutputs=@{C64='2';ZX='2'}
    if ($page -in 'C64','ZX' -and $Storage) {$converterOutputs[$page]=$storageChoices[$Storage]}
    if ($page -like 'Storage:*') {
        $selected=@($Profiles | Where-Object {$_.Folder -eq $page.Substring(8)})
        if ($selected.Count -ne 1) {throw 'Unknown system for the storage menu.'}
        $profile=$selected[0];$page='Storage'
        $singleOutput=$storageChoices[$SingleStorage];$hiddenOutput=$storageChoices[$Storage]
    }
    $common=@{Root=$Root; Existing=$Existing; NoAnimation=$NoAnimation; NoColor=$NoColor; DisplayEffect=$DisplayEffect}
    while ($true) {
        $worker=$null; $workerArgs=$null
        if ($page -eq 'Main') {
            $model=Get-OptiMenuModel -Page Main -Profiles $Profiles -DisplayEffect $script:DisplayEffect
            Show-MenuTitle $model.Title
            for ($row=0;$row -lt $model.Rows.Count;$row++) {Write-MenuLine $model.TextRows[$row] $model.Rows[$row]}
            $answer=Read-MenuChoice $model.Prompt $notice; $notice=''
            if ($answer -eq 'Q') {return $lastCode}
            if ($answer -eq 'B') {continue}
            if ($answer -eq 'C') {$page='C64'; continue}
            if ($answer -eq 'Z') {$page='ZX'; continue}
            if ($answer -eq 'S') {$page='SD'; continue}
            if ($answer -eq 'D') {$page='Demo'; continue}
            if ($answer -eq 'E') {
                Switch-DisplayEffect
                $common.DisplayEffect=$script:DisplayEffect
                continue
            }
            if ($answer -eq '') {$answer='1'}
            $number=0
            if ([int]::TryParse($answer,[ref]$number) -and $number -ge 1 -and $number -le $Profiles.Count) {
                $profile=$Profiles[$number-1]
                $defaults=Get-OptiStorageDefaults $profile
                $singleOutput=$defaults.Single; $hiddenOutput=$defaults.Hidden
                $page='SingleStorage'; continue
            }
            $notice='Choose one of the numbers or letters shown.'
            continue
        }
        if ($page -eq 'Demo') {
            $model=Get-OptiMenuModel -Page Demo
            Show-MenuTitle $model.Title
            for ($row=0;$row -lt $model.Rows.Count;$row++) {Write-MenuLine $model.TextRows[$row] $model.Rows[$row]}
            $answer=Read-MenuChoice $model.Prompt $notice; $notice=''
            if ($answer -eq 'B') {$page='Main'; continue}
            if ($answer -eq 'Q') {return $lastCode}
            if ($answer -eq '') {$answer='1'}
            $sections=@{'1'='Tour';'2'='C64';'3'='ZX';'4'='Playlists';'5'='Results';'6'='Bunny';'7'='Setup'}
            if (-not $sections.ContainsKey($answer)) {$notice='Choose 1 to 7, B or Q.'; continue}
            $navigation=Show-MioPreview $sections[$answer]
            if ($navigation -eq 'Exit') {return $lastCode}
            $common.DisplayEffect=$script:DisplayEffect
            continue
        }
        if ($page -in 'C64','ZX') {
            $model=Get-OptiMenuModel -Page $page -Profiles $Profiles -Output $converterOutputs[$page]
            Show-MenuTitle $model.Title
            for ($row=0;$row -lt $model.Rows.Count;$row++) {Write-MenuLine $model.TextRows[$row] $model.Rows[$row]}
            $defaultOutput=$model.Default
            $answer=Read-MenuChoice $model.Prompt $notice; $notice=''
            if ($answer -eq 'B') {$page='Main'; continue}
            if ($answer -eq 'Q') {return $lastCode}
            if ($answer -eq '') {$answer=$defaultOutput}
            if ($answer -notin '1','2','3','4') {$notice='Choose 1, 2, 3, 4, B or Q.'; continue}
            $converterOutputs[$page]=$answer
            $workerArgs=$common.Clone()
            $workerArgs.Storage=@{'1'='Auto';'2'='Zip';'3'='Folders';'4'='Loose'}[$answer]
            if ($page -eq 'C64') {
                $worker=Join-Path $ScriptDir 'C64/convert_c64.ps1'
            } else {
                $worker=Join-Path $ScriptDir 'ZX/convert_zx.ps1'
            }
        } elseif ($page -in 'SingleStorage','Storage') {
            $singlePage=$page -eq 'SingleStorage'
            $model=Get-OptiMenuModel -Page $page -Profile $profile -SingleOutput $singleOutput -HiddenOutput $hiddenOutput
            Show-MenuTitle $model.Title
            for ($row=0;$row -lt $model.Rows.Count;$row++) {Write-MenuLine $model.TextRows[$row] $model.Rows[$row]}
            $defaultOutput=$model.Default
            $answer=Read-MenuChoice $model.Prompt $notice; $notice=''
            if ($answer -eq 'B') {$page=if ($singlePage) {'Main'} else {'SingleStorage'}; continue}
            if ($answer -eq 'Q') {return $lastCode}
            if ($answer -eq '') {$answer=$defaultOutput}
            if ($answer -notin '1','2','3','4') {$notice='Choose 1, 2, 3, 4, B or Q.'; continue}
            if ($singlePage) {$singleOutput=$answer; $page='Storage'; continue}
            $hiddenOutput=$answer
            $worker=Join-Path $ScriptDir 'playlists/make_playlists.ps1'
            $workerArgs=$common.Clone(); $workerArgs.System=$profile.Folder
            $workerArgs.SingleStorage=@{'1'='Auto';'2'='Zip';'3'='Folders';'4'='Loose'}[$singleOutput]
            $workerArgs.Storage=@{'1'='Auto';'2'='Zip';'3'='Folders';'4'='Loose'}[$hiddenOutput]
        } elseif ($page -eq 'SD') {
            $selected=Invoke-ApplicationRpc -Operation SD.Select -Payload @{}
            if ($selected.Choice -eq 'Exit') {return $lastCode}
            if ($selected.Cancelled) {$page='Main';continue}
            return 0
        }
        if ($page -in 'Storage','C64','ZX') {
            $operation='Playlist';$chosenStorage=$workerArgs.Storage
            if ($page -eq 'ZX') {$operation='ZX'}
            elseif ($page -eq 'C64') {$operation='C64'}
            if ($operation -eq 'Playlist') {$policyChoice=Read-ApplicationSourcePolicy $operation $workerArgs.System $chosenStorage $workerArgs.SingleStorage}
            else {$policyChoice=Read-ApplicationSourcePolicy $operation $workerArgs.System $chosenStorage}
            if ($policyChoice -eq 'Back') {continue}
            if ($policyChoice -eq 'Exit') {return $lastCode}
            $workerArgs.SourcePolicy=$policyChoice
        }
        return (Invoke-ApplicationMenuWorker $worker $workerArgs)
    }
}

$script:ExistingPolicy=$Existing
$script:Log=$null; $script:ReportProblem=$false; $exitCode=0
$script:Clock=[Diagnostics.Stopwatch]::StartNew()
$script:Total=0; $script:Processed=0; $script:Ok=0; $script:Skipped=0; $script:Failed=0
$results=New-Object 'System.Collections.Generic.List[object]'
$playlistReferenceIndex=$null
try {
    if ([string]::IsNullOrWhiteSpace($Root)) {$Root=Split-Path -Parent $ScriptDir}
    $Root=(Resolve-Path -LiteralPath $Root).ProviderPath
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {throw 'Root must be a folder.'}
    # Windows PowerShell may emit the JSON array as one pipeline object.
    # Assign it first so the outer array contains individual system profiles.
    $profileData=Get-Content -LiteralPath (Join-Path $ScriptDir 'systems.json') -Raw | ConvertFrom-Json
    $profiles=@($profileData)
    Show-Header
    if ($Preview) {$null=Show-MioPreview $PreviewSection; Restore-Display; exit 0}
    if (-not $System) {
        $exitCode=Invoke-OptiMenu $profiles
        exit $exitCode
    }
    $selected=@($profiles | Where-Object {$_.Folder -eq $System})
    if ($System -eq 'All') {throw 'Choose one system for this SRC folder. The same SRC and DST folders are used for every system.'}
    if ($selected.Count -eq 0) {throw "Unknown system: $System"}
    $script:Clock.Restart()
    $stamp='{0}_{1}' -f (Get-Date -Format 'yyyyMMdd_HHmmss_fff'),$PID
    $logPath=Join-Path $Root ('OptiMiyoo_'+$stamp+'.log')
    $logParentLease=Open-SourcePolicyDirectoryLease ([IO.Path]::GetDirectoryName($logPath))
    $logHandle=$null
    try {
        $logHandle=[IO.File]::Open($logPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
        $script:Log=New-Object IO.StreamWriter($logHandle,[Text.Encoding]::UTF8)
        $logHandle=$null
    } finally {
        if ($logHandle) {$logHandle.Dispose()}
        $logParentLease.Dispose()
    }
    $script:Log.AutoFlush=$true
    Write-Log ('OptiMiyoo v{0} | System: {1} | Single games: {2} | Playlist media: {3}' -f $script:AppVersion,$System,$SingleStorage,$Storage)
    Write-Log ('Source policy: '+$SourcePolicy)
    Write-Event 'SOURCE' (Join-Path $Root 'SRC')
    Write-Event 'OUTPUT' (Join-Path $Root 'DST')
    Write-Host '  Existing outputs: Y / N / A / S. Skipping keeps the original.'
    Write-Host '  Single media stays visible in DST. Playlists require 2+ images.'
    Write-Host '  Working on staged copies. Originals are handled after verification.'
    Write-Host ('  Single games: '+$SingleStorage+'. Playlist media in .hidden: '+$Storage+'.')
    Write-Host '  Playback notes use standard Onion cores.' -ForegroundColor Yellow
    Show-ConversionStart $System
    $jobs=New-Object 'System.Collections.Generic.List[object]'
    foreach ($profile in $selected) {
        Show-PreparationProgress 'Preparing system' $profile.Folder 0 -1 'profiles' -Force
        $support=Get-PlaylistSupport $profile ''
        Write-Event 'CORE' ($support.Basis+' / '+$support.Core+' / '+$support.Status)
        if (-not $support.CanBuild) {Write-Event 'PLAYBACK NOTE' ((Get-PlaylistFeatureLabel $support)+' '+$support.Reason)}
        $tapeSupport=$null
        if ($profile.Folder -eq 'COMMODORE') {
            $tapeSupport=Get-TapeSwapSupport $profile '' $support
            Write-Event 'TAPES' ($tapeSupport.Status+' / '+$support.Basis+' / '+$tapeSupport.Reason)
        }
        $sourceRoot=Join-Path $Root 'SRC'
        $destRoot=Join-Path $Root 'DST'
        foreach ($dir in @($sourceRoot,$destRoot)) {
            Assert-PlainOutputParents (Join-Path $dir 'placeholder') $Root
            [void][IO.Directory]::CreateDirectory($dir)
        }
        $systemJobs=@(Get-Jobs $sourceRoot $profile)
        if ($systemJobs.Count -gt 0) {
            Write-Event 'FOUND' ('{0}: {1} input set(s) | {2}' -f $profile.Folder,$systemJobs.Count,$profile.Core)
            Write-Event 'NOTE' $profile.Note
        }
        foreach ($job in $systemJobs) {
            $job | Add-Member -NotePropertyName Profile -NotePropertyValue $profile
            $job | Add-Member -NotePropertyName TapeSupport -NotePropertyValue $tapeSupport
            $jobs.Add($job)
        }
    }
    $script:Total=$jobs.Count
    Write-Event 'QUEUE' ('{0} input set(s) found. Checking grouping and output paths.' -f $script:Total)
    Set-PlaylistSourceNameConflicts $jobs.ToArray() $selected[0].Playlist
    $checked=0
    Show-PreparationProgress 'Planning game outputs' 'Reading archive directories and media names.' 0 $jobs.Count 'sets'
    foreach ($job in $jobs) {
        $job | Add-Member -NotePropertyName OutputPlan -NotePropertyValue $null
        if ($job.Error) {
            $checked++; Show-PreparationProgress 'Planning game outputs' $job.Source $checked $jobs.Count 'sets'; continue
        }
        Show-PreparationProgress 'Planning game outputs' $job.Source $checked $jobs.Count 'sets'
        try {
            $script:DiskExtensions=@($job.Profile.Extensions)
            $media=Get-GameMediaNames $job $Storage $SingleStorage
            if ($media.DiskNames.Count -gt 0) {$job.OutputPlan=Get-PlaylistOutputPlan $job $sourceRoot $destRoot $Storage $media $SingleStorage}
        } catch {$job.Error=$_.Exception.Message}
        $checked++; Show-PreparationProgress 'Planning game outputs' $job.Source $checked $jobs.Count 'sets'
    }
    Set-PlaylistOutputConflicts $jobs.ToArray()
    $sourcePlan=New-SourcePolicyPlan (Join-Path $Root 'SRC') $SourcePolicy
    $sourceIndex=0
    Show-PreparationProgress 'Checking source dependencies' 'Recording originals and shared tracks.' 0 $jobs.Count 'sets'
    foreach ($job in $jobs) {
        $job | Add-Member -NotePropertyName SourceId -NotePropertyValue ([string]$sourceIndex)
        $sourceIndex++
        try {$sourcePaths=@(Get-JobSourcePaths $job)}
        catch {
            $sourcePaths=@($job.Disks | ForEach-Object {$_.Path})
            if ($job.Zip) {$sourcePaths=@($job.Zip)}
            $sourcePlan.BlockReason='Source references could not all be resolved; originals kept for this batch. '+$_.Exception.Message
        }
        Add-SourcePolicyJob $sourcePlan $job.SourceId $sourcePaths
        Show-PreparationProgress 'Checking source dependencies' $job.Source $sourceIndex $jobs.Count 'sets'
    }
    $playlistReferenceIndex=New-PlaylistReferenceIndex (Join-Path $Root 'DST')
    Complete-PreparationProgress
    foreach ($job in $jobs) {
        $brokerJob=Set-ApplicationCurrentJob $job.SourceKey -PassThru
        $profile=$job.Profile; $script:DiskExtensions=@($profile.Extensions)
        $script:UiGame=$job.Stem; $script:UiSystem=$job.System; $script:UiLastStage=''
        Write-Event 'GAME' ('{0}/{1} | {2}/{3}' -f ($script:Processed+1),$script:Total,$job.System,$job.Source)
        $destinationRoot=Join-Path $Root 'DST'
        $stageData=$null; $stageContent=$null; $stageM3u=$null; $stageContainer=$null; $stageIdentity=''; $stageLease=$null; $commit=$null; $archive=$null; $sourceLock=$null; $items=@()
        $publicationLocks=New-Object 'System.Collections.Generic.List[System.IDisposable]'
        $outputDirectoryLocks=New-Object 'System.Collections.Generic.List[System.IDisposable]'
        $zipMode=$false; if($job.OutputPlan){$zipMode=[bool]$job.OutputPlan.ZipMode}
        $result=[pscustomobject]@{System=$job.System; Source=$job.Source; Playlist=($job.Stem+$profile.Playlist); DiskImages=0; Result='Failed'; Original='Kept in SRC'; RemovedFiles=0; KeptFiles=0; RemovalFailures=0; Detail=''}
        if ($job.OutputPlan) {
            $result.DiskImages=$job.OutputPlan.DiskNames.Count
            if (-not $job.OutputPlan.HasPlaylist) {$result.Playlist=''}
        }
        try {
            if ($job.Error) {throw $job.Error}
            # Inspect names first, before reading/hashing image contents or asking
            # to replace anything. One playable image never needs a playlist.
            $diskNames=@(); $contentNames=@(); $manifest=@{}; $dataHash=$null; $sourceHashes=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
            Show-Stage 'Inspecting game media' ($job.System+'/'+$job.Source)
            if ($job.Zip) {
                $sourceLock=[IO.File]::Open($job.Zip,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
                Assert-ArchiveBudget -Stream $sourceLock -Profile Media
                $archive=New-Object IO.Compression.ZipArchive($sourceLock,[IO.Compression.ZipArchiveMode]::Read,$true)
                $diskNames=@(Get-ZipDisks $archive $job.Zip $profile.Folder)
                $contentNames=@($archive.Entries | Where-Object {-not $_.FullName.EndsWith('/',[StringComparison]::Ordinal)} | ForEach-Object {$_.FullName})
            } else {
                $media=Get-GameMediaNames $job $Storage $SingleStorage
                $diskNames=@($media.DiskNames)
                $contentNames=@($media.ContentNames)
            }
            $result.DiskImages=$diskNames.Count
            if ($diskNames.Count -eq 0) {
                $script:Skipped++; $result.Result='Skipped'; $result.Playlist=''; $result.Detail='No supported media images for the selected system. Check the file formats and system choice.'
                Set-GameOutcomeDisplay Skipped 'No supported media images for this system.'
                Write-Event 'SKIP' ($job.System+'/'+$job.Source+' - no supported media images.')
                Draw-DisplayPanel
                continue
            }
            if ($brokerJob.BlockedReason) {throw $brokerJob.BlockedReason}
            $isMulti=$diskNames.Count -gt 1
            if ($isMulti) {
                if ($zipMode -and -not $profile.ZipMemberPlaylist) {
                    Write-Event 'NOTE' 'ZIP playlists: use a compatible core, or choose Folders / Loose.'
                }
                $tapeIssue=Get-TapeSupportIssue $diskNames $job.TapeSupport
                if ($tapeIssue) {
                    Write-Event 'PLAYBACK NOTE' ($job.Source+' / '+$tapeIssue)
                }
            } else {$result.Playlist=''}
            $plan=$job.OutputPlan
            if ($null -eq $plan -or
                -not [string]::Equals([string]::Join([char]0,[string[]]$diskNames),[string]::Join([char]0,[string[]]$plan.DiskNames),[StringComparison]::Ordinal) -or
                -not [string]::Equals([string]::Join([char]0,[string[]]$contentNames),[string]::Join([char]0,[string[]]$plan.ContentNames),[StringComparison]::Ordinal)) {
                throw 'Source media names changed after output planning. Original kept; rerun the batch.'
            }
            $dataFolder=$plan.DataFolder;$relativeData=$plan.RelativeData
            $dataPath=$plan.DataPath;$m3uPath=$plan.M3uPath;$retired=@($plan.Retired)
            $paths=@($plan.Writes)+@($plan.Retired)+@($plan.VisibleCandidates)
            foreach ($target in $paths) {Assert-PlainOutputParents $target.Destination $destinationRoot}
            Assert-NoMediaNesting $job $destinationRoot $zipMode
            Write-Log ('GAME: '+$job.System+'/'+$job.Source)
            $conflicts=@($paths | Where-Object {Test-Path -LiteralPath $_.Destination})
            $overwrite=$false
            if ($conflicts.Count -gt 0) {
                $overwrite=Confirm-Overwrite
                if (-not $overwrite) {
                    $result.Result='Skipped'; $result.Detail='Overwrite declined; existing output and originals kept.'; $script:Skipped++
                    Set-GameOutcomeDisplay Skipped 'Existing output kept.'
                    Write-Event 'SKIP' ($job.System+'/'+$job.Source+' - existing output and original kept.')
                    Draw-DisplayPanel
                    continue
                }
            }
            $expectedNames=@($contentNames)
            Assert-PlaylistOutputOwnership $plan $expectedNames $playlistReferenceIndex
            foreach ($path in @($plan.Writes | ForEach-Object {$_.Destination})) {
                $parent=[IO.Path]::GetDirectoryName($path); $parentAnchor=$parent
                while (-not (Test-Path -LiteralPath $parentAnchor)) {$parentAnchor=[IO.Path]::GetDirectoryName($parentAnchor)}
                $outputDirectoryLocks.Add((Open-SourcePolicyDirectoryLease $parentAnchor))
                [void][IO.Directory]::CreateDirectory($parent)
                if ($parent -ne $parentAnchor) {$outputDirectoryLocks.Add((Open-SourcePolicyDirectoryLease $parent))}
            }
            $stageContainer=Join-Path $destinationRoot ('.m3u_'+[Guid]::NewGuid().ToString('N').Substring(0,16)+'.tmp')
            New-SourcePolicyOwnedDirectory $stageContainer
            $stageLease=Open-SourcePolicyDirectoryLease $stageContainer;$stageIdentity=$stageLease.DirectoryIdentity
            $stageData=Join-Path $stageContainer 'data'
            if ($plan.HasPlaylist) {$stageM3u=Join-Path $stageContainer 'playlist'}
            Write-Event 'MEDIA COUNT' ('{0} playable image(s); {1}' -f $diskNames.Count,$(if ($isMulti) {'multi-media playlist'} else {'single-media game; no playlist'}))
            if ($job.Zip) {
                $sourceLock.Position=0; $sourceHash=Get-StreamHash $sourceLock $job.Source
                $sourceHashes[[IO.Path]::GetFullPath($job.Zip)]=$sourceHash
                if ($plan.PreserveZip) {
                    $manifest=Read-ZipContents $archive '' $job.Zip
                    Close-SandboxedZipArchive $archive; $archive=$null; $sourceLock.Position=0
                    $dest=$null
                    try {
                        $dest=[IO.File]::Open($stageData,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write)
                        $dataHash=Copy-Stream $sourceLock $dest $sourceLock.Length $job.Source
                    } finally {if ($dest) {$dest.Dispose()}}
                    if ($dataHash -ne $sourceHash -or (Get-VerifiedHash -LiteralPath $stageData).Hash -ne $sourceHash) {throw 'ZIP copy differs from source.'}
                } else {
                    [void][IO.Directory]::CreateDirectory($stageData)
                    $manifest=Read-ZipContents $archive $stageData $job.Zip
                    Close-SandboxedZipArchive $archive; $archive=$null
                    Assert-FolderManifest $stageData $manifest
                    Assert-CueTargets $diskNames $stageData
                }
                $sourceLock.Position=0
                if ((Get-StreamHash $sourceLock $job.Source) -ne $sourceHash) {throw 'Source ZIP changed during processing.'}
                Write-Event 'CHECK' 'Source ZIP is unchanged; verified against its starting SHA-256.'
            } else {
                [void][IO.Directory]::CreateDirectory($stageData)
                $preservedWrites=@()
                $stagedDisks=$diskNames
                if ($plan.PreserveLoose) {
                    $preservedWrites=@(Get-PreservedMediaWrites $job $media $sourceRoot $destinationRoot)
                    if (-not [string]::Equals([string]::Join([char]0,[string[]]@($preservedWrites.SourceRelativePath)),[string]::Join([char]0,[string[]]@($plan.DataWrites.SourceRelativePath)),[StringComparison]::Ordinal) -or
                        -not [string]::Equals([string]::Join([char]0,[string[]]@($preservedWrites.StageName)),[string]::Join([char]0,[string[]]@($plan.DataWrites.StageName)),[StringComparison]::Ordinal)) {
                        throw 'Auto source paths changed after output planning. Original kept; rerun the batch.'
                    }
                    $stagedDisks=@($preservedWrites | Where-Object Playable | ForEach-Object StageName)
                }
                $manifest=Copy-LooseSet $job $stageData $sourceHashes -PreservedWrites $preservedWrites
                Assert-FolderManifest $stageData $manifest
                Assert-CueTargets $stagedDisks $stageData
            }
            if($zipMode -and -not $plan.PreserveZip){
                $stageContent=$stageData
                $stageData=Join-Path $stageContainer 'media.zip'
                $dataHash=New-PlaylistZip $stageContent $stageData $manifest
            }
            $result.DiskImages=$diskNames.Count
            if ($plan.LooseFiles) {
                $items=@(foreach($write in $plan.DataWrites){
                    $name=if($plan.PreserveLoose){$write.StageName}else{$write.MemberName}
                    if(-not $manifest.ContainsKey($name)){throw 'A planned loose output is missing from the verified media.'}
                    [pscustomobject]@{Staged=(Join-Path $stageData $name.Replace('/',[IO.Path]::DirectorySeparatorChar));Destination=$write.Destination;Folder=$false;Hash=$manifest[$name].Hash}
                })
            } else {
                $items=@([pscustomobject]@{Staged=$stageData;Destination=$dataPath;Folder=$dataFolder;Hash=$dataHash;Manifest=$manifest})
            }
            if ($plan.HasPlaylist) {
                New-Playlist $diskNames $job.Stem $stageM3u $zipMode $plan.LooseFiles -OutputLines $plan.PlaylistLines
                $items+=[pscustomobject]@{Staged=$stageM3u;Destination=$m3uPath;Folder=$false;Hash=(Get-VerifiedHash -LiteralPath $stageM3u).Hash}
            }
            # Recheck folder boundaries immediately before the transaction.
            Assert-PlaylistOutputOwnership $plan $expectedNames $playlistReferenceIndex
            Show-Stage 'Saving prepared game output' $job.Source
            Reset-PlaylistReferenceIndexTargets $playlistReferenceIndex (@($plan.Writes)+@($plan.Retired)+@([pscustomobject]@{Destination=$stageContainer;Folder=$true}))
            $publicationCheck=(Get-Command Assert-NoForeignPlaylistReferences).ScriptBlock
            $publicationPrivate=@([pscustomobject]@{Destination=$stageContainer;Folder=$true})
            $validatePublication={param($capturedTargets,$capturedBackups)
                & $publicationCheck $plan $capturedTargets $playlistReferenceIndex -ProtectedPublication -PrivateTargets (@($publicationPrivate)+@($capturedBackups))
            }.GetNewClosure()
            $commit=Install-PlaylistSet $items $overwrite $retired -ValidatePublication $validatePublication -PublicationLocks $publicationLocks
            Complete-SourcePolicyJob $sourcePlan $job.SourceId $sourceHashes $items
            Complete-ApplicationCurrentJob
            $result.Result='Written'; if ($commit.Replaced) {$result.Result='Overwritten'}
            $script:Ok++
            Set-GameOutcomeDisplay Ready $relativeData -Playlist:$plan.HasPlaylist
            if ($plan.HasPlaylist) {
                $result.Detail='Playlist and hidden media prepared for final verification.'
                Write-Event 'READY' ('{0}/{1}{2} - {3} image(s)' -f $job.System,$job.Stem,$profile.Playlist,$diskNames.Count)
            } else {
                $result.Detail='Single-media game prepared for final verification; no playlist.'
                $script:UiSay='Game prepared for final verification. No playlist needed.'
                Write-Event 'READY' ($job.System+'/'+$relativeData+' - single-media game; no playlist')
            }
            Draw-DisplayPanel -Force
            Write-Event 'MEDIA' $relativeData
        } catch {
            $script:Failed++; $result.Result='Failed'; $result.Detail=$_.Exception.Message
            Set-GameOutcomeDisplay Failed ($job.System+'/'+$job.Source)
            Write-Event 'FAILED' ('{0}/{1} - {2}' -f $job.System,$job.Source,$result.Detail)
        } finally {
            foreach($lock in $publicationLocks){$lock.Dispose()}
            if ($archive) {Close-SandboxedZipArchive $archive}
            if ($sourceLock) {$sourceLock.Dispose()}
            if($stageLease){$stageLease.Dispose()}
            if($stageContainer -and $stageIdentity -and (Test-Path -LiteralPath $stageContainer)){
                Reset-PlaylistReferenceIndexTargets $playlistReferenceIndex @([pscustomobject]@{Destination=$stageContainer;Folder=$true})
                $retain=$false
                foreach($item in $items){if($item.PreserveStaging){$retain=$true;break}}
                if($retain){Write-Event 'WARNING' ('Unverified temporary output left for session cleanup: '+$stageContainer)}
                else{
                    try{Remove-SourcePolicyOwnedPath -Path $stageContainer -Root $destinationRoot -Identity $stageIdentity -MaximumEntries 400005}
                    catch{Write-Event 'WARNING' ('Temporary output cleanup failed: '+$stageContainer+' / '+$_.Exception.Message)}
                }
            }
            foreach ($directoryLock in $outputDirectoryLocks) {$directoryLock.Dispose()}
            Write-Log ('{0}: {1}/{2} | {3}' -f $result.Result,$job.System,$job.Source,$result.Detail)
            $results.Add($result); $script:Processed++; $script:UiSetOutcome=''
        }
    }
    if ($SourcePolicy -eq 'Remove') {Write-Event 'CLEANUP' 'Rechecking installed outputs and original hashes before removal.'}
    Invoke-SourcePolicyCleanup $sourcePlan {param($kind,$message) Write-Event $kind $message} {param($stage,$detail,$done,$total) Show-SourceCleanupProgress $stage $detail $done $total}
    $sourceSummary=Get-SourcePolicySummary $sourcePlan
    for ($i=0; $i -lt $jobs.Count; $i++) {
        $status=Get-SourcePolicySummary $sourcePlan $jobs[$i].SourceId
        $results[$i].Original=$status.Label; $results[$i].RemovedFiles=$status.Removed
        $results[$i].KeptFiles=$status.Kept; $results[$i].RemovalFailures=$status.Failed
        if ($SourcePolicy -eq 'Remove' -and $status.Kept -gt 0) {
            $reasons=@($sourcePlan.Jobs[$jobs[$i].SourceId].Paths | ForEach-Object {$sourcePlan.Files[$_]} | Where-Object {$_.State -ne 'Removed'} | ForEach-Object {$_.Reason} | Sort-Object -Unique)
            if ($reasons.Count -gt 0) {$results[$i].Detail+=' Originals kept: '+($reasons -join ' | ')}
        }
    }
    if ($results.Count -gt 0) {
        $reportPath=[IO.Path]::ChangeExtension($logPath,'.csv')
        $reportParentLease=$null
        try {
            $reportParentLease=Open-SourcePolicyDirectoryLease ([IO.Path]::GetDirectoryName($reportPath))
            $results | ConvertTo-SafeReportRow | Export-Csv -LiteralPath $reportPath -NoClobber -NoTypeInformation -Encoding UTF8
        } catch {$script:ReportProblem=$true; Write-Event 'WARNING' ('Temporary processing report could not be saved: '+$_.Exception.Message)}
        finally {if ($reportParentLease) {$reportParentLease.Dispose()}}
    }
    $script:Clock.Stop()
    Show-ClosingPanel -RemovalFailures $sourceSummary.Failed
    foreach ($id in 1,0) {Write-Progress -Id $id -Activity 'Complete' -Completed}
    Write-RetroStripe
    Write-Event 'DONE' ('{0} prepared | {1} skipped/unsupported | {2} failed' -f $script:Ok,$script:Skipped,$script:Failed)
    if ($script:Failed -eq 0 -and $sourceSummary.Failed -eq 0 -and -not $script:ReportProblem -and $script:Ok -gt 0) {Write-Host ('  '+(Color-Text 'MIO > Preparation complete. Waiting for final verification.' '249;172;204'))}
    Write-Host ('  Elapsed: '+(Format-Duration $script:Clock.Elapsed.TotalSeconds))
    if ($jobs.Count -eq 0) {Write-Host '  No matching input images found in SRC for the selected system.' -ForegroundColor Yellow}
    Write-Host '  Waiting for independent verification and publication.'
    if ($script:Failed -gt 0 -or $script:ReportProblem -or $sourceSummary.Failed -gt 0) {$exitCode=1}
} catch {
    $exitCode=1
    Write-Event 'ERROR' $_.Exception.Message
} finally {
    Close-PlaylistReferenceIndex $playlistReferenceIndex
    Restore-Display
    foreach ($id in 1,0) {Write-Progress -Id $id -Activity 'Complete' -Completed}
    if ($script:Log) {try {$script:Log.Dispose()} catch {$exitCode=1}}
}
exit $exitCode
