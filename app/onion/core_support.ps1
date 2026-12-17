# Parse only straightforward shell commands, never execute a launcher. Quoted
# examples and comments are data, not evidence of a selected emulator core.
function Get-LauncherCommands([string]$Launch) {
    if ($Launch.Length -gt 262144) {throw 'launch.sh exceeds the supported 256 KiB text limit.'}
    $commands=New-Object 'System.Collections.Generic.List[object]'
    $tokens=New-Object 'System.Collections.Generic.List[object]'
    $word=New-Object Text.StringBuilder
    $quote=[char]0; $started=$false; $literalDollar=$false
    $assignmentName=$null; $assignmentEligible=$true; $actualCommandSubstitution=$false
    $text=$Launch+"`n"
    for ($i=0; $i -lt $text.Length; $i++) {
        $c=$text[$i]
        if ($quote -eq [char]39) {
            if ($c -eq [char]39) {$quote=[char]0}
            else {[void]$word.Append($c); if ($c -eq '$') {$literalDollar=$true}}
            continue
        }
        if ($c -eq '\') {
            if ($i+1 -ge $text.Length) {throw 'Incomplete shell escape in launch.sh.'}
            $next=$text[$i+1]
            if ($next -eq "`r" -and $i+2 -lt $text.Length -and $text[$i+2] -eq "`n") {$i+=2; continue}
            if ($next -eq "`n") {$i++; continue}
            $assignmentEligible=$false
            if ($quote -eq [char]34 -and $next -notin [char]34,[char]36,[char]92,[char]96) {[void]$word.Append($c); continue}
            $i++; $started=$true; [void]$word.Append($next)
            if ($next -eq '$') {$literalDollar=$true}
            continue
        }
        # Keep substitutions opaque so their contents cannot be mistaken for
        # top-level commands. Only the standard dirname assignment qualifies.
        if ($c -eq [char]96) {
            $actualCommandSubstitution=$true
            $started=$true; [void]$word.Append($c); $closed=$false
            for ($i++; $i -lt $text.Length; $i++) {
                $part=$text[$i]; [void]$word.Append($part)
                if ($part -eq '\' -and $i+1 -lt $text.Length) {$i++; [void]$word.Append($text[$i]); continue}
                if ($part -eq [char]96) {$closed=$true; break}
            }
            if (-not $closed) {throw 'Unclosed shell substitution in launch.sh.'}
            continue
        }
        if ($c -eq '$' -and $i+1 -lt $text.Length -and $text[$i+1] -eq '(') {
            $actualCommandSubstitution=$true
            $started=$true; [void]$word.Append('$('); $i++; $depth=1; $innerQuote=[char]0
            for ($i++; $i -lt $text.Length; $i++) {
                $part=$text[$i]; [void]$word.Append($part)
                if ($part -eq '\' -and $innerQuote -ne [char]39 -and $i+1 -lt $text.Length) {$i++; [void]$word.Append($text[$i]); continue}
                if ($innerQuote -ne [char]0) {if ($part -eq $innerQuote) {$innerQuote=[char]0}; continue}
                if ($part -in [char]34,[char]39) {$innerQuote=$part; continue}
                if ($part -eq '(') {$depth++}
                elseif ($part -eq ')') {$depth--; if ($depth -eq 0) {break}}
            }
            if ($depth -ne 0) {throw 'Unclosed shell substitution in launch.sh.'}
            continue
        }
        if ($quote -eq [char]34) {
            if ($c -eq [char]34) {$quote=[char]0} else {[void]$word.Append($c)}
            continue
        }
        if ($c -in [char]34,[char]39) {$quote=$c; $started=$true; $assignmentEligible=$false; continue}
        if ($c -eq '#' -and -not $started) {
            while ($i -lt $text.Length -and $text[$i] -ne "`n") {$i++}
            $c="`n"
        }
        # Redirection operands are filenames, even when they look like -L.
        # Quoted and escaped characters were already consumed as literal data.
        if ($c -in '|','&','(',')','<','>' -or ($c -in '{','}' -and -not $started)) {
            throw 'Conditional, compound or redirected shell execution is unverified.'
        }
        # Shell blanks are ASCII space/tab. Preserve the existing CRLF text
        # convention outside quotes; other whitespace belongs to the word.
        $crlf=([int][char]$c -eq 13 -and $i+1 -lt $Launch.Length -and [int]$text[$i+1] -eq 10)
        if ([int][char]$c -in 9,10,32,59 -or $crlf) {
            if ($started) {
                $tokens.Add([pscustomobject]@{Value=$word.ToString(); LiteralDollar=$literalDollar; AssignmentName=$assignmentName; ActualCommandSubstitution=$actualCommandSubstitution})
                [void]$word.Clear(); $started=$false; $literalDollar=$false
                $assignmentName=$null; $assignmentEligible=$true; $actualCommandSubstitution=$false
            }
            if ($c -eq "`n" -or $c -eq ';') {
                if ($tokens.Count -gt 0) {$commands.Add([pscustomobject]@{Tokens=$tokens.ToArray()}); $tokens.Clear()}
            }
            continue
        }
        # Recognize assignment syntax before quote removal. RHS quoting is valid;
        # quotes or ordinary escapes in the name or equals sign are not.
        if ($c -eq '=' -and $assignmentEligible) {
            $name=$word.ToString()
            if ($name -cmatch '^[A-Za-z_][A-Za-z0-9_]*$') {$assignmentName=$name}
            $assignmentEligible=$false
        }
        $started=$true; [void]$word.Append($c)
    }
    if ($quote -ne [char]0) {throw 'Unclosed shell quote in launch.sh.'}
    return $commands.ToArray()
}

function Get-SelectedRetroArchCore([string]$Launch) {
    $calls=New-Object 'System.Collections.Generic.List[string]'
    $progdirKnown=$false
    # Match whole words: a quoted final LF is a literal part of the value.
    foreach ($command in @(Get-LauncherCommands $Launch)) {
        $words=@($command.Tokens); $at=0
        while ($at -lt $words.Count -and $null -ne $words[$at].AssignmentName) {$at++}
        if ($at -eq $words.Count) {
            foreach ($word in $words) {
                if ([StringComparer]::Ordinal.Equals($word.AssignmentName,'progdir')) {
                    $progdirKnown=($word.ActualCommandSubstitution -and $word.Value -cmatch '\Aprogdir=(?:`dirname "\$0"`|\$\(dirname "\$0"\))\z' -and -not $word.LiteralDollar)
                }
            }
            continue
        }
        # Prefix assignments can persist for POSIX special builtins such as :.
        # Do not retain dirname provenance after one on any command.
        foreach ($prefix in @($words | Select-Object -First $at)) {if ([StringComparer]::Ordinal.Equals($prefix.AssignmentName,'progdir')) {$progdirKnown=$false}}
        $head=$words[$at].Value
        # A later export/read/unset must not leave a stale dirname assumption.
        if ($head -in 'export','readonly','local','declare','typeset','read','unset') {
            foreach ($word in $words) {if ($word.Value -cmatch '^progdir(?:=|$)') {$progdirKnown=$false}}
        }
        # Dispatch wrappers can hide termination and directory-variable changes.
        # Shell set options can suppress execution or change failure handling.
        # Keep all forms unverified, including harmless query/positional forms.
        if ([StringComparer]::Ordinal.Equals($head,'command') -or
            [StringComparer]::Ordinal.Equals($head,'builtin') -or
            [StringComparer]::Ordinal.Equals($head,'set')) {
            throw 'Conditional or custom shell execution in launch.sh is unverified.'
        }
        if ($head -in 'if','then','elif','else','fi','case','esac','while','until','for','select','do','done','function','eval','.','source','alias','unalias','trap','exit','return','!') {
            throw 'Conditional or custom shell execution in launch.sh is unverified.'
        }
        $wasExec=[StringComparer]::Ordinal.Equals($head,'exec')
        if ($wasExec) {$at++; if ($at -ge $words.Count) {throw 'Incomplete exec command in launch.sh.'}; $head=$words[$at].Value}
        $exePattern='\A(?:retroarch|\./retroarch|/mnt/SDCARD/RetroArch/retroarch|(?:\$progdir|\$\{progdir\})/\.\./\.\./RetroArch/retroarch)\z'
        if ($head -cnotmatch $exePattern) {
            if ($wasExec) {throw 'Custom exec command in launch.sh is unverified.'}
            continue
        }
        if ($words[$at].LiteralDollar -or ($head.Contains('$') -and -not $progdirKnown)) {throw 'The RetroArch program directory is unverified.'}
        $coreArguments=New-Object 'System.Collections.Generic.List[object]'
        $contentSeen=$false
        # An ignored option can consume -L as its value. Recognize only
        # known argument-free flags; do not assume -- or option permutation.
        for ($j=$at+1; $j -lt $words.Count; $j++) {
            $value=$words[$j].Value
            if ($contentSeen -and $value.StartsWith('-',[StringComparison]::Ordinal)) {
                throw 'RetroArch options after content in launch.sh are unverified.'
            }
            if ([StringComparer]::Ordinal.Equals($value,'-L')) {
                $j++; if ($j -ge $words.Count) {throw 'Missing literal -L argument in launch.sh.'}
                $coreArguments.Add($words[$j]); continue
            }
            if ([StringComparer]::Ordinal.Equals($value,'-v') -or
                [StringComparer]::Ordinal.Equals($value,'--verbose') -or
                [StringComparer]::Ordinal.Equals($value,'-f') -or
                [StringComparer]::Ordinal.Equals($value,'--fullscreen')) {continue}
            if ($value.StartsWith('-',[StringComparison]::Ordinal)) {
                throw 'Custom RetroArch options in launch.sh are unverified.'
            }
            if (($value.Contains('$') -and $value -cne '$1') -or $value.Contains([string][char]96)) {
                throw 'Dynamic or additional core arguments in launch.sh are unverified.'
            }
            if ($coreArguments.Count -eq 0) {
                throw 'Content before core selection in launch.sh is unverified.'
            }
            $contentSeen=$true
        }
        if ($coreArguments.Count -ne 1) {throw 'Ambiguous/custom core selection in launch.sh; no automatic changes.'}
        $argument=$coreArguments[0]
        $pathPattern='\A(?:\$progdir/\.\./\.\.|\$\{progdir\}/\.\./\.\.|/mnt/SDCARD)/RetroArch/\.retroarch/cores/(?<core>[A-Za-z0-9_]+_libretro\.so)\z'
        if ($argument.LiteralDollar -or $argument.Value -cnotmatch $pathPattern) {throw 'Custom core path in launch.sh; no automatic changes.'}
        $core=$Matches['core']
        if ($argument.Value.Contains('$') -and -not $progdirKnown) {throw 'The core program directory is unverified.'}
        $calls.Add($core)
    }
    if ($calls.Count -ne 1) {throw 'No single unconditional RetroArch core selection was found in launch.sh.'}
    return $calls[0]
}

# Read-only assessment of the user's selected Onion core. Never execute a launcher.
function Assert-PlainOnionPath([string]$Path,[string]$Root) {
    $full=[IO.Path]::GetFullPath($Path)
    $rootFull=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
    if (-not $full.Equals($rootFull,[StringComparison]::OrdinalIgnoreCase) -and
        -not $full.StartsWith($rootFull+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'SD path is outside the selected root.'
    }
    # Inspect every existing ancestor, including those above the selected root.
    # Native leases pin these checked paths while reading or editing them.
    $current=$full
    $workBoundary=$null
    if ((Get-Command Test-ApplicationWorker -ErrorAction SilentlyContinue) -and (Test-ApplicationWorker)) {$workBoundary=Get-ApplicationValidationRoot $Path ([IO.Path]::GetPathRoot($Path))}
    while ($current) {
        if (Test-Path -LiteralPath $current) {
            $item=Get-Item -LiteralPath $current -Force -ErrorAction Stop
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'SD path contains a link; left unchanged.'}
        }
        if ($workBoundary -and $current.Equals($workBoundary,[StringComparison]::OrdinalIgnoreCase)) {break}
        $current=[IO.Path]::GetDirectoryName($current)
    }
}

function Read-OptiBoundedText([IO.Stream]$Stream,[int]$MaximumBytes,[string]$Description,[long]$ExpectedLength=-1,$Utf8Preamble=$null,$HasPreamble=$null) {
    if($null -ne $Utf8Preamble -and $Utf8Preamble -isnot [Management.Automation.PSReference]){throw 'UTF-8 preamble metadata requires a caller-owned reference.'}
    if($null -ne $Utf8Preamble){$Utf8Preamble.Value=$false}
    if($null -ne $HasPreamble -and $HasPreamble -isnot [Management.Automation.PSReference]){throw 'Preamble metadata requires a caller-owned reference.'}
    if($null -ne $HasPreamble){$HasPreamble.Value=$false}
    if ($MaximumBytes -lt 1) {throw 'Invalid text size limit.'}
    if ($ExpectedLength -gt $MaximumBytes -or ($Stream.CanSeek -and $Stream.Length-$Stream.Position -gt $MaximumBytes)) {
        throw ($Description+' exceeds its supported text size limit.')
    }
    $memory=New-Object IO.MemoryStream
    # Most descriptors fit in one small read. Cap every read against the
    # actual bytes left so a wrong declared size can't force extra inflation.
    $bufferLength=65536
    if($ExpectedLength -ge 0 -and $ExpectedLength -lt 4096){$bufferLength=4096}
    $buffer=[byte[]]::new($bufferLength);[int]$total=0
    try {
        while ($true) {
            $count=[int][Math]::Min([long]$buffer.Length,[long]$MaximumBytes-$total+1L)
            $read=$Stream.Read($buffer,0,$count)
            if($read -le 0){break}
            # Check actual bytes too: ZIP metadata can understate expanded data.
            if ($read -gt $MaximumBytes-$total) {throw ($Description+' exceeds its supported text size limit.')}
            $memory.Write($buffer,0,$read); $total+=$read
        }
        if ($ExpectedLength -ge 0 -and $total -ne $ExpectedLength) {throw ($Description+' text length does not match its declared size.')}
        # Invalid bytes must not become replacement characters that identify a
        # different native file. Select BOM encodings with strict fallbacks too.
        $bytes=$memory.GetBuffer();$offset=0;$encoding=New-Object Text.UTF8Encoding($false,$true)
        if($total -ge 4 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254 -and $bytes[2] -eq 0 -and $bytes[3] -eq 0){$encoding=New-Object Text.UTF32Encoding($false,$false,$true);$offset=4}
        elseif($total -ge 4 -and $bytes[0] -eq 0 -and $bytes[1] -eq 0 -and $bytes[2] -eq 254 -and $bytes[3] -eq 255){$encoding=New-Object Text.UTF32Encoding($true,$false,$true);$offset=4}
        elseif($total -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191){$offset=3}
        elseif($total -ge 2 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254){$encoding=New-Object Text.UnicodeEncoding($false,$false,$true);$offset=2}
        elseif($total -ge 2 -and $bytes[0] -eq 254 -and $bytes[1] -eq 255){$encoding=New-Object Text.UnicodeEncoding($true,$false,$true);$offset=2}
        try{$text=$encoding.GetString($bytes,$offset,$total-$offset)}
        catch{throw ($Description+' contains invalid text encoding.')}
        # Preserve preamble provenance for consumers that read original bytes.
        if($null -ne $Utf8Preamble){$Utf8Preamble.Value=($offset -eq 3)}
        if($null -ne $HasPreamble){$HasPreamble.Value=($offset -gt 0)}
        return $text
    } finally {$memory.Dispose()}
}

function Open-OptiInputLease([string]$Path,[string]$Root) {
    if (Get-Command Open-SourcePolicyReadLease -ErrorAction SilentlyContinue) {return Open-SourcePolicyReadLease $Path $Root}
    if ('OptiMiyoo.OnionPathLease' -as [type]) {return [OptiMiyoo.OnionPathLease]::Open($Path,$Root,$false,$false,$false)}
    # Standalone SD assessment uses the same native path pinning as workers.
    . (Join-Path $PSScriptRoot '../shared/source_policy.ps1')
    Assert-PlainOnionPath $Path $Root
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::OpenRead($Path)
}

function Read-OptiTextFile([string]$Path,[int]$MaximumBytes,[string]$Description,[string]$Root,$Utf8Preamble=$null,$HasPreamble=$null) {
    if($null -ne $Utf8Preamble -and $Utf8Preamble -isnot [Management.Automation.PSReference]){throw 'UTF-8 preamble metadata requires a caller-owned reference.'}
    $lease=$null; $stream=$null
    try {
        if ($Root) {$lease=Open-OptiInputLease $Path $Root; $stream=$lease.Stream}
        else {$stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)}
        return Read-OptiBoundedText $stream $MaximumBytes $Description $stream.Length -Utf8Preamble $Utf8Preamble -HasPreamble $HasPreamble
    } finally {if ($lease) {$lease.Dispose()} elseif ($stream) {$stream.Dispose()}}
}

function Test-CoreBinaryPatterns([string]$Path,[string[]]$Patterns,[int]$Overlap=512,[string]$Root) {
    # Only bounded format/callback tokens are requested below. Retain enough
    # bytes between chunks to recognize a token crossing a read boundary, while
    # avoiding a byte array plus UTF-16 string for the entire emulator binary.
    $found=New-Object bool[] $Patterns.Count
    $remaining=$Patterns.Count
    $buffer=New-Object byte[] 65536
    $tail=''
    $lease=$null; $stream=$null
    try {
        if ($Root) {$lease=Open-OptiInputLease $Path $Root; $stream=$lease.Stream}
        else {$stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)}
        if ($stream.Length -gt 512MB) {throw 'Installed core exceeds the supported 512 MiB inspection limit.'}
        while ($remaining -gt 0 -and ($count=$stream.Read($buffer,0,$buffer.Length)) -gt 0) {
            $chunk=$tail+[Text.Encoding]::ASCII.GetString($buffer,0,$count)
            for ($i=0; $i -lt $Patterns.Count; $i++) {
                if (-not $found[$i] -and ($chunk -match $Patterns[$i])) {$found[$i]=$true; $remaining--}
            }
            $tail=$chunk.Substring([Math]::Max(0,$chunk.Length-$Overlap))
        }
    } finally {if ($lease) {$lease.Dispose()} elseif ($stream) {$stream.Dispose()}}
    return ,$found
}

