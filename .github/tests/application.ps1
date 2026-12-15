#requires -Version 5.1
param([Parameter(Mandatory)][ValidateSet('Desktop', 'Core')][string]$Edition)
$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSEdition -cne $Edition -or
    ($Edition -eq 'Core' -and $PSVersionTable.PSVersion.Major -ne 7)) {
    throw "Wrong shell for $Edition"
}
Start-Sleep -Seconds 90
Write-Output "Testing $Edition $($PSVersionTable.PSVersion)"
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'app'
$scripts = @(Get-ChildItem -LiteralPath $app -Filter '*.ps1' -Recurse -File)
foreach ($entry in 'OptiMiyoo.bat', 'app/launch.ps1', 'app/runtime/application_entry.ps1',
                   'app/playlists/make_playlists.ps1', 'app/C64/convert_c64.ps1', 'app/ZX/convert_zx.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $repo $entry) -PathType Leaf)) { throw "Missing $entry" }
}
foreach ($scriptFile in $scripts) {
    $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($scriptFile.FullName, [ref]$null, [ref]$errors)
    if ($errors) { throw "$($scriptFile.Name) failed to parse. $($errors[0].Message)" }
}
Write-Output "Parsed $($scripts.Count) application scripts"

. (Join-Path $app 'ui/menu_models.ps1')
$profiles = Get-Content -LiteralPath (Join-Path $app 'systems.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$menu = Get-OptiMenuModel -Page Main -Profiles $profiles
if ($menu.Default -cne '1' -or !($menu.Rows -cmatch '^\s*1\. AMIGA\s') -or
    !($menu.Rows -cmatch '^\s*5\. PS\s') -or !($menu.Rows -cmatch '^\s*C\. ') -or
    !($menu.Rows -cmatch '^\s*Z\. ')) { throw 'Main menu routes or default changed' }

# Exercise the SD setup patch entirely in memory, including unrelated UTF-8 bytes.
$utf8 = [Text.Encoding]::UTF8
$before = '{"name":"Caf' + [char]0xe9 + '","launch":"launch.sh", "extlist":"cue|bin"}'
$original = $utf8.GetBytes($before)
$patched = Get-OnionConfigPatch -Original $original -Extensions 'm3u'
$expected = $utf8.GetBytes($before.Replace('cue|bin', 'cue|bin|m3u'))
if (![Linq.Enumerable]::SequenceEqual([byte[]]$patched, $expected) -or
    ![Linq.Enumerable]::SequenceEqual([byte[]](Get-OnionConfigPatch -Original $patched -Extensions 'M3U'), $expected) -or
    ![Linq.Enumerable]::SequenceEqual([byte[]](Get-OnionConfigPatch -Original $patched -Extensions @() -RemoveExtensions 'm3u'), $original)) {
    throw 'SD extension edits must preserve unrelated bytes and avoid duplicates'
}
Write-Output 'Checked menu defaults and SD configuration edits'

# Feed real conversion checks in memory. A descriptor must not silently
# retain a reference to a file whose extension will change.
. (Join-Path $app 'shared/source_policy.ps1')
. (Join-Path $app 'shared/conversion_layout.ps1')
$title = 'Orbit ' + [char]0x661f
$inputName = "Games/$title (Disk 2).nib"
$outputName = "Games/$title (Disk 2).g64"
$renames = Get-ConversionRenameMap @(
    [pscustomobject]@{ InputName = $inputName; Name = $outputName; Converter = $true }
)
if ($renames.Count -ne 1 -or $renames[$inputName] -cne $outputName) {
    throw 'Conversion rename map lost the original disk name'
}
foreach ($extension in 'cue', 'm3u') {
    $descriptor = "Lists/Orbit.$extension"
    foreach ($disk in 10, 2) {
        $path = "..\Games\$title (Disk $disk).nib"
        $text = if ($extension -eq 'cue') { 'FILE "' + $path + '" BINARY' } else { $path }
        $stream = [IO.MemoryStream]::new($utf8.GetBytes($text))
        try {
            $stream.Position = 1
            $rejected = $false
            try {
                Assert-ConversionDescriptorStream $stream $stream.Length $descriptor $renames
            } catch {
                if (!$_.Exception.Message.Contains("references $inputName,")) { throw }
                $rejected = $true
            }
            if ($rejected -ne ($disk -eq 2) -or $stream.Position -ne 1) {
                throw "Incorrect reference handling for $descriptor and disk $disk"
            }
        } finally {
            $stream.Dispose()
        }
    }
}
Write-Output 'Checked CUE and playlist references to renamed and unrelated disks'
Write-Output "Passed application tests on $Edition"
