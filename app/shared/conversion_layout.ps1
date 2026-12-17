# Shared Auto, ZIP, loose-file and per-game-folder layouts for C64 and ZX.
. (Join-Path $PSScriptRoot '../onion/core_support.ps1')
. (Join-Path $PSScriptRoot 'output_safety.ps1')

function Assert-ConversionRelativeName([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name) -or [IO.Path]::IsPathRooted($Name) -or $Name.Contains('\') -or $Name.IndexOfAny([char[]]":`r`n") -ge 0) {throw 'Unsafe conversion output name.'}
    foreach ($part in $Name.Split('/')) {
        if ($part -in '', '.', '..' -or $part.EndsWith('.',[StringComparison]::Ordinal) -or $part.EndsWith(' ',[StringComparison]::Ordinal) -or $part.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $part -match '^(?i:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|$)') {throw 'Unsafe conversion output name.'}
    }
}

function Get-ConversionRenameMap([object[]]$Items) {
    $renames=New-Object 'Collections.Generic.Dictionary[string,string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($item in $Items){
        if(-not $item.Converter -or $item.InputName -ceq $item.Name){continue}
        Assert-ConversionRelativeName $item.InputName;Assert-ConversionRelativeName $item.Name
        $renames.Add([string]$item.InputName,[string]$item.Name)
    }
    return ,$renames
}