function Get-OnionCoreSupport($Profile,[string]$SdRoot,[string]$Extension,[switch]$Playlist) {
    # Onion's ROM folder and emulator configuration folder can differ.
    # PlayStation uses Roms/PS but Emu/PSX.
    $emuFolder=$Profile.Folder
    if ($Profile.EmuFolder) {$emuFolder=$Profile.EmuFolder}
    $result=[pscustomobject]@{CanBuild=$false; Status='UNSUPPORTED'; Core=$Profile.DefaultCore;
        Reason=$Profile.DefaultReason; Basis='Onion default'; EmuFolder=$emuFolder; ConfigPath=$null; LaunchPath=$null}
    if (-not $SdRoot) {
        $result.CanBuild=[bool]$Profile.DefaultSupported
        if ($result.CanBuild) {$result.Status='DEFAULT'; $result.Reason='Supported with the standard Onion core; your SD selection has not been checked.'}
        return $result
    }
    $result.Basis='Selected on SD'; $result.Core='unknown'
    try {
        $emu=Join-Path (Join-Path $SdRoot 'Emu') $emuFolder
        $result.ConfigPath=Join-Path $emu 'config.json'
        $result.LaunchPath=Join-Path $emu 'launch.sh'
        Assert-PlainOnionPath $result.ConfigPath $SdRoot
        Assert-PlainOnionPath $result.LaunchPath $SdRoot
        if (-not (Test-Path -LiteralPath $result.ConfigPath -PathType Leaf)) {
            $result.Status='NOT INSTALLED'; $result.Reason='No system config.json found on this SD card.'; return $result
        }
        $configText=Read-OptiTextFile $result.ConfigPath 1MB 'config.json' $SdRoot
        # Property enumeration must not turn an array into an apparent config.
        if ($configText -cnotmatch '\A[ \t\r\n]*\{') {throw 'SD config must contain one JSON object.'}
        # Converting the object to PowerShell properties can hide duplicate keys.
        $launchName=(Get-OnionConfigStringSpan -Raw $configText -Property launch).Value
        if (-not [StringComparer]::OrdinalIgnoreCase.Equals($launchName,'launch.sh')) {throw 'Custom launch filename; the selected core cannot be verified automatically.'}
        $launch=Read-OptiTextFile $result.LaunchPath 256KB 'launch.sh' $SdRoot
        $result.Core=Get-SelectedRetroArchCore $launch
        if ($result.Core -notin @($Profile.SupportedCores)) {
            if ($result.Core -eq $Profile.DefaultCore -and -not $Profile.DefaultSupported) {
                $result.Status='UNSUPPORTED'; $result.Reason=$Profile.DefaultReason
            } else {
                $result.Status='UNVERIFIED'; $result.Reason='Loading this file type has not been established for the selected core.'
                if ($Playlist) {$result.Reason='Playlist loading and disk swapping have not been established for this selected core.'}
            }
            return $result
        }
        $corePath=Join-Path (Join-Path $SdRoot 'RetroArch/.retroarch/cores') $result.Core
        Assert-PlainOnionPath $corePath $SdRoot
        if (-not (Test-Path -LiteralPath $corePath -PathType Leaf)) {
            $result.Status='NOT INSTALLED'; $result.Reason='The selected core file is missing from the SD card.'; return $result
        }
        $formatToken=$Extension.TrimStart('.')
        # Bound format tokens so incidental error text cannot grant support.
        # Known playlist core families supply the disk-control check; these
        # binary checks also distinguish older builds without playlist loading.
        $pattern='(?:\x00|\|)'+[regex]::Escape($formatToken)+'(?:\||\x00)'
        if ($Playlist -and $Profile.Folder -eq 'ZXS') {$pattern='tzx\|tap\|[^\x00\r\n]{0,300}\|m3u(?:\||\x00)'}
        $patterns=@($pattern)
        $lynxRaw=(-not $Playlist -and $Profile.Folder -eq 'LYNX' -and $Extension -eq '.lyx')
        # Older Handy/Beetle Lynx loaders accept headerless ROMs by contents.
        # Their lnx|o list omits lyx, but only limits archive-member selection;
        # a loose .lyx path from Onion still reaches the raw cartridge loader.
        if ($lynxRaw) {$patterns+='\x00lnx\|o\x00'}
        $advertises=(Test-CoreBinaryPatterns $corePath $patterns ([Math]::Max(512,$formatToken.Length+2)) $SdRoot) -contains $true
        if (-not $advertises) {$result.Reason=('Selected core build does not advertise '+$Extension+' loading.'); return $result}
        $result.CanBuild=$true; $result.Status='SUPPORTED'
        $result.Reason=('Selected core build advertises '+$Extension+' loading.')
        if ($lynxRaw) {$result.Reason='Selected Lynx core supports loading headerless ROM files.'}
        if ($Playlist) {$result.Reason='Selected core is a known disk-swap core and its installed build advertises playlist loading.'}
    } catch {$result.Status='UNVERIFIED'; $result.Reason=$_.Exception.Message}
    return $result
}

