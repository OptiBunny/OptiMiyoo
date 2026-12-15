#requires -Version 5.1
param([Parameter(Mandatory)][ValidateSet('Desktop', 'Core')][string]$Edition)
$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSEdition -cne $Edition -or
    ($Edition -eq 'Core' -and $PSVersionTable.PSVersion.Major -ne 7)) {
    throw "Wrong shell for $Edition"
}
Write-Output "Testing $Edition $($PSVersionTable.PSVersion)"
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'app'
$scripts = @(Get-ChildItem -LiteralPath $app -Filter '*.ps1' -Recurse -File)
if (!$scripts.Count) { throw 'Missing application scripts' }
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

# Only the disposable application copy may create runtime files.
$batch = Join-Path $env:RUNNER_TEMP ("OptiMiyoo-" + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $batch
$null = New-Item -ItemType Directory -Path "$batch/SRC", "$batch/DST"
Copy-Item -LiteralPath $app, (Join-Path $repo 'VERSION') -Destination $batch -Recurse
foreach ($disk in 10, 2) {
    [IO.File]::WriteAllBytes("$batch/SRC/Orbit (Disk $disk).adf", [byte[]]@(1, $disk, 3))
}
$scriptFile = Join-Path $batch 'app/playlists/make_playlists.ps1'
$hostExe = if ($Edition -eq 'Desktop') { 'powershell.exe' } else { 'pwsh.exe' }
& (Join-Path $PSHOME $hostExe) -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $scriptFile `
    -Root $batch -System AMIGA -Storage Folders -SourcePolicy Keep -Existing Skip -NoPause -NoAnimation -NoColor
if ($LASTEXITCODE -ne 0) { throw "Playlist process returned $LASTEXITCODE" }

$playlist = ".hidden/Orbit/Orbit (Disk 2).adf`n.hidden/Orbit/Orbit (Disk 10).adf`n"
if (![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes("$batch/DST/Orbit.m3u"), $utf8.GetBytes($playlist))) {
    throw 'Unexpected playlist paths, encoding or disk order'
}
foreach ($disk in 2, 10) {
    foreach ($folder in 'SRC', 'DST/.hidden/Orbit') {
        $bytes = [IO.File]::ReadAllBytes("$batch/$folder/Orbit (Disk $disk).adf")
        if (![Linq.Enumerable]::SequenceEqual($bytes, [byte[]]@(1, $disk, 3))) {
            throw "Disk $disk changed in $folder"
        }
    }
}
$reports = @(Get-ChildItem -LiteralPath $batch -File -Filter 'OptiMiyoo_*.csv')
if ($reports.Count -ne 1) { throw 'Expected one batch report' }
$rows = @(Import-Csv -LiteralPath $reports[0].FullName)
if ($rows.Count -ne 1 -or $rows[0].Result -cne 'Written' -or $rows[0].Playlist -cne 'Orbit.m3u' -or
    $rows[0].KeptFiles -cne '2' -or $rows[0].RemovedFiles -cne '0') {
    throw 'Batch report does not match the saved playlist and retained originals'
}
Write-Output "Passed application tests on $Edition"