function Resolve-ConversionDescriptorTarget([string]$DescriptorName,[string]$Reference) {
    $DescriptorName=$DescriptorName.Replace('\','/')
    $reference=$Reference.Replace('\','/')
    # Only references within this archive can name one of its converted members.
    # Normalize its virtual namespace without opening paths or following aliases.
    if($reference.StartsWith('/',[StringComparison]::Ordinal) -or $reference.Contains(':')){return $null}
    $parts=New-Object 'Collections.Generic.List[string]'
    $slash=$DescriptorName.LastIndexOf('/')
    if($slash -ge 0){foreach($part in $DescriptorName.Substring(0,$slash).Split('/')){$parts.Add($part)}}
    foreach($part in $reference.Split('/')){
        if(-not $part -or $part -eq '.'){continue}
        if($part -eq '..'){
            if(-not $parts.Count){return $null}
            $parts.RemoveAt($parts.Count-1)
        }else{$parts.Add($part)}
    }
    return ($parts.ToArray() -join '/')
}

function Get-ConversionCueReference([string]$Line,[string]$InvalidMessage) {
    # Match the playlist reader's ASCII command and unquoted separators.
    # Conversion has its own path rules for relative and existing descriptors.
    if($Line -cmatch '^\s*[Ff][Ii][Ll][Ee](?:\s+"([^"]+)"\s+|[ \t\r\n\f\v]+([^" \t\r\n\f\v]+)[ \t\r\n\f\v]+)\S+\s*$'){
        if($Matches[1]){return $Matches[1]}
        return $Matches[2]
    }
    if($Line -cmatch '^\s*[Ff][Ii][Ll][Ee]\b'){throw $InvalidMessage}
}

function Assert-ConversionDescriptorTargets([string]$Text,[string]$DescriptorName,$RenamedNames,[switch]$Utf8Preamble) {
    if(-not $RenamedNames -or -not $RenamedNames.Count){return}
    $cue=[IO.Path]::GetExtension($DescriptorName) -ieq '.cue'
    if(-not $cue -and [IO.Path]::GetExtension($DescriptorName) -notin '.m3u','.m3u8'){return}
    if($Text.Length -gt 1MB -or $Text.IndexOf([char]0) -ge 0){throw ('Supplied conversion descriptor exceeds its text limit or contains invalid text: '+$DescriptorName)}
    $lines=[regex]::Split($Text,'\r\n|\r|\n');$references=0;$referenceBudget=New-OptiPlaylistReferenceBudget;$lineNumber=0
    if($lines.Count -gt 16384){throw ('Supplied conversion descriptor exceeds its line limit: '+$DescriptorName)}
    foreach($line in $lines){
        $literalPreamble=$Utf8Preamble -and $lineNumber -eq 0;$lineNumber++
        if($line.Length -gt 8192){throw ('Supplied conversion descriptor contains an overlong line: '+$DescriptorName)}
        if($cue){
            $reference=Get-ConversionCueReference $line ('Supplied conversion descriptor has an unreadable FILE reference: '+$DescriptorName)
            if($null -eq $reference){continue}
            if(++$references -gt 1024){throw ('Supplied conversion descriptor exceeds its reference limit: '+$DescriptorName)}
            $candidates=@($reference)
        }else{
            $candidates=@(Get-OptiPlaylistGuardCandidates -Reference $line -Budget $referenceBudget -Utf8Preamble:$literalPreamble)
        }
        foreach($candidate in $candidates){
            $target=Resolve-ConversionDescriptorTarget $DescriptorName $candidate
            if($target -and $RenamedNames.ContainsKey($target)){
                throw ('Supplied descriptor '+$DescriptorName+' references '+$target+', whose extension conversion changes. Update or remove that descriptor before conversion; original kept.')
            }
        }
    }
    if($cue -and -not $references){throw ('Supplied conversion descriptor contains no FILE references: '+$DescriptorName)}
}

function Assert-ConversionDescriptorStream([IO.Stream]$Stream,[long]$Length,[string]$DescriptorName,$RenamedNames) {
    if(-not $RenamedNames -or -not $RenamedNames.Count){return}
    if($Length -lt 0 -or $Length -gt 1MB){throw ('Supplied conversion descriptor exceeds its supported text size limit: '+$DescriptorName)}
    if(-not $Stream.CanRead -or -not $Stream.CanSeek){throw 'Supplied conversion descriptor requires a readable pinned stream.'}
    $position=$Stream.Position
    try {
        $Stream.Position=0;$bytes=New-Object byte[] ([int]$Length);$read=0
        while($read -lt $bytes.Length){$count=$Stream.Read($bytes,$read,$bytes.Length-$read);if($count -le 0){throw 'Supplied conversion descriptor was truncated.'};$read+=$count}
        if($Stream.ReadByte() -ne -1){throw 'Supplied conversion descriptor changed length.'}
        # Reject undecodable text instead of overlooking a renamed Unicode path.
        # BOMs select their original encoding; no descriptor bytes are rewritten.
        $encoding=New-Object Text.UTF8Encoding($false,$true);$offset=0
        if($bytes.Length -ge 4 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254 -and $bytes[2] -eq 0 -and $bytes[3] -eq 0){$encoding=New-Object Text.UTF32Encoding($false,$false,$true);$offset=4}
        elseif($bytes.Length -ge 4 -and $bytes[0] -eq 0 -and $bytes[1] -eq 0 -and $bytes[2] -eq 254 -and $bytes[3] -eq 255){$encoding=New-Object Text.UTF32Encoding($true,$false,$true);$offset=4}
        elseif($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191){$offset=3}
        elseif($bytes.Length -ge 2 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254){$encoding=New-Object Text.UnicodeEncoding($false,$false,$true);$offset=2}
        elseif($bytes.Length -ge 2 -and $bytes[0] -eq 254 -and $bytes[1] -eq 255){$encoding=New-Object Text.UnicodeEncoding($true,$false,$true);$offset=2}
        try{$text=$encoding.GetString($bytes,$offset,$bytes.Length-$offset)}catch{throw ('Supplied conversion descriptor has invalid text encoding: '+$DescriptorName)}
        Assert-ConversionDescriptorTargets $text $DescriptorName $RenamedNames -Utf8Preamble:($offset -eq 3)
    } finally {$Stream.Position=$position}
}

function Assert-ConversionGroupDescriptorTargets($Group,[string]$Directory,$RenamedNames) {
    if(-not $RenamedNames -or -not $RenamedNames.Count){return}
    foreach($item in $Group.Items){
        if([IO.Path]::GetExtension($item.InputName) -notin '.m3u','.m3u8','.cue'){continue}
        $lease=Open-SourcePolicyReadLease (Join-Path $Directory $item.InputName) $Directory
        try{Assert-ConversionDescriptorStream $lease.Stream $lease.Stream.Length $item.InputName $RenamedNames}
        finally{$lease.Dispose()}
    }
}

function Get-ConversionGameIdentity([string]$Relative,[bool]$Archive) {
    $relative=$Relative.Replace('\','/'); Assert-ConversionRelativeName $relative
    $parent=([string][IO.Path]::GetDirectoryName($relative)).Replace('\','/')
    $title=[IO.Path]::GetFileNameWithoutExtension($relative);$tag='';$errorText='';$usedFolderTitle=$false
    if (-not $Archive) {
        # Keep ordinary titles in collection folders distinct, as the
        # playlist planner does. Compact numbers and SideA/SideB remain
        # labels; other bare letters need a space after the marker.
        $joinedWord='(?i)\b(?:(?:disc|disk)[a-z]|side[c-z])'
        $allowBareLabel=($parent -and -not [regex]::IsMatch($title,$joinedWord,[Text.RegularExpressions.RegexOptions]::CultureInvariant))
        $pattern='(?i)\s*[\(\[]\s*(?:disc|disk|side)\s*(\d+[a-z]?|[a-z])(?:\s*(?:of|/)\s*\d+)?\s*[\)\]]'
        $found=[regex]::Matches($title,$pattern,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
        if ($found.Count -eq 1) {
            $tag=$found[0].Groups[1].Value.ToLowerInvariant()
            # Preserve literal title spacing except for a prefix label's separator.
            $title=$title.Remove($found[0].Index,$found[0].Length).TrimEnd(' ')
            if($found[0].Index -eq 0){$title=$title.TrimStart()}
            if (-not $title) {
                if (-not $parent) {
                    throw ('Unsafe conversion output name. Add a game title before '+(ConvertTo-SafeExternalLine $relative)+' or move the file into a named game folder.')
                }
                # A label-only filename uses its game folder, just like Disc 1.
                $usedFolderTitle=$true
                $title=[IO.Path]::GetFileName($parent);$parent=([string][IO.Path]::GetDirectoryName($parent)).Replace('\','/')
            }
        }
        elseif ($found.Count -gt 1) {$errorText='Multiple disk labels in one filename; separate the input sets.'}
        elseif ($allowBareLabel) {
            $bareLabel=[regex]::Match($title,'^(?i:disc|disk|side)\s*(\d+[a-z]?|[a-z])(?:\s*(?:of|/)\s*\d+)?$',([Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant))
            if ($bareLabel.Success) {
                $usedFolderTitle=$true
                $tag=$bareLabel.Groups[1].Value.ToLowerInvariant();$title=[IO.Path]::GetFileName($parent);$parent=([string][IO.Path]::GetDirectoryName($parent)).Replace('\','/')
            }
        }
    }
    if (-not $Archive -and -not $usedFolderTitle -and $parent -and (Test-WindowsOrdinalName $title ([IO.Path]::GetFileName($parent)))) {
        $title=[IO.Path]::GetFileName($parent);$parent=([string][IO.Path]::GetDirectoryName($parent)).Replace('\','/')
    }
    $stem=$title;if ($parent) {$stem=$parent+'/'+$title}
    Assert-ConversionRelativeName $stem
    foreach ($part in $stem.Split('/')) {if ($part.StartsWith('.',[StringComparison]::Ordinal)) {throw 'A game or collection name starts with a dot; rename the input.'}}
    [pscustomobject]@{Stem=$stem;Tag=$tag;Error=$errorText}
}

function Get-ConversionSourceGroups([string]$SourceRoot,[string]$DestinationRoot,[string]$Storage,[string]$Kind,[scriptblock]$CancellationCheck=$null) {
    $items=New-Object 'System.Collections.Generic.List[object]';$pending=New-Object 'System.Collections.Generic.Stack[string]';$pending.Push($SourceRoot)
    # Only literal media and archive suffixes can select originals for removal.
    [string[]]$extensions=@('.ipf','.dsk');if ($Kind -eq 'C64') {$extensions=@('.nib','.nbz','.g64')}
    $mediaExtensions=[Collections.Generic.HashSet[string]]::new($extensions,[StringComparer]::OrdinalIgnoreCase)
    $scanned=0;$checking=$false
    if ($CancellationCheck) {$null=& $CancellationCheck}
    Initialize-SourcePolicyNative
    while ($pending.Count) {foreach ($file in (Get-OrderedSourceEntries $pending.Pop() $CancellationCheck)) {
        if ($CancellationCheck -and $scanned % 128 -eq 0) {& $CancellationCheck}
        if (++$scanned -gt 100000) {throw 'Conversion input scan exceeds the entry limit.'}
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) {continue}
        if ($file.Attributes -band [IO.FileAttributes]::Directory) {$pending.Push($file.FullName);continue}
        $isArchive=[string]::Equals($file.Extension,'.zip',[StringComparison]::OrdinalIgnoreCase)
        if (-not $isArchive -and -not $mediaExtensions.Contains($file.Extension)) {continue}
        $entries=[Collections.Generic.List[object]]::new();$errorText='';$archive=$null;$hasMedia=$false
        try {
            if ($isArchive) {
                $archive=Open-ArchiveWithBudget -Path $file.FullName -Profile Floppy
                $entryIndex=0
                foreach ($entry in $archive.Entries) {
                    if ($CancellationCheck -and $entryIndex++ % 128 -eq 0) {
                        # Never turn navigation or a failed host callback into a bad ZIP.
                        $checking=$true; & $CancellationCheck; $checking=$false
                    }
                    if ($entry.FullName.EndsWith('/',[StringComparison]::Ordinal) -or $entry.FullName.EndsWith('\',[StringComparison]::Ordinal)) {continue}
                    $name=$entry.FullName.Replace('\','/');Assert-ConversionRelativeName $name
                    $convert=$mediaExtensions.Contains([IO.Path]::GetExtension($name))
                    if ($convert) {$hasMedia=$true}
                    $entries.Add([pscustomobject]@{InputPath=$file.FullName;Type='Zip';EntryName=$entry.FullName;InputName=$name;Name=$name;Converter='';Media=$convert;Error='';SourceBlockReason=''})
                }
            } else {
                if ($file.Length -gt 512MB) {throw 'Disk image exceeds the 512 MiB input limit.'}
                $hasMedia=$true
                $entries.Add([pscustomobject]@{InputPath=$file.FullName;Type='Loose';EntryName=$null;InputName=$file.Name;Name=$file.Name;Converter='';Media=$true;Error='';SourceBlockReason=''})
            }
            if (-not $hasMedia) {$errorText='No supported disk images in this input.'}
        } catch {if ($checking) {throw};$errorText=$_.Exception.Message} finally {if ($archive) {$archive.Dispose()}}
        if ($entries.Count -eq 0) {$entries.Add([pscustomobject]@{InputPath=$file.FullName;Type=$(if ($isArchive) {'Zip'} else {'Loose'});EntryName=$null;InputName=$file.Name;Name=$file.Name;Converter='';Media=$false;Error=$errorText;SourceBlockReason=''})}
        foreach ($item in $entries) {
            if ($CancellationCheck -and $items.Count % 128 -eq 0) {& $CancellationCheck}
            $item.Error=$errorText
            if ($item.Media) {
                if ($Kind -eq 'ZX' -and [IO.Path]::GetExtension($item.Name) -ieq '.ipf') {$item.Name=[IO.Path]::ChangeExtension($item.Name,'.dsk').Replace('\','/');$item.Converter='HxC'}
                elseif ([IO.Path]::GetExtension($item.Name) -in '.nib','.nbz') {$item.Name=[IO.Path]::ChangeExtension($item.Name,'.g64').Replace('\','/');$item.Converter='Nib'}
            }
            if ($items.Count -ge 100000) {throw 'Conversion batch exceeds the output member limit; split it into smaller batches.'}
            $items.Add($item)
        }
    }}
    New-ConversionGroups $items.ToArray() $SourceRoot $DestinationRoot $Storage -CancellationCheck $CancellationCheck
}

function Get-ConversionDiskLabelKey([string]$Label) {
    # Decimal scripts and leading zeroes identify the same logical disk.
    Initialize-SourcePolicyNative
    return [OptiMiyoo.ConversionDiskLabels]::Label($Label)
}

function New-ConversionGroups([object[]]$Items,[string]$SourceRoot,[string]$DestinationRoot,[string]$Storage,[scriptblock]$CancellationCheck=$null) {
    if ($Storage -notin 'Auto','Zip','Loose','Folders') {throw 'Choose Auto, ZIPs, a folder per game or loose files.'}
    if ($Items.Count -gt 100000) {throw 'Conversion batch exceeds the output member limit.'}
    $prefix=[IO.Path]::GetFullPath($SourceRoot).TrimEnd('\','/')+'\';$auto=$Storage -eq 'Auto'
    # Auto keys are literal input paths; inferred game titles stay conservative.
    $groups=New-WindowsNameMap -InferredTitle:(-not $auto)
    $pathComparer=[OptiMiyoo.MediaTitleComparer]::Literal
    $lastArchivePath=$null;$lastArchiveRelative=$null;$lastArchiveIdentity=$null
    $pollIndex=0
    foreach ($item in $Items) {
        if ($CancellationCheck -and $pollIndex++ % 128 -eq 0) {& $CancellationCheck}
        $archive=$item.Type -eq 'Zip'
        if ($archive -and $lastArchiveIdentity -and [string]::Equals($item.InputPath,$lastArchivePath,[StringComparison]::Ordinal)) {
            # An archive's entries share one input path. Its validated name
            # can be reused without folding a distinct Windows spelling.
            $relative=$lastArchiveRelative
            $identity=$lastArchiveIdentity
        } else {
            $full=[IO.Path]::GetFullPath($item.InputPath)
            if (-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {throw 'Conversion source leaves SRC.'}
            $relative=$full.Substring($prefix.Length).Replace('\','/')
            if ($auto) {
                # Preserving the layout needs no inference from disk labels. Each
                # loose input keeps its own path; each ZIP remains one container.
                Assert-ConversionRelativeName $relative
                foreach ($part in $relative.Split('/')) {if ($part.StartsWith('.',[StringComparison]::Ordinal)) {throw 'A game or collection name starts with a dot; rename the input.'}}
                $identity=[pscustomobject]@{Stem=$relative;Tag='';Error=''}
            } else {$identity=Get-ConversionGameIdentity $relative $archive}
            if ($archive) {
                $lastArchivePath=$item.InputPath
                $lastArchiveRelative=$relative
                $lastArchiveIdentity=$identity
            }
        }
        $key='files:'+ $identity.Stem;if ($archive) {$key='zip:'+$relative}
        if (-not $groups.ContainsKey($key)) {
            if ($groups.Count -ge 20000) {throw 'Conversion batch exceeds the game limit.'}
            $source=$identity.Stem;if ($archive) {$source=$relative}
            $groups[$key]=[pscustomobject]@{Source=$source;SourceKey=$key;Stem=$identity.Stem;Items=[Collections.Generic.List[object]]::new();Paths=@();Error=$identity.Error;SourceBlockReason='';Plan=$null}
        }
        $group=$groups[$key]
        # An invariant title match can include distinct Windows spellings.
        # Retain every input in the failed group so none can be published or removed.
        if ([OptiMiyoo.MediaTitleComparer]::Literal.Compare($group.SourceKey,$key) -ne 0) {
            $group.Error='Ambiguous game names: rename inputs that differ only in Unicode spelling.'
        } elseif (-not $archive -and -not $auto -and [StringComparer]::Ordinal.Compare($identity.Stem,$group.Stem) -lt 0) {
            # Keep one original spelling without relying on the edition's input sort.
            $group.Stem=$identity.Stem
            $group.Source=$identity.Stem
            $group.SourceKey=$key
        }
        $item.PSObject.Properties.Add([Management.Automation.PSNoteProperty]::new('DiskTag',$identity.Tag))
        if ($item.PSObject.Properties['Error'] -and $item.Error) {$group.Error=$item.Error}
        if ($item.SourceBlockReason) {$group.SourceBlockReason=$item.SourceBlockReason}
        $group.Items.Add($item)
    }
    $result=@($groups.Values | Sort-Object Source)
    foreach ($group in $result) {
        # Keep an array even when a single disk needs no sorting.
        if ($group.Items.Count -eq 1) {$group.Items=$group.Items.ToArray()}
        else {$group.Items=@($group.Items | Sort-Object Name)}
        # Reporting and source ownership need every distinct native spelling,
        # including inputs in a conservatively refused inferred-title group.
        if ($group.Items.Count -eq 1) {
            $group.Paths=@($group.Items[0].InputPath)
        } else {
            $distinctSources=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $literalSources=@(foreach($item in $group.Items){if($distinctSources.Add($item.InputPath)){$item.InputPath}})
            $sourcePaths=[Collections.Generic.SortedSet[string]]::new($pathComparer)
            $group.Paths=@($literalSources | Sort-Object | Where-Object {$sourcePaths.Add($_)})
        }
        $names=[Collections.Generic.SortedDictionary[string,object]]::new($pathComparer);$tags=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($item in $group.Items) {
            if ($CancellationCheck -and $pollIndex++ % 128 -eq 0) {& $CancellationCheck}
            try {
                Assert-ConversionRelativeName $item.Name
                if ($names.ContainsKey($item.Name)) {throw 'Several input images have the same output name.'};$names[$item.Name]=$true
                if ($item.Type -eq 'Loose' -and $group.Items.Count -gt 1) {
                    if (-not $item.DiskTag -or -not $tags.Add((Get-ConversionDiskLabelKey $item.DiskTag))) {throw 'Ambiguous game set: repeated disk labels or mixed numbered and unnumbered files.'}
                }
            } catch {$group.Error=$_.Exception.Message}
        }
        if (-not $group.Error) {
            # Extension changes can turn a file into another member's parent.
            # Check the complete name set so input order and container layout
            # cannot hide a conflict; only walk each member's own ancestors.
            foreach ($name in $names.get_Keys()) {
                $parent=([string][IO.Path]::GetDirectoryName($name)).Replace('\','/')
                while ($parent) {
                    if ($names.ContainsKey($parent)) {$group.Error='A converted output file overlaps another output member directory.';break}
                    $parent=([string][IO.Path]::GetDirectoryName($parent)).Replace('\','/')
                }
                if ($group.Error) {break}
            }
        }
        $folder=$Storage -eq 'Folders';$loose=($Storage -eq 'Loose' -or ($auto -and $group.Items[0].Type -eq 'Loose'));$relativeData=$group.Stem
        # System PowerShell strips a trailing NEL or NBSP from a folder path.
        # Reject the affected group before its shortened path can claim a peer.
        if ($folder -and $relativeData -cmatch '[\u0085\u00A0]\z') {
            if(-not $group.Error){$group.Error='Windows PowerShell cannot preserve the final space or line break in this game folder name. Rename the game or choose ZIP storage. Original kept.'}
            continue
        }
        if ($Storage -eq 'Zip') {$relativeData+='.zip'}
        $writes=[Collections.Generic.List[object]]::new();$primary=$null
        if ($loose) {
            $parent=([string][IO.Path]::GetDirectoryName($group.Stem)).Replace('\','/')
            foreach ($item in $group.Items) {
                if ($CancellationCheck -and $pollIndex++ % 128 -eq 0) {& $CancellationCheck}
                $name=$item.Name;if ($parent) {$name=$parent+'/'+$name}
                $write=[pscustomobject]@{Name=$name;Destination=[IO.Path]::GetFullPath((Join-Path $DestinationRoot $name));Folder=$false;Role='Data';MemberName=$item.Name}
                $writes.Add($write)
                # Report a disk path even when a companion sorts before every disk.
                if ($item.Media -and $null -eq $primary) {$primary=$write}
            }
        } else {$writes.Add([pscustomobject]@{Name=$relativeData;Destination=[IO.Path]::GetFullPath((Join-Path $DestinationRoot $relativeData));Folder=$folder;Role='Data';MemberName=$null})}
        if ($null -eq $primary) {$primary=$writes[0]}
        $group.Plan=[pscustomobject]@{Destination=$primary.Destination;RelativeData=$primary.Name;LooseFiles=$loose;DataWrites=$writes.ToArray()}
    }
    $owners=[Collections.Generic.SortedDictionary[string,object]]::new($pathComparer)
    foreach ($group in $result) {
        # Skipped or invalid inputs cannot write outputs or claim their paths.
        if ($group.Error) {continue}
        foreach ($write in $group.Plan.DataWrites) {
            $path=$write.Destination.TrimEnd('\','/');if (-not $owners.ContainsKey($path)) {$owners[$path]=[Collections.Generic.List[object]]::new()};$owners[$path].Add($group)
        }
    }
    # Keep the latest event per path, then visit each owner list once. Repeated
    # descendants must not repeatedly traverse every owner of a shared parent.
    $marks=[Collections.Generic.SortedDictionary[string,object]]::new($pathComparer);$markState=[pscustomobject]@{Sequence=0L}
    $markOwners={param([string]$Path,[string]$Reason)
        $markState.Sequence++
        $marks[$Path]=[pscustomobject]@{Owners=$owners[$Path];Sequence=$markState.Sequence;Message=$Reason}
    }
    foreach ($path in @($owners.Keys)) {
        if ($CancellationCheck -and $pollIndex++ % 128 -eq 0) {& $CancellationCheck}
        if ($owners[$path].Count -gt 1) {& $markOwners $path 'Several games share an output filename. Rename the conflicting images or choose ZIPs or folders.'}
        $parent=[IO.Path]::GetDirectoryName($path)
        while ($parent) {
            if ($owners.ContainsKey($parent)) {
                & $markOwners $path 'A game output overlaps another output folder or file.'
                & $markOwners $parent 'A game output overlaps another output folder or file.'
            }
            $parent=[IO.Path]::GetDirectoryName($parent)
        }
    }
    $latest=[Collections.Generic.SortedDictionary[string,object]]::new($pathComparer)
    foreach($mark in $marks.Values){
        foreach($group in $mark.Owners){
            if(-not $latest.ContainsKey($group.SourceKey) -or $mark.Sequence -gt $latest[$group.SourceKey].Sequence){
                $latest[$group.SourceKey]=[pscustomobject]@{Group=$group;Sequence=$mark.Sequence;Message=$mark.Message}
            }
        }
    }
    foreach($mark in $latest.Values){$mark.Group.Error=$mark.Message}
    return $result
}

function Test-ConversionReferenceTarget([string]$Path,$Targets) {
    if($Targets.Exact.Contains($Path)){return $true}
    $parent=[IO.Path]::GetDirectoryName($Path)
    while($parent){if($Targets.Folders.Contains($parent)){return $true};$parent=[IO.Path]::GetDirectoryName($parent)}
    return $false
}

function New-ConversionDescriptorCache([string]$Root) {
    # A newly discovered descriptor must not reuse another filename's text.
    return [pscustomobject]@{Root=[IO.Path]::GetFullPath($Root).TrimEnd('\','/');Entries=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));Characters=0L;
        MaximumDescriptors=4096;MaximumCharacters=16MB;Disabled=$false;Closed=$false}
}

function Clear-ConversionDescriptorCache($Cache) {
    $failure=$null
    try {
        foreach($entry in $Cache.Entries.Values){
            try {$entry.Lease.Dispose()}
            catch {if($null -eq $failure){$failure=$_}}
        }
    } finally {$Cache.Entries.Clear();$Cache.Characters=0L}
    if($failure){throw $failure}
}

function Close-ConversionDescriptorCache($Cache) {
    if($Cache -and -not $Cache.Closed){try{Clear-ConversionDescriptorCache $Cache}finally{$Cache.Closed=$true}}
}

function Reset-ConversionDescriptorCacheTargets($Cache,[object[]]$Targets) {
    if(-not $Cache -or $Cache.Closed -or -not $Cache.Entries.Count){return}
    $paths=[pscustomobject]@{Exact=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase));Folders=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase))}
    foreach($target in $Targets){[void]$paths.Exact.Add($target.Destination);if($target.Folder){[void]$paths.Folders.Add($target.Destination)}}
    foreach($path in @($Cache.Entries.Keys)){
        if(Test-ConversionReferenceTarget $path $paths){
            $entry=$Cache.Entries[$path];$entry.Lease.Dispose();$Cache.Characters-=$entry.Characters;$Cache.Entries.Remove($path)
        }
    }
}

function Read-ConversionDescriptorText([string]$Path,[string]$Root,[string]$Description,$Cache=$null,[switch]$RequireHeld,$Utf8Preamble=$null) {
    if($null -ne $Utf8Preamble -and $Utf8Preamble -isnot [Management.Automation.PSReference]){throw 'UTF-8 preamble metadata requires a caller-owned reference.'}
    if($null -ne $Utf8Preamble){$Utf8Preamble.Value=$false}
    if($RequireHeld -and (-not $Cache -or $Cache.Disabled -or $Cache.Closed)){throw 'Conversion ownership could not remain protected through publication. Use a smaller or separate DST; previous output kept.'}
    if(-not $Cache){return Read-OptiTextFile $Path 1MB $Description $Root -Utf8Preamble $Utf8Preamble}
    if($Cache.Closed -or -not $Cache.Root.Equals([IO.Path]::GetFullPath($Root).TrimEnd('\','/'),[StringComparison]::OrdinalIgnoreCase)){throw 'Conversion descriptor cache is closed or belongs to another output root.'}
    if($Cache.Disabled){return Read-OptiTextFile $Path 1MB $Description $Root -Utf8Preamble $Utf8Preamble}
    $pathFull=[IO.Path]::GetFullPath($Path)
    if($Cache.Entries.ContainsKey($pathFull)){
        $entry=$Cache.Entries[$pathFull]
        # A cached value is usable only while its original file and ancestors
        # remain pinned. Never turn an unexpectedly disposed lease into a hit.
        if(-not $entry.Lease.Stream -or -not $entry.Lease.Stream.CanRead){throw 'Conversion descriptor lease was released unexpectedly.'}
        if($null -ne $Utf8Preamble){$Utf8Preamble.Value=[bool]$entry.Utf8Preamble}
        return $entry.Text
    }
    if($Cache.Entries.Count -ge $Cache.MaximumDescriptors){
        if($RequireHeld){throw 'Conversion ownership exceeds its protected descriptor budget. Use a smaller or separate DST; previous output kept.'}
        Clear-ConversionDescriptorCache $Cache;$Cache.Disabled=$true
        return Read-OptiTextFile $Path 1MB $Description $Root -Utf8Preamble $Utf8Preamble
    }
    $lease=$null
    try {
        Assert-SourcePolicyPath $pathFull $Root;Initialize-SourcePolicyNative
        # File content stays immutable, while publication-compatible ancestor
        # sharing permits unrelated sibling outputs to move during this batch.
        $lease=[OptiMiyoo.SourceRemovalLeaseV128]::OpenReadForPublication($pathFull)
        $hasUtf8Preamble=$false;$text=Read-OptiBoundedText $lease.Stream 1MB $Description $lease.Stream.Length -Utf8Preamble ([ref]$hasUtf8Preamble)
        [long]$characters=$pathFull.Length+$text.Length
        if($characters -gt $Cache.MaximumCharacters-$Cache.Characters){
            if($RequireHeld){throw 'Conversion ownership exceeds its protected descriptor text budget. Use a smaller or separate DST; previous output kept.'}
            Clear-ConversionDescriptorCache $Cache;$Cache.Disabled=$true
        }else{
            $Cache.Entries[$pathFull]=[pscustomobject]@{Text=$text;Utf8Preamble=$hasUtf8Preamble;Lease=$lease;Characters=$characters}
            $Cache.Characters+=$characters;$lease=$null
        }
        if($null -ne $Utf8Preamble){$Utf8Preamble.Value=$hasUtf8Preamble}
        return $text
    } finally {if($lease){$lease.Dispose()}}
}

function Get-ConversionCueDependencies([string]$Path,[string]$Root,$DescriptorCache=$null,[switch]$RequireHeld) {
    $text=Read-ConversionDescriptorText $Path $Root 'Existing CUE' $DescriptorCache -RequireHeld:$RequireHeld
    $lines=@($text -split '\r\n|\r|\n');$count=0
    if($lines.Count -gt 16384){throw 'Existing CUE exceeds the supported line count; output kept.'}
    foreach($line in $lines){
        if($line.Length -gt 8192){throw 'Existing CUE contains an overlong line; output kept.'}
        $track=Get-ConversionCueReference $line 'An existing CUE has an unreadable FILE reference; output kept.'
        if($null -eq $track){continue}
        if(++$count -gt 1024){throw 'Existing CUE exceeds the supported reference limit.'}
        $track=$track.Replace('/','\')
        if($track.StartsWith('\\?\',[StringComparison]::Ordinal) -or $track.StartsWith('\\.\',[StringComparison]::Ordinal)){throw 'An existing CUE has an unsupported device path; output kept.'}
        $colon=$track.IndexOf(':');if($colon -ge 0 -and ($colon -ne 1 -or $track.IndexOf(':',2) -ge 0)){throw 'An existing CUE has an unsupported stream or path syntax; output kept.'}
        # A leading slash belongs to the descriptor's volume, not the process drive.
        if($track.StartsWith('\',[StringComparison]::Ordinal) -and -not $track.StartsWith('\\',[StringComparison]::Ordinal)){$track=[IO.Path]::Combine([IO.Path]::GetPathRoot($Path),$track.TrimStart('\'))}
        elseif(-not [IO.Path]::IsPathRooted($track)){$track=Join-Path ([IO.Path]::GetDirectoryName($Path)) $track}
        [IO.Path]::GetFullPath($track)
    }
    if(-not $count){throw 'Existing CUE contains no FILE references; output kept.'}
}

function Assert-ConversionGroupOwnership($Group,[string]$DestinationRoot,$DescriptorCache=$null,[switch]$ProtectedPublication,[object[]]$CapturedTargets=@(),[object[]]$PrivateTargets=@()) {
    $root=[IO.Path]::GetFullPath($DestinationRoot).TrimEnd('\','/')
    $names=$null;$directories=$null
    if($DescriptorCache -and ($DescriptorCache.Closed -or -not $DescriptorCache.Root.Equals($root,[StringComparison]::OrdinalIgnoreCase))){throw 'Conversion descriptor cache is closed or belongs to another output root.'}
    $targets=[pscustomobject]@{Exact=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase));Folders=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase))}
    $checkedWrites=@($Group.Plan.DataWrites);$referenceTargets=$checkedWrites;$privatePaths=$null
    if($ProtectedPublication){
        if(-not $DescriptorCache -or $DescriptorCache.Disabled -or $DescriptorCache.Closed){throw 'Conversion ownership could not remain protected through publication. Use a smaller or separate DST; previous output kept.'}
        # Captured targets are temporarily absent. Their trusted backup guards
        # protect the old bytes; this scan protects their foreign descriptors.
        $referenceTargets=@($CapturedTargets);$checkedWrites=@()
        $privatePaths=[pscustomobject]@{Exact=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase));Folders=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase))}
        foreach($private in $PrivateTargets){[void]$privatePaths.Exact.Add($private.Destination);if($private.Folder){[void]$privatePaths.Folders.Add($private.Destination)}}
    }
    foreach($write in (Get-SourcePolicyPublicationTargets $referenceTargets)){[void]$targets.Exact.Add($write.Destination);if($write.Folder){[void]$targets.Folders.Add($write.Destination)}}
    foreach ($write in $checkedWrites) {
        if (-not $write.Destination.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)) {throw 'Conversion output leaves DST.'}
        Assert-PlainOutputParents $write.Destination $DestinationRoot
        if (-not (Test-Path -LiteralPath $write.Destination)) {continue}
        $existing=Get-Item -LiteralPath $write.Destination -Force
        if (($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) -or [bool]$existing.PSIsContainer -ne [bool]$write.Folder) {throw 'Existing output is a link or has the wrong type; it was kept.'}
        if ($null -eq $names -and ($write.Folder -or -not $Group.Plan.LooseFiles)) {
            # Only an existing folder or archive needs its allowed member tree.
            # Use Windows filename identity and keep the foreign-reference scan independent.
            $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $directories=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($item in $Group.Items) {
                [void]$names.Add($item.Name)
                $parent=([string][IO.Path]::GetDirectoryName($item.Name)).Replace('\','/')
                while ($parent -and $directories.Add($parent)) {
                    $parent=([string][IO.Path]::GetDirectoryName($parent)).Replace('\','/')
                }
            }
        }
        if ($write.Folder) {
            $prefix=$existing.FullName.TrimEnd('\','/')+'\';$pending=New-Object 'System.Collections.Generic.Stack[string]';$pending.Push($existing.FullName);$count=0
            while ($pending.Count) {foreach ($entry in @(Get-ChildItem -LiteralPath $pending.Pop() -Force)) {
                if (++$count -gt 100000) {throw 'Existing output ownership inspection exceeds its entry limit.'}
                if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Existing output contains a link; it was kept.'}
                $name=$entry.FullName.Substring($prefix.Length).Replace('\','/')
                if ($entry.PSIsContainer) {
                    if (-not $directories.Contains($name)) {throw 'Existing game folder contains unrelated folders; it was kept.'}
                    $pending.Push($entry.FullName)
                } elseif (-not $names.Contains($name)) {throw 'Existing game folder contains unrelated files; it was kept.'}
            }}
        } elseif (-not $Group.Plan.LooseFiles) {
            $archive=Open-ArchiveWithBudget -Path $existing.FullName -Profile Floppy
            try {foreach ($entry in $archive.Entries) {
                $name=$entry.FullName.Replace('\','/')
                if ($name.EndsWith('/',[StringComparison]::Ordinal)) {
                    if (-not $directories.Contains($name.TrimEnd('/'))) {throw 'Existing ZIP contains unrelated folders; it was kept.'}
                } elseif (-not $names.Contains($name)) {throw 'Existing ZIP contains unrelated files; it was kept.'}
            }} finally {$archive.Dispose()}
        }
    }
    # Converting cannot replace an image already owned by a playlist.
    $pending=New-Object 'System.Collections.Generic.Stack[string]';$pending.Push($root);$count=0
    while ($pending.Count) {
        $directory=[IO.DirectoryInfo]::new($pending.Pop())
        # Keep the provider's directory-first order, including hidden/system
        # entries, while processing each entry without first building an array.
        foreach ($directoriesOnly in $true,$false) {
            if ($directoriesOnly) {$entries=$directory.EnumerateDirectories()}
            else {$entries=$directory.EnumerateFiles()}
            $iterator=$entries.GetEnumerator()
            try {
                while ($iterator.MoveNext()) {
                    $entry=$iterator.Current
                    if (++$count -gt 100000) {throw 'Output ownership inspection exceeds its entry limit.'}
                    if($privatePaths -and (Test-ConversionReferenceTarget $entry.FullName $privatePaths)){continue}
                    if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'An output link prevents checking playlist ownership.'}
                    if ($directoriesOnly) {$pending.Push($entry.FullName);continue}
                    if($entry.Extension -eq '.cue'){
                        # A standalone game descriptor owns its tracks even without an M3U.
                        # Only descriptors replaced by this exact output set are exempt.
                        if(Test-ConversionReferenceTarget $entry.FullName $targets){continue}
                        foreach($reference in @(Get-ConversionCueDependencies $entry.FullName $DestinationRoot $DescriptorCache -RequireHeld:$ProtectedPublication)){
                            if(Test-ConversionReferenceTarget $reference $targets){throw 'An existing CUE uses this conversion output; use a separate DST.'}
                        }
                        continue
                    }
                    if ($entry.Extension -notin '.m3u','.m3u8') {continue}
                    # A descriptor supplied by this exact output set is replaced with it.
                    if(Test-ConversionReferenceTarget $entry.FullName $targets){continue}
                    $utf8Preamble=$false
                    $text=Read-ConversionDescriptorText $entry.FullName $DestinationRoot 'Existing playlist' $DescriptorCache -RequireHeld:$ProtectedPublication -Utf8Preamble ([ref]$utf8Preamble)
                    $referenceBudget=New-OptiPlaylistReferenceBudget;$lineNumber=0
                    foreach ($line in @($text -split '\r\n|\r|\n')) {
                        $literalPreamble=$utf8Preamble -and $lineNumber -eq 0;$lineNumber++
                        foreach($candidate in (Get-OptiPlaylistGuardCandidates -Reference $line -Budget $referenceBudget -Utf8Preamble:$literalPreamble)) {
                            $reference=$candidate.Replace('/','\')
                            if($reference.StartsWith('\\?\',[StringComparison]::Ordinal) -or $reference.StartsWith('\\.\',[StringComparison]::Ordinal)){throw 'An existing playlist has an unsupported device path; output kept.'}
                            $colon=$reference.IndexOf(':');if($colon -ge 0 -and ($colon -ne 1 -or $reference.IndexOf(':',2) -ge 0)){throw 'An existing playlist has an unsupported stream or path syntax; output kept.'}
                            if($reference.StartsWith('\',[StringComparison]::Ordinal) -and -not $reference.StartsWith('\\',[StringComparison]::Ordinal)){$reference=[IO.Path]::Combine([IO.Path]::GetPathRoot($entry.DirectoryName),$reference.TrimStart('\'))}
                            elseif(-not [IO.Path]::IsPathRooted($reference)){$reference=[IO.Path]::Combine($entry.DirectoryName,$reference)}
                            $reference=[IO.Path]::GetFullPath($reference)
                            $references=New-Object 'System.Collections.Generic.List[string]';$references.Add($reference)
                            if ([IO.Path]::GetExtension($reference) -ieq '.cue') {
                                if(-not $reference.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'An existing playlist references a CUE outside DST. Output left alone; use a separate DST.'}
                                # An ordinary ZIP#Disc.cue reference is not itself a CUE file.
                                # Follow a literal interpretation only when it exists in DST.
                                if(Test-Path -LiteralPath $reference){foreach($track in @(Get-ConversionCueDependencies $reference $DestinationRoot $DescriptorCache -RequireHeld:$ProtectedPublication)){$references.Add($track)}}
                            }
                            foreach ($owned in $references) {if(Test-ConversionReferenceTarget $owned $targets){throw 'An existing playlist uses this conversion output; use a separate DST.'}}
                        }
                    }
                }
            } finally {$iterator.Dispose()}
        }
    }
}

function New-ConversionArchive([string]$Directory,[string]$Destination) {
    $prefix=$Directory.TrimEnd('\','/')+'\';$expected=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $directories=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $zip=[IO.Compression.ZipFile]::Open($Destination,[IO.Compression.ZipArchiveMode]::Create)
    try {foreach ($file in @(Get-ChildItem -LiteralPath $Directory -File -Recurse -Force | Sort-Object FullName)) {
        $name=$file.FullName.Substring($prefix.Length).Replace('\','/');Assert-ConversionRelativeName $name
        # VICE needs explicit parents ahead of their members for ZIP playlists.
        for ($slash=$name.IndexOf([char]'/');$slash -ge 0;$slash=$name.IndexOf([char]'/',$slash+1)) {
            $directoryEntry=$name.Substring(0,$slash+1)
            if ($directories.Add($directoryEntry)) {[void]$zip.CreateEntry($directoryEntry)}
        }
        $entry=$zip.CreateEntry($name,[IO.Compression.CompressionLevel]::Optimal);$input=$null;$output=$null
        try {$input=$file.OpenRead();$output=$entry.Open();$input.CopyTo($output)} finally {try {if ($output) {$output.Dispose()}} finally {if ($input) {$input.Dispose()}}}
        $expected[$name]=[pscustomobject]@{Hash=(Get-SourcePolicyHash $file.FullName);Length=$file.Length}
    }} finally {$zip.Dispose()}
    $archive=Open-ArchiveWithBudget -Path $Destination -Profile Floppy
    try {
        $actual=Invoke-ArchiveSandbox -ZipPath $Destination -Archive $archive -Profile Floppy -Operation Hash
        if ($actual.get_Count() -ne $expected.get_Count()) {throw 'Converted ZIP member count changed.'}
        foreach ($name in $expected.get_Keys()) {if (-not $actual.ContainsKey($name) -or $actual[$name].Hash -ne $expected[$name].Hash -or $actual[$name].Length -ne $expected[$name].Length) {throw 'Converted ZIP failed content verification.'}}
    } finally {$archive.Dispose()}
}

function Remove-ConversionScratchDirectory([string]$Path,[string]$Root,[string]$Identity) {
    try {
        if (Test-Path -LiteralPath $Path) {
            Remove-SourcePolicyOwnedPath -Path $Path -Root $Root -Identity $Identity -MaximumEntries 400005
        }
    } catch {
        # The cleanup and its warning must leave the published result or the
        # primary error intact. Later owned scratch directories still close.
        try {Write-Notice 'WARNING' ('Could not remove temporary conversion folder '+$Path+'. '+$_.Exception.Message)}
        catch {}
    }
}

function Save-ConversionGroup($Group,[string]$ConvertedDirectory,[string]$DestinationRoot,[bool]$Overwrite,$DescriptorCache=$null,$OutputLocks=$null) {
    if($null -ne $OutputLocks -and ($OutputLocks -isnot [Collections.Generic.List[IDisposable]] -or $OutputLocks.Count -ne 0)){throw 'Conversion publication requires an empty caller-owned output lease collection.'}
    $locks=$OutputLocks;if($null -eq $locks){$locks=New-Object 'Collections.Generic.List[IDisposable]'};$locksTransferred=$false
    $ownsCache=$false
    if(-not $DescriptorCache){$DescriptorCache=New-ConversionDescriptorCache $DestinationRoot;$ownsCache=$true}
    $staged=New-Object 'System.Collections.Generic.List[object]';$backups=New-Object 'System.Collections.Generic.List[object]';$installed=New-Object 'System.Collections.Generic.List[object]';$parents=New-Object 'System.Collections.Generic.List[IDisposable]'
    try {
        Assert-ConversionGroupOwnership $Group $DestinationRoot $DescriptorCache
        foreach ($write in $Group.Plan.DataWrites) {
            $parent=[IO.Path]::GetDirectoryName($write.Destination);$anchor=$parent
            while (-not [IO.Directory]::Exists($anchor)) {$anchor=[IO.Path]::GetDirectoryName($anchor)}
            $parents.Add((Open-SourcePolicyDirectoryLease $anchor));[void][IO.Directory]::CreateDirectory($parent)
            if ($parent -ne $anchor) {$parents.Add((Open-SourcePolicyDirectoryLease $parent))}
            $container=Join-Path $parent ('.ppg_'+[Guid]::NewGuid().ToString('N').Substring(0,12)+'.tmp')
            # Never adopt a pre-existing path, even when a generated name collides.
            New-SourcePolicyOwnedDirectory $container
            $output=[pscustomobject]@{Container=$container;Identity='';Staged=(Join-Path $container 'data');Destination=$write.Destination;Folder=$write.Folder;Hash=$null;Manifest=$null;Preserve=$false};$staged.Add($output)
            $containerLease=Open-SourcePolicyDirectoryLease $container;$parents.Add($containerLease);$output.Identity=$containerLease.DirectoryIdentity
            if ($write.Folder) {
                [void][IO.Directory]::CreateDirectory($output.Staged);$manifest=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($item in $Group.Items) {
                    $source=Join-Path $ConvertedDirectory $item.Name;$target=Join-Path $output.Staged $item.Name
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target));[IO.File]::Copy($source,$target)
                    $manifest[$item.Name.Replace('/','\')]=@{Hash=(Get-SourcePolicyHash $source);Length=(Get-Item -LiteralPath $source).Length}
                };$output.Manifest=$manifest
            } elseif ($Group.Plan.LooseFiles) {[IO.File]::Copy((Join-Path $ConvertedDirectory $write.MemberName),$output.Staged);$output.Hash=Get-SourcePolicyHash (Join-Path $ConvertedDirectory $write.MemberName)}
            else {New-ConversionArchive $ConvertedDirectory $output.Staged;$output.Hash=Get-SourcePolicyHash $output.Staged}
        }
        Assert-ConversionGroupOwnership $Group $DestinationRoot $DescriptorCache
        Reset-ConversionDescriptorCacheTargets $DescriptorCache (@($Group.Plan.DataWrites)+@($staged | ForEach-Object {[pscustomobject]@{Destination=$_.Container;Folder=$true}}))
        foreach ($output in $staged) {
            if (Test-Path -LiteralPath $output.Destination) {
                if (-not $Overwrite) {throw 'An output appeared during conversion; rerun to choose overwrite.'}
                $backup=Join-Path ([IO.Path]::GetDirectoryName($output.Destination)) ('.ppg_'+[Guid]::NewGuid().ToString('N').Substring(0,12)+'.backup')
                $alternate=Move-SourcePolicyPublicationPath $output.Destination $backup ([bool]$output.Folder)
                $backups.Add([pscustomobject]@{Path=$backup;Destination=$output.Destination;Folder=$output.Folder;AlternatePath=$alternate})
            }
        }
        if($backups.Count){
            $capturedTargets=@($backups | ForEach-Object {[pscustomobject]@{Destination=$_.Destination;Folder=$_.Folder;AlternatePath=$_.AlternatePath}})
            $privateTargets=@($backups | ForEach-Object {[pscustomobject]@{Destination=$_.Path;Folder=$_.Folder}})+@($staged | ForEach-Object {[pscustomobject]@{Destination=$_.Container;Folder=$true}})
            Assert-ConversionGroupOwnership $Group $DestinationRoot $DescriptorCache -ProtectedPublication -CapturedTargets $capturedTargets -PrivateTargets $privateTargets
        }
        foreach ($output in $staged) {if ($output.Folder) {[IO.Directory]::Move($output.Staged,$output.Destination)} else {[IO.File]::Move($output.Staged,$output.Destination)};$installed.Add($output)}
        # Own verification leases before the helper can be interrupted at return.
        $null=Open-SourcePolicyOutputs $staged.ToArray() -OutputLocks $locks
        foreach ($backup in $backups) {try {Remove-SourcePolicyOwnedPath -Path $backup.Path -Root $DestinationRoot} catch {Write-Notice 'WARNING' ('Could not remove previous output backup: '+$backup.Path)}}
        $locksTransferred=$true
        return [pscustomobject]@{Outputs=$staged.ToArray();Locks=$locks;Replaced=($backups.Count -gt 0)}
    } catch {
        $message=$_.Exception.Message
        if ($locks) {foreach ($lock in $locks) {$lock.Dispose()}};$locks=$null
        for ($i=$installed.Count-1;$i -ge 0;$i--) {
            $output=$installed[$i]
            # Failed verification can mean another program replaced this path.
            # Retain rollback data instead of deleting it as temporary output.
            $output.Preserve=$true
            try {
                if ($output.Folder) {[IO.Directory]::Move($output.Destination,$output.Staged)} else {[IO.File]::Move($output.Destination,$output.Staged)}
                $message+=' New output moved back to: '+$output.Staged+'.'
            } catch {$message+=' Could not move output back from: '+$output.Destination+'.'}
        }
        for ($i=$backups.Count-1;$i -ge 0;$i--) {try {if ($backups[$i].Folder) {[IO.Directory]::Move($backups[$i].Path,$backups[$i].Destination)} else {[IO.File]::Move($backups[$i].Path,$backups[$i].Destination)}} catch {Write-Notice 'WARNING' ('Could not restore previous output from: '+$backups[$i].Path)}}
        throw $message
    } finally {
        try {
            if(-not $locksTransferred -and $locks){foreach($lock in $locks){$lock.Dispose()}}
            Reset-ConversionDescriptorCacheTargets $DescriptorCache @($staged | ForEach-Object {[pscustomobject]@{Destination=$_.Container;Folder=$true}})
            foreach ($parent in $parents) {$parent.Dispose()}
            foreach ($output in $staged) {
                if (-not $output.Preserve -and $output.Identity) {
                    Remove-ConversionScratchDirectory $output.Container $DestinationRoot $output.Identity
                }
            }
        } finally {if($ownsCache){Close-ConversionDescriptorCache $DescriptorCache}}
    }
}

function Invoke-ConversionGroupBatch([object[]]$Groups,[string]$Root,[string]$SourcePolicy,[string]$Existing,[scriptblock]$Convert) {
    $sourceRoot=Join-Path $Root 'SRC';$destinationRoot=Join-Path $Root 'DST';$policy=$Existing
    $sourcePlan=New-SourcePolicyPlan $sourceRoot $SourcePolicy
    foreach ($group in $Groups) {Add-SourcePolicyJob $sourcePlan $group.SourceKey $group.Paths $group.SourceBlockReason}
    $script:Total=$Groups.Count;$script:Processed=0;$script:Ok=0;$script:Skipped=0;$script:Failed=0
    $descriptorCache=New-ConversionDescriptorCache $destinationRoot
    try {
    Complete-PreparationProgress
    foreach ($group in $Groups) {
        $brokerJob=Set-ApplicationCurrentJob $group.SourceKey -PassThru
        $script:UiGame=$group.Source;$script:UiLastStage=''
        $temp=$null;$tempOwned=$false;$tempIdentity='';$tempLease=$null;$commit=$null;$outputLocks=New-Object 'Collections.Generic.List[IDisposable]';$leases=New-Object 'System.Collections.Generic.List[IDisposable]';$hashes=@{}
        try {
            Write-Event 'GAME' ('{0}/{1} | {2}' -f ($script:Processed+1),$script:Total,$group.Source)
            if ($group.Error) {
                if ($group.Error -eq 'No supported disk images in this input.') {
                    $script:Skipped++
                    Set-GameOutcomeDisplay Skipped $group.Error
                    Write-Notice 'SKIP' $group.Error
                    continue
                }
                throw $group.Error
            }
            if ($brokerJob.BlockedReason) {throw $brokerJob.BlockedReason}
            $conflicts=@($group.Plan.DataWrites | Where-Object {Test-Path -LiteralPath $_.Destination});$overwrite=$false
            if ($conflicts.Count) {
                $choice=$policy
                while ($choice -eq 'Ask') {
                    $answer=Read-ApplicationOverwriteChoice
                    $choice=ConvertFrom-OverwriteAnswer $answer
                    if ($choice -eq 'OverwriteAll') {$policy='Overwrite';$choice='Overwrite'}
                    elseif ($choice -eq 'SkipAll') {$policy='Skip';$choice='Skip'}
                    elseif ($choice -notin 'Overwrite','Skip') {$choice='Ask'}
                }
                if ($choice -eq 'Skip') {
                    $script:Skipped++
                    Set-GameOutcomeDisplay Skipped 'Existing output kept.'
                    Write-Notice 'SKIP' ($group.Source+' - existing output kept.')
                    continue
                }
                $overwrite=$true
            }
            Assert-ConversionGroupOwnership $group $destinationRoot $descriptorCache
            $renamedNames=Get-ConversionRenameMap $group.Items
            foreach ($path in $group.Paths) {$leases.Add((Open-SourcePolicyReadLease $path $sourceRoot));$hashes[[IO.Path]::GetFullPath($path)]=Get-SourcePolicyHash $path}
            $temp=Join-Path (Get-OptiScratchRoot) ('ppg_'+[Guid]::NewGuid().ToString('N').Substring(0,12))
            New-SourcePolicyOwnedDirectory $temp;$tempOwned=$true
            $tempLease=Open-SourcePolicyDirectoryLease $temp;$tempIdentity=$tempLease.DirectoryIdentity
            $inputDir=Join-Path $temp 'i';$convertedDir=Join-Path $temp 'o'
            [void][IO.Directory]::CreateDirectory($inputDir);[void][IO.Directory]::CreateDirectory($convertedDir)
            if ($group.Items[0].Type -eq 'Zip') {
                $zipPath=$group.Paths[0];$archive=Open-ArchiveWithBudget -Path $zipPath -Profile Floppy
                try {
                    if($renamedNames.Count){foreach($entry in $archive.Entries){
                        if([IO.Path]::GetExtension($entry.FullName) -in '.m3u','.m3u8','.cue' -and $entry.Length -gt 1MB){throw ('Supplied conversion descriptor exceeds its supported text size limit: '+$entry.FullName)}
                    }}
                    $null=Invoke-ArchiveSandbox -ZipPath $zipPath -Archive $archive -Profile Floppy -Operation Extract -Destination $inputDir
                } finally {$archive.Dispose()}
            } else {foreach ($item in $group.Items) {
                $staged=Join-Path $inputDir $item.InputName;[IO.File]::Copy($item.InputPath,$staged)
                if ((Get-SourcePolicyHash $staged) -ne $hashes[[IO.Path]::GetFullPath($item.InputPath)]) {throw 'Staged disk differs from its original.'}
            }}
            Assert-ConversionGroupDescriptorTargets $group $inputDir $renamedNames
            $index=0;$mediaCount=@($group.Items | Where-Object {$_.Media}).Count
            foreach ($item in $group.Items) {
                $source=Join-Path $inputDir $item.InputName;$target=Join-Path $convertedDir $item.Name
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                if ($item.Media) {Show-Stage ('Preparing disk '+($index+1)+'/'+$mediaCount) $item.InputName}
                else {Show-Stage 'Copying companion file' $item.InputName}
                & $Convert $item $source $target $temp $index $mediaCount
                if ($item.Media) {$index++}
            }
            foreach ($path in $group.Paths) {if ((Get-SourcePolicyHash $path) -ne $hashes[[IO.Path]::GetFullPath($path)]) {throw 'Source changed during conversion; original kept.'}}
            Show-Stage 'Checking prepared output' $group.Source
            $commit=Save-ConversionGroup $group $convertedDir $destinationRoot $overwrite $descriptorCache -OutputLocks $outputLocks
            Complete-SourcePolicyJob $sourcePlan $group.SourceKey $hashes $commit.Outputs
            Complete-ApplicationCurrentJob
            $script:Ok++
            Set-GameOutcomeDisplay Ready $group.Plan.RelativeData
            Write-Notice 'READY' ($group.Source+' | prepared for final checks: '+$group.Plan.RelativeData)
        } catch {
            $script:Failed++
            Set-GameOutcomeDisplay Failed $group.Source
            Write-Notice 'FAILED' ($group.Source+' | '+$_.Exception.Message)
            Write-Log ($_ | Out-String)
        }
        finally {
            foreach ($lease in $leases) {$lease.Dispose()}
            foreach ($lock in $outputLocks) {$lock.Dispose()}
            if ($tempLease) {$tempLease.Dispose()}
            if ($tempOwned -and $tempIdentity) {Remove-ConversionScratchDirectory $temp (Get-OptiScratchRoot) $tempIdentity}
            $script:Processed++; $script:UiSetOutcome=''
        }
    }
    Invoke-SourcePolicyCleanup $sourcePlan {param($kind,$message) Write-Notice $kind $message}
    Show-ClosingPanel
    if ($script:Failed -or (Get-SourcePolicySummary $sourcePlan).Failed) {return 1};return 0
    } finally {Close-ConversionDescriptorCache $descriptorCache}
}