function Get-PlaylistSupport($Profile,[string]$SdRoot) {
    return Get-OnionCoreSupport $Profile $SdRoot $Profile.Playlist -Playlist
}

function Get-OnionConfigStringSpan([string]$Raw,[ValidateSet('launch','extlist')][string]$Property) {
    # Decode names before checking uniqueness. Only the requested root string
    # can select the launcher or identify the span to edit in the config.
    $description=if($Property -ceq 'launch'){'launch filename'}else{'extension list'}
    $token=New-Object regex('\G[ \t\r\n]*(?:(?<String>"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*")|(?<Number>-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)|(?<Literal>true|false|null)|(?<Punctuation>[{}\[\],:])|(?<End>\z))')
    $stack=New-Object 'Collections.Generic.List[object]'
    $position=0;if($Raw.Length -gt 0 -and $Raw[0] -eq [char]0xFEFF){$position=1}
    $rootSeen=$false;$target=$null
    # Passing the whole document to Match per token can take quadratic
    # time on PowerShell 7. NextMatch keeps the \G anchor between tokens.
    # Only a successful end token may finish the walk.
    for($match=$token.Match($Raw,$position); ; $match=$match.NextMatch()) {
        if(-not $match.Success){throw 'SD config contains malformed JSON.'}
        if($match.Groups['End'].Success){break}
        $punctuation=$match.Groups['Punctuation'].Value
        $string=$match.Groups['String']
        if($stack.Count -eq 0) {
            if($rootSeen -or $punctuation -cne '{'){throw 'SD config must contain one JSON object.'}
            $rootSeen=$true
            $stack.Add(@{Kind='Object';State='KeyOrEnd';Key=$null;Keys=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)})
            continue
        }
        $frame=$stack[$stack.Count-1]
        if($frame.Kind -ceq 'Object') {
            if($frame.State -in 'KeyOrEnd','Key') {
                if($frame.State -ceq 'KeyOrEnd' -and $punctuation -ceq '}'){$stack.RemoveAt($stack.Count-1);continue}
                if(-not $string.Success){throw 'SD config contains an invalid JSON property.'}
                $key=[regex]::Unescape($string.Value.Substring(1,$string.Length-2))
                if(-not $frame['Keys'].Add($key)){throw 'SD config contains duplicate or ambiguous JSON property names.'}
                $frame.Key=$key;$frame.State='Colon';continue
            }
            if($frame.State -ceq 'Colon') {
                if($punctuation -cne ':'){throw 'SD config contains an invalid JSON property separator.'}
                $frame.State='Value';continue
            }
            if($frame.State -ceq 'CommaOrEnd') {
                if($punctuation -ceq '}'){$stack.RemoveAt($stack.Count-1);continue}
                if($punctuation -cne ','){throw 'SD config contains an invalid JSON object separator.'}
                $frame.State='Key';continue
            }
            if($stack.Count -eq 1 -and [StringComparer]::Ordinal.Equals($frame.Key,$Property)) {
                if(-not $string.Success){throw "SD config $description must be a JSON string."}
                $target=[pscustomobject]@{Start=($string.Index+1);End=($string.Index+$string.Length-1);Value=[regex]::Unescape($string.Value.Substring(1,$string.Length-2))}
            }
        } else {
            if($frame.State -ceq 'ValueOrEnd' -and $punctuation -ceq ']'){$stack.RemoveAt($stack.Count-1);continue}
            if($frame.State -ceq 'CommaOrEnd') {
                if($punctuation -ceq ']'){$stack.RemoveAt($stack.Count-1);continue}
                if($punctuation -cne ','){throw 'SD config contains an invalid JSON array separator.'}
                $frame.State='Value';continue
            }
        }
        $frame.State='CommaOrEnd'
        if($string.Success -or $match.Groups['Number'].Success -or $match.Groups['Literal'].Success){continue}
        if($punctuation -cnotin '{','['){throw 'SD config contains an invalid JSON value.'}
        if($stack.Count -ge 64){throw 'SD config exceeds the supported JSON nesting depth.'}
        if($punctuation -ceq '{'){$stack.Add(@{Kind='Object';State='KeyOrEnd';Key=$null;Keys=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)})}
        else {$stack.Add(@{Kind='Array';State='ValueOrEnd'})}
    }
    if(-not $rootSeen -or $stack.Count -ne 0 -or $null -eq $target){throw "SD config does not contain one unambiguous top-level $description."}
    return $target
}

function Test-OnionExtensionJson([string]$Encoded,[string]$Expected) {
    # The token walk checks the whole document. Decode only the validated
    # extension string so unrelated keys need not become PowerShell properties.
    $value=(('{"extlist":"'+$Encoded+'"}') | ConvertFrom-Json -ErrorAction Stop).extlist
    return ($value -is [string] -and [StringComparer]::Ordinal.Equals($value,$Expected))
}

function Get-OnionConfigExtensionData([byte[]]$Original) {
    if($Original.Length -gt 1048576){throw 'config.json exceeds the supported 1 MiB text limit.'}
    $utf8=New-Object Text.UTF8Encoding($false,$true);$raw=$utf8.GetString($Original)
    $value=Get-OnionConfigStringSpan -Raw $raw -Property extlist
    $encoded=$raw.Substring($value.Start,$value.End-$value.Start)
    if(-not (Test-OnionExtensionJson $encoded $value.Value)){throw 'SD config does not have a valid top-level extension list.'}
    return [pscustomobject]@{Raw=$raw;Span=$value;Encoding=$utf8;Original=$Original}
}

function New-OnionFilterKeepException([string]$Kind) {
    $message=switch -CaseSensitive ($Kind) {
        'Unfiltered' {'No extension filter is set'}
        'LastExtension' {'Removing these file types would clear the filter'}
    }
    $failure=[IO.InvalidDataException]::new($message)
    $failure.Data['OptiMiyoo.OnionFilterKeep']=$Kind
    return $failure
}

function Get-OnionConfigPatch([byte[]]$Original,[string[]]$Extensions,[string[]]$RemoveExtensions=@(),[ref]$OriginalAssessment) {
    # The parent always parses its own capture, independently of the worker.
    $data=Get-OnionConfigExtensionData $Original
    return New-OnionConfigPatchFromSnapshot $data $Extensions $RemoveExtensions $OriginalAssessment
}

function New-OnionConfigPatchFromSnapshot($Data,[string[]]$Extensions,[string[]]$RemoveExtensions=@(),$OriginalAssessment=$null) {
    # Only the extlist string contents may change. Retained tokens keep their
    # literal JSON spelling; launcher settings and unrelated bytes stay intact.
    $raw=$data.Raw;$value=$data.Span;$utf8=$data.Encoding
    $remove=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($extension in $RemoveExtensions){
        if($extension -cnotmatch '\A[A-Za-z0-9]+\z'){throw 'Invalid SD file-list extension.'}
        [void]$remove.Add($extension)
    }
    foreach($extension in $Extensions){
        if($extension -cnotmatch '\A[A-Za-z0-9]+\z'){throw 'Invalid SD file-list extension.'}
        if($remove.Contains($extension)){throw 'An SD file-list extension cannot be both added and removed.'}
    }
    $encoded=$raw.Substring($value.Start,$value.End-$value.Start);$retained=$encoded;$decoded=$value.Value
    if($null -ne $OriginalAssessment){$OriginalAssessment.Value=Get-OnionExtensionListAssessment $decoded $Extensions}
    # Onion uses an empty extlist for an unfiltered game list.
    if($decoded.Length -eq 0 -and ($Extensions.Count -gt 0 -or $remove.Count -gt 0)){
        throw (New-OnionFilterKeepException 'Unfiltered')
    }
    $keptExtension=$true
    if($remove.Count -gt 0) {
        $keptExtension=$false
        $keptRaw=New-Object Text.StringBuilder;$keptValue=New-Object Text.StringBuilder
        # Skip complete JSON escapes before looking for the next separator.
        # A literal \\u007c is token text; an actual \u007c escape is a pipe.
        $separator=New-Object regex('(?<Pipe>\||\\u007[cC])|\\(?:u[0-9a-fA-F]{4}|["\\/bfnrt])')
        $match=$separator.Match($encoded);$start=0;$prefix='';$kept=0
        while($true) {
            while($match.Success -and -not $match.Groups['Pipe'].Success){$match=$match.NextMatch()}
            $end=$encoded.Length;if($match.Success){$end=$match.Index}
            $token=$encoded.Substring($start,$end-$start);$tokenValue=[regex]::Unescape($token)
            if(-not $remove.Contains($tokenValue)) {
                # Keep the separator immediately preceding each retained token,
                # except the first, which no longer needs a leading separator.
                if($kept -gt 0){[void]$keptRaw.Append($prefix);[void]$keptValue.Append('|')}
                [void]$keptRaw.Append($token);[void]$keptValue.Append($tokenValue);$kept++
                if($tokenValue.Length -gt 0){$keptExtension=$true}
            }
            if(-not $match.Success){break}
            $prefix=$match.Value;$start=$match.Index+$match.Length;$match=$match.NextMatch()
        }
        $retained=$keptRaw.ToString();$decoded=$keptValue.ToString()
    }
    # Match the exact extension tokens used by state detection and removal.
    # Linguistic membership can ignore characters inside a different token.
    $missing=@()
    if($Extensions.Count -gt 0){
        $existing=[Collections.Generic.HashSet[string]]::new($decoded.Split([char]'|'),[StringComparer]::OrdinalIgnoreCase)
        $missing=@($Extensions | Where-Object {-not $existing.Contains($_)})
    }
    if($missing.Count -eq 0 -and $retained -ceq $encoded){return ,$Data.Original}
    $addition=$missing -join '|'
    if($addition.Length -eq 0 -and -not $keptExtension){
        throw (New-OnionFilterKeepException 'LastExtension')
    }
    if($addition.Length -gt 0 -and $decoded.Length -gt 0){$addition='|'+$addition}
    $replacement=$retained+$addition
    $updated=$raw.Remove($value.Start,$value.End-$value.Start).Insert($value.Start,$replacement)
    $patched=$utf8.GetBytes($updated)
    if($patched.Length -gt 1048576){
        $sizeFailure=[IO.InvalidDataException]::new('Updated config.json exceeds the supported 1 MiB text limit.')
        $sizeFailure.Data['OptiMiyoo.SdConfigOutputLimit']=$true
        throw $sizeFailure
    }
    if(-not (Test-OnionExtensionJson $replacement ($decoded+$addition))){throw 'SD extension-list patch did not change the intended top-level value.'}
    return ,$patched
}

function Get-OnionExtensionListAssessment([string]$ExtensionList,[string[]]$Extensions) {
    $requested=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($extension in $Extensions){
        if($extension -cnotmatch '\A[A-Za-z0-9]+\z'){throw 'Invalid SD file-list extension.'}
        [void]$requested.Add($extension)
    }
    if($ExtensionList.Length -eq 0){return [pscustomobject]@{State='Unfiltered';OffWouldClearFilter=$false}}
    $present=[Collections.Generic.HashSet[string]]::new($ExtensionList.Split([char]'|'),[StringComparer]::OrdinalIgnoreCase)
    $found=0;foreach($extension in $requested){if($present.Contains($extension)){$found++}}
    $state='Off'
    $offWouldClearFilter=$false
    if($found){
        $state='Partial';if($found -eq $requested.Count){$state='On'}
        $offWouldClearFilter=$true
        foreach($extension in $present){
            if($extension.Length -gt 0 -and -not $requested.Contains($extension)){$offWouldClearFilter=$false;break}
        }
    }
    return [pscustomobject]@{State=$state;OffWouldClearFilter=$offWouldClearFilter}
}

function Get-OnionSetupExtensionState([byte[]]$Original,[string[]]$Extensions) {
    $data=Get-OnionConfigExtensionData $Original
    return (Get-OnionExtensionListAssessment $data.Span.Value $Extensions).State
}

function Get-OnionSetupProfiles([string]$CodeRoot=(Split-Path -Parent $PSScriptRoot)) {
    $profileData=Get-Content -LiteralPath (Join-Path $CodeRoot 'systems.json') -Raw | ConvertFrom-Json
    @($profileData)
    # Lynx is a file-list addition only, not a numbered playlist system.
    [pscustomobject]@{
        Folder='LYNX';EmuFolder='LYNX';Name='Atari Lynx';SetupExtension='.lyx'
        DefaultCore='handy_libretro.so';DefaultSupported=$false
        DefaultReason='LYX support must be checked in the installed core.'
        SupportedCores=@('handy_libretro.so','mednafen_lynx_libretro.so')
    }
}

function Get-OnionSetupSupport($Profile,[string]$SdRoot) {
    $emuFolder=$Profile.Folder
    if ($Profile.EmuFolder) {$emuFolder=$Profile.EmuFolder}
    $result=[pscustomobject]@{ConfigPath=$null;EmuFolder=$emuFolder;CanBuild=$false;Status='UNVERIFIED';Reason='No SD root was supplied.'}
    if (-not $SdRoot) {return $result}
    $lease=$null;$memory=$null
    try {
        # Setup recognizes fixed system file-list additions. It does not assess
        # the user's launcher or whether an installed core can load those files.
        $extensions=@(Get-OnionSetupExtensions $Profile)
        $result.ConfigPath=Join-Path (Join-Path (Join-Path $SdRoot 'Emu') $emuFolder) 'config.json'
        Assert-PlainOnionPath $result.ConfigPath $SdRoot
        if (-not (Test-Path -LiteralPath $result.ConfigPath -PathType Leaf)) {
            $result.Status='NOT INSTALLED';$result.Reason='No system config.json found on this SD card.';return $result
        }
        $lease=Open-OptiInputLease $result.ConfigPath $SdRoot
        if ($lease.Stream.Length -gt 1MB) {throw 'config.json exceeds the supported 1 MiB text limit.'}
        $memory=New-Object IO.MemoryStream
        $lease.Stream.CopyTo($memory)
        # Validate the current list without preparing or writing a change.
        if((Get-OnionSetupExtensionState -Original $memory.ToArray() -Extensions $extensions) -ceq 'Unfiltered'){
            $result.Status='UNAVAILABLE';$result.Reason=(New-OnionFilterKeepException 'Unfiltered').Message
            return $result
        }
        $result.CanBuild=$true;$result.Status='READY';$result.Reason='Installed config has a valid file-type list.'
    } catch {$result.Status='UNVERIFIED';$result.Reason=$_.Exception.Message}
    finally {try {if ($memory) {$memory.Dispose()}} finally {if ($lease) {$lease.Dispose()}}}
    return $result
}

function Get-OnionSetupExtensions($Profile,[string]$SdRoot,$Support) {
    # Keep the optional arguments for existing callers; setup additions do not
    # depend on launcher selection, core binaries or playback support checks.
    switch ([string]$Profile.Folder) {
        'DOS' {'m3u8';return}
        'COMMODORE' {'m3u';'tap';'t64';return}
        'LYNX' {'lyx';return}
        {$_ -in 'AMIGA','MSX','PS','SEGACD','VIC20','CPC','ZXS'} {'m3u';return}
        default {throw 'Unknown SD setup system profile.'}
    }
}

function Get-OnionSetupMenuRows {
    @(
        'Enables supported files in Onion''s game list.',
        'Only edits config.json''s file-type list.',
        'SD config backups: Backups/OptiMiyoo_<ID>/Emu/',
        'Does not install or switch emulator cores.',
        'Refresh Onion''s game list after setup.',
        '',
        '1. Amiga: enables .m3u playlists / PUAE2021, PUAE',
        '2. C64: enables .m3u playlists + .tap/.t64 tapes',
        '   VICE x64 / x64sc',
        '3. MS-DOS: enables .m3u8 playlists / DOSBox Pure',
        '4. MSX / MSX2: enables .m3u playlists / blueMSX',
        '5. PlayStation: enables .m3u playlists / PCSX ReARMed',
        '6. Sega CD: enables .m3u playlists / PicoDrive, Genesis Plus GX',
        '7. VIC-20: enables .m3u playlists / VICE xvic',
        '8. CPC: enables .m3u playlists / Caprice32',
        '   Default CrocoDS cannot load playlists.',
        '9. ZX: enables .m3u playlists / newer Fuse with M3U support',
        '   Default Onion Fuse cannot load playlists.',
        '10. Lynx: enables .lyx games / Handy, Beetle Lynx'
    )
}

function Get-PlaylistFeatureLabel($Support) {
    if ($Support.CanBuild) {return ''}
    return '[playlists unsupported]'
}

function Get-ZipOutputNotice($Profile,[switch]$GameOutput) {
    # Menu compatibility always describes the standard Onion profile.
    # ZIP games and archive#member playlist links are separate capabilities.
    $notice=[pscustomobject]@{Label='';Hint=''}
    $coreName='the default core'
    if ($Profile.PSObject.Properties['Core'] -and $Profile.Core) {$coreName=$Profile.Core}
    elseif ($Profile.PSObject.Properties['DefaultCore'] -and $Profile.DefaultCore) {$coreName=$Profile.DefaultCore -replace '_libretro\.so$',''}
    if (-not $GameOutput) {
        $memberSupport=$Profile.PSObject.Properties['ZipMemberPlaylist']
        if ($null -eq $memberSupport -or $memberSupport.Value -isnot [bool]) {
            $notice.Label='[ZIP playlists unverified]'
            $notice.Hint='Playlists pointing inside ZIPs are unverified for '+$coreName+'.'
        } elseif (-not $memberSupport.Value) {
            $notice.Label='[ZIP playlists unsupported]'
            $notice.Hint=$coreName+' cannot follow playlist links inside ZIPs.'
        }
        return $notice
    }
    $zipSupport=$Profile.PSObject.Properties['DefaultZipSupport']
    if ($zipSupport -and $zipSupport.Value -eq 'Unsupported') {
        $notice.Label='[ZIP games unsupported]'
        $notice.Hint='ZIP games are not supported in the default Onion setup.'
        if ($Profile.PSObject.Properties['DefaultZipReason']) {$notice.Hint=$Profile.DefaultZipReason}
    } elseif ($null -eq $zipSupport -or $zipSupport.Value -notin 'Documented','UserVerified') {
        $notice.Label='[ZIP games unverified]'
        $notice.Hint='Onion''s docs do not list ZIP games for this default core.'
    }
    return $notice
}

function Get-TapeSwapSupport($Profile,[string]$SdRoot,$PlaylistSupport=$null) {
    # Tape loading is not proof of side swapping. The VICE Disk Control handlers
    # were checked separately: eject detaches tape unit 1; insert attaches the
    # selected tape and starts the datasette. See docs/USAGE.md for tape support details.
    $result=[pscustomobject]@{CanBuild=$false; Status='UNVERIFIED'; Extensions=@();
        Core=$Profile.DefaultCore; Reason='Tape swapping has not been established for this core.'}
    if ($Profile.Folder -ne 'COMMODORE') {return $result}
    if ($null -eq $PlaylistSupport) {$PlaylistSupport=Get-PlaylistSupport $Profile $SdRoot}
    $result.Core=$PlaylistSupport.Core
    if (-not $PlaylistSupport.CanBuild) {
        $result.Status=$PlaylistSupport.Status; $result.Reason=$PlaylistSupport.Reason
        return $result
    }
    if ($result.Core -notin 'vice_x64_libretro.so','vice_x64sc_libretro.so') {return $result}
    $extensions=@('.tap','.t64')
    if ($SdRoot) {
        try {
            $path=Join-Path (Join-Path $SdRoot 'RetroArch/.retroarch/cores') $result.Core
            Assert-PlainOnionPath $path $SdRoot
            $patterns=@('(?:\x00|\|)tap(?:\||\x00)','(?:\x00|\|)t64(?:\||\x00)',
                '(?-i:retro_disk_set_eject_state\x00)','(?-i:retro_disk_set_image_index\x00)')
            $evidence=Test-CoreBinaryPatterns $path $patterns -Root $SdRoot
            $extensions=@(for ($i=0; $i -lt 2; $i++) {if ($evidence[$i]) {$extensions[$i]}})
            if ($extensions.Count -eq 0) {
                $result.Status='UNSUPPORTED'; $result.Reason='Selected build does not advertise TAP or T64 loading.'
                return $result
            }
            if (-not $evidence[2] -or -not $evidence[3]) {
                $result.Reason='Tape formats are listed, but the expected VICE Disk Control callbacks could not be verified.'
                return $result
            }
        } catch {$result.Reason=$_.Exception.Message; return $result}
    }
    $result.CanBuild=$true; $result.Status='SUPPORTED'; $result.Extensions=$extensions
    $result.Reason='VICE Disk Control ejects and attaches tape sides; TAP/T64 images are kept unchanged.'
    return $result
}
