. (Join-Path $PSScriptRoot '../shared/compile_support.ps1')
# OptiMiyoo's display is deliberately separate from file processing.
. (Join-Path $PSScriptRoot '../shared/output_safety.ps1')
. (Join-Path $PSScriptRoot 'mio_idle_library.ps1')
. (Join-Path $PSScriptRoot 'mio_idle_scheduler.ps1')
. (Join-Path $PSScriptRoot 'menu_models.ps1')
. (Join-Path $PSScriptRoot '../shared/overwrite_prompt.ps1')
# Percentages use completed preparation items, completed jobs or measured bytes.
function Initialize-Display {
    if ($null -eq $script:UiRestoreState) {$script:UiRestoreState=@{}}
    $restore=$script:UiRestoreState
    if ($script:UiPinned) {$restore.Pinned=$true}
    if ($script:UiFrameTimer) {try {$script:UiFrameTimer.Dispose()} catch {}}
    $script:UiFrameTimer=$null
    $script:Esc=[string][char]27
    $script:UiRows=0; $script:UiTick=0; $script:UiLastStage=''
    $script:UiIdlePoseOverride=$null
    $script:UiIdleMenuCache=$null
    $script:UiMenuLayoutCache=$null
    $script:MioSparseCrtFps=12.0
    $script:MioSparseCrtLogoFrameCount=10
    $script:MioSparseCrtBunnyFrameCount=24
    $script:MioSparseCrtBunnyDelayMs=6000.0
    $script:MioSparseCrtGeometry=$null
    $script:MioSparseCrtGeometryKey=''
    $script:MioSweepLevels=@{}
    $script:OptiLogoMotionCache=@{}
    $script:OptiLogoMotionOrder=[System.Collections.Generic.Queue[string]]::new()
    $script:OptiLogoRowCache=@{}
    $script:OptiLogoRowOrder=[System.Collections.Generic.Queue[string]]::new()
    $script:UiLastLogoRows=@(); $script:UiLastLogoRow=0
    Reset-MioSparseCrt
    Initialize-MioIdleScheduler
    $script:MioRenderCache=@{}
    $script:MioGrayColors=$null; $script:MioCrtPalettes=@{}
    $script:OptiLogoGrayPaletteKey=$null; $script:OptiLogoGrayPalette=$null
    $script:MioCrtRowCache=@{}
    $script:MioCrtRowOrder=[System.Collections.Generic.Queue[string]]::new()
    $script:MioSparseCrtFrames=@{}
    $script:MioSparseCrtFrameOrder=[System.Collections.Generic.Queue[string]]::new()
    $script:OptiLogoFont=$null; $script:OptiLogoCache=@{}
    $script:UiPendingEvents=[System.Collections.Generic.List[string]]::new()
    $script:UiEventRows=[System.Collections.Generic.List[string]]::new()
    $script:UiBannerRows=0; $script:UiPinned=$false
    $script:UiGame='Awaiting game files'; $script:UiSystem='LOCAL'; $script:UiSetOutcome=''
    $script:UiStage='Ready'; $script:UiDetail='Source files remain in SRC.'
    $script:UiPercent=-1; $script:UiMood='idle'
    $script:UiPreparing=$false; $script:UiPreparationCompleted=0; $script:UiPreparationTotal=-1
    $script:UiProcessingStartSeconds=0.0
    $script:UiPreparationUnit='files'; $script:UiPreparationWatch=[Diagnostics.Stopwatch]::StartNew()
    $script:UiSay='Awaiting system selection.'
    $script:UiInteractive=$false; $script:UiAnsi=$false; $script:UiVT=$false
    $script:UiPanel=$false; $script:UiMenuActive=$false; $script:UiMenuLines=$null
    $script:UiPlainMenuControls=$null
    $script:UiOnionProgressStage=''; $script:UiOnionProgressFinished=$false
    $script:UiDemo=$false; $script:UiDemoPaused=$false; $script:UiPoseOverride=$null
    $script:UiDemoProgressTick=4; $script:UiDemoProgressStatus=''
    if ($script:DisplayEffect -notin 'CRT','Smooth') {$script:DisplayEffect='CRT'}
    $script:UiEffectClock=[Diagnostics.Stopwatch]::StartNew()
    $script:UiWatch=[Diagnostics.Stopwatch]::StartNew()
    $script:UiSizeWatch=[Diagnostics.Stopwatch]::StartNew()
    $script:Pride=@('255;115;154','255;181;115','255;225;132','144;225;173','110;202;255','194;160;255')
    $script:Trans=@('107;216;245','249;172;204','245;244;255','249;172;204','107;216;245')
    $script:UiWidth=78; $script:UiColumns=0; $script:UiHeight=0
    try {
        if (-not $restore.ContainsKey('Encoding')) {$restore.Encoding=[Console]::OutputEncoding}
        $script:UiInteractive=($Host.Name -eq 'ConsoleHost' -and -not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected)
        if ($script:UiInteractive -and $env:OS -eq 'Windows_NT') {
            if (-not ('OptiMiyoo.Terminal' -as [type])) {
                Add-OptiMiyooType -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace OptiMiyoo {
    public static class Terminal {
        [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
        [DllImport("kernel32.dll")] static extern uint GetConsoleOutputCP();
        [DllImport("kernel32.dll")] static extern bool SetConsoleOutputCP(uint codePage);
        [DllImport("kernel32.dll")] static extern bool GetConsoleMode(IntPtr h, out uint m);
        [DllImport("kernel32.dll")] static extern bool SetConsoleMode(IntPtr h, uint m);
        public static uint ReadOutputCodePage() { return GetConsoleOutputCP(); }
        public static bool RestoreOutputCodePage(uint codePage) { return SetConsoleOutputCP(codePage); }
        public static bool ReadMode(out uint mode) { return GetConsoleMode(GetStdHandle(-11),out mode); }
        public static bool RestoreMode(uint mode) { return SetConsoleMode(GetStdHandle(-11),mode); }
        public static bool Enable() {
            var h=GetStdHandle(-11); uint m;
            return GetConsoleMode(h,out m) && SetConsoleMode(h,m|4);
        }
    }
}
'@
            }
            $encodingBefore=[Console]::OutputEncoding
            [uint32]$outputCodePageBefore=[OptiMiyoo.Terminal]::ReadOutputCodePage()
            if ($outputCodePageBefore -eq 0) {throw 'Could not read the console output code page.'}
            if (-not $restore.ContainsKey('NativeOutputCodePage')) {$restore.NativeOutputCodePage=$outputCodePageBefore}
            try {
                # Wide console output avoids the UTF-8 console mode that loses
                # some Unicode key events; ConPTY transport remains UTF-8.
                [Console]::OutputEncoding=[Text.Encoding]::GetEncoding(437)
                [Console]::OutputEncoding=[Text.Encoding]::Unicode
            } catch {
                # A repeated initialization rolls back only its own attempt.
                try {[Console]::OutputEncoding=$encodingBefore} catch {}
                try {$null=[OptiMiyoo.Terminal]::RestoreOutputCodePage($outputCodePageBefore)} catch {}
                throw
            }
        } else {[Console]::OutputEncoding=New-Object Text.UTF8Encoding($false)}
        if ($script:UiInteractive) {
            $script:UiWidth=[Math]::Min(296,[Math]::Max(16,[Console]::WindowWidth-4))
            if (-not $restore.ContainsKey('Foreground')) {
                $restore.Cursor=$true
                try {$restore.Cursor=[Console]::CursorVisible} catch {}
                $restore.Foreground=$Host.UI.RawUI.ForegroundColor
                $restore.Background=$Host.UI.RawUI.BackgroundColor
            }
            $script:UiOldForeground=$restore.Foreground;$script:UiOldBackground=$restore.Background
            $Host.UI.RawUI.BackgroundColor='Black'
            $Host.UI.RawUI.ForegroundColor='White'
            try {
                if (-not $restore.ContainsKey('Title')) {$restore.Title=$Host.UI.RawUI.WindowTitle}
                $Host.UI.RawUI.WindowTitle='OptiMiyoo'
            } catch {}
            if ($script:UiInteractive) {
                if ($env:OS -eq 'Windows_NT') {
                    if (-not $restore.ContainsKey('OutputMode')) {
                        [uint32]$mode=0
                        if ([OptiMiyoo.Terminal]::ReadMode([ref]$mode)) {$restore.OutputMode=$mode}
                    }
                    $script:UiVT=($restore.ContainsKey('OutputMode') -and [OptiMiyoo.Terminal]::Enable())
                } else {$script:UiVT=($env:TERM -ne 'dumb')}
            }
        }
    } catch {$script:UiVT=$false}
    $script:UiAnsi=($script:UiVT -and -not $NoColor)
    if ($script:UiVT) {
        $script:UiColumns=[Console]::WindowWidth; $script:UiHeight=[Console]::WindowHeight
    }
    $script:UiPanel=($script:UiVT -and $script:UiWidth -ge 72 -and $script:UiHeight -ge 20)
    # Menus use brief idle gestures and cached sweeps, never continuous redraws.
    Sync-DisplayPreference
    if ($script:UiVT) {Initialize-FrameTimer}
    if ($script:UiVT -and (Get-Variable PSStyle -ErrorAction SilentlyContinue)) {
        if (-not $restore.ContainsKey('Rendering')) {$restore.Rendering=$PSStyle.OutputRendering}
        $PSStyle.OutputRendering='Ansi'
    }
}

function Initialize-FrameTimer {
    if ($env:OS -ne 'Windows_NT' -or $script:UiFrameTimer) {return}
    try {
        if (-not ('OptiMiyoo.FrameTimerV1' -as [type])) {
            Add-OptiMiyooType -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace OptiMiyoo {
    public sealed class FrameTimerV1 : IDisposable {
        [DllImport("kernel32.dll", EntryPoint="CreateWaitableTimerExW", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern SafeWaitHandle CreateWaitableTimerEx(IntPtr attributes, string name, uint flags, uint access);
        [DllImport("kernel32.dll", SetLastError=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool SetWaitableTimer(SafeWaitHandle timer, ref long due, int period, IntPtr callback, IntPtr state, bool resume);
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern uint WaitForSingleObject(SafeWaitHandle handle, uint timeout);
        SafeWaitHandle handle;
        public FrameTimerV1() {
            // A private high-resolution timer does not alter system-wide timer resolution.
            // Older Windows versions return an invalid handle and use the managed fallback.
            try { handle=CreateWaitableTimerEx(IntPtr.Zero, null, 2, 0x00100002); }
            catch (EntryPointNotFoundException) {}
            catch (DllNotFoundException) {}
        }
        public bool HighResolution {
            get { return handle!=null && !handle.IsInvalid && !handle.IsClosed; }
        }
        public bool Wait(int milliseconds) {
            if (milliseconds<=0 || !HighResolution) return false;
            long due=-(long)milliseconds*10000;
            return SetWaitableTimer(handle, ref due, 0, IntPtr.Zero, IntPtr.Zero, false)
                && WaitForSingleObject(handle, 0xffffffff)==0;
        }
        public void Dispose() {
            if (handle!=null) { handle.Dispose(); handle=null; }
        }
    }
}
'@
        }
        $script:UiFrameTimer=New-Object OptiMiyoo.FrameTimerV1
    } catch {$script:UiFrameTimer=$null}
}
function Wait-DisplayFrame([int]$Milliseconds) {
    # Rendering already consumed this frame's budget: proceed to useful work,
    # rather than adding a mandatory sleep to every slow frame.
    if ($Milliseconds -le 0) {return}
    if ($script:UiFrameTimer) {
        try {if ($script:UiFrameTimer.Wait($Milliseconds)) {return}} catch {}
    }
    Start-Sleep -Milliseconds $Milliseconds
}

function Update-DisplaySize([switch]$Throttled) {
    if (-not $script:UiVT) {return $false}
    if ($Throttled -and $script:UiSizeWatch -and $script:UiSizeWatch.ElapsedMilliseconds -lt 100) {return $false}
    if ($script:UiSizeWatch) {$script:UiSizeWatch.Restart()}
    try {$columns=[Console]::WindowWidth; $height=[Console]::WindowHeight} catch {return $false}
    if ($columns -eq $script:UiColumns -and $height -eq $script:UiHeight) {return $false}
    # A terminal may reflow old rows on resize. Their previous cursor offsets
    # are no longer valid: reset the visible panel once, then redraw at its new size.
    if ($script:UiPinned) {
        [Console]::Write($script:Esc+'[?25l'+$script:Esc+'[r'+$script:Esc+'[2J'+$script:Esc+'[H')
        $script:UiRows=0; $script:UiBannerRows=0; $script:UiPinned=$false
    }
    $script:UiColumns=$columns; $script:UiHeight=$height
    $script:MioSparseCrtGeometry=$null; $script:MioSparseCrtGeometryKey=''
    $script:UiIdleMenuCache=$null
    $script:UiMenuLayoutCache=$null
    $script:UiWidth=[Math]::Min(296,[Math]::Max(16,$columns-4))
    $script:UiPanel=($script:UiWidth -ge 72 -and $height -ge 20)
    return $true
}

function Get-DisplayArtMode {
    if (-not $script:UiVT) {return 'Plain'}
    if ($script:UiAnsi) {return 'Color'}
    return 'Gray'
}
function ConvertTo-DisplayGray([string]$Rgb) {
    $channels=$Rgb.Split(';')
    $level=[int][Math]::Round(0.2126*[int]$channels[0]+0.7152*[int]$channels[1]+0.0722*[int]$channels[2])
    return ('{0};{0};{0}' -f $level)
}
function Color-Text([string]$Text,[string]$Rgb='218;224;244') {
    if ($script:UiAnsi) {return ($script:Esc+'[38;2;'+$Rgb+'m'+$Text+$script:Esc+'[0m')}
    return $Text
}
function Sync-DisplayPreference {
    if ((Get-Command Test-ApplicationWorker -ErrorAction SilentlyContinue) -and (Test-ApplicationWorker)) {
        $null=Invoke-ApplicationRpc -Operation Display.Preference -Payload @{Preference=[string]$script:DisplayEffect}
    }
}
function Switch-DisplayEffect {
    if ($script:DisplayEffect -eq 'CRT') {$script:DisplayEffect='Smooth'}
    else {$script:DisplayEffect='CRT'}
    Sync-DisplayPreference
}
function Rainbow-Text([string]$Text,[bool]$Soft=$false,[int]$Shift=0) {
    if (-not $script:UiAnsi) {return $Text}
    $palette=$script:Pride; if ($Soft) {$palette=$script:Trans}
    $out=[Text.StringBuilder]::new()
    $prefix=$script:Esc+'[38;2;'; $reset=$script:Esc+'[0m'
    for ($i=0;$i -lt $Text.Length;$i++) {
        $rgb=$palette[([int][Math]::Floor($i/4)+$Shift)%$palette.Count]
        [void]$out.Append($prefix+$rgb+'m'+$Text[$i]+$reset)
    }
    return $out.ToString()
}
function Get-BorderCellIndex([int]$X,[int]$Y,[int]$Width,[int]$Height) {
    # Clockwise, with each corner counted once: top, right, bottom, left.
    if ($Height -eq 1 -or $Y -eq 0) {return $X}
    if ($X -eq $Width-1) {return ($Width-1+$Y)}
    if ($Y -eq $Height-1) {return (2*($Width-1)+$Height-1-$X)}
    return (2*($Width-1)+2*($Height-1)-$Y)
}
function Get-BorderStyle([int]$Width,[int]$Height) {
    return [pscustomobject]@{Width=$Width;Height=$Height;Pride=$script:Pride;Trans=$script:Trans}
}
function Format-BorderText([string]$Text,[int]$X,[int]$Y,$Style,[bool]$Soft=$false) {
    if (-not $script:UiAnsi) {return $Text}
    $palette=$Style.Pride; if ($Soft) {$palette=$Style.Trans}
    $position=Get-BorderCellIndex $X $Y $Style.Width $Style.Height
    $direction=1; if ($Style.Height -gt 1 -and $Y -eq $Style.Height-1) {$direction=-1}
    $out=[Text.StringBuilder]::new()
    $prefix=$script:Esc+'[38;2;'; $reset=$script:Esc+'[0m'
    # Normal borders and stripe cells are ASCII. Keep the existing per-unit
    # behavior for other text while sending one escape for each color run.
    $grouped=$Text.Length -gt 1 -and $Text -cnotmatch '[^\x20-\x7e]'
    for ($i=0;$i -lt $Text.Length;) {
        $at=$position+$i*$direction
        $band=[int][Math]::Floor($at/4)
        $rgb=$palette[$band%$palette.Count]
        $length=1
        if ($grouped) {
            $offset=$at-4*$band
            $remaining=if ($direction -gt 0) {4-$offset} else {$offset+1}
            $length=[Math]::Min($remaining,$Text.Length-$i)
        }
        [void]$out.Append($prefix+$rgb+'m'+$Text.Substring($i,$length)+$reset)
        $i+=$length
    }
    return $out.ToString()
}
function Format-DisplayStripe([string]$Text,[bool]$Soft=$false) {
    if (-not $script:UiAnsi) {return $Text}
    return (Format-BorderText $Text 0 0 (Get-BorderStyle $Text.Length 1) $Soft)
}

function Get-TextElementWidth([string]$Element) {
    if ([char]::IsSurrogate($Element[0]) -and
        ($Element.Length -lt 2 -or -not [char]::IsSurrogatePair($Element,0))) {return 1}
    $code=[char]::ConvertToUtf32($Element,0)
    $category=[Globalization.CharUnicodeInfo]::GetUnicodeCategory($Element,0)
    if ($category -in 'NonSpacingMark','EnclosingMark','Format') {return 0}
    # Bare text sun/heart occupy one cell; keep selector sequences unchanged.
    if ($Element.Length -eq 1 -and ($code -eq 0x2600 -or $code -eq 0x2764)) {return 1}
    # Wide CJK/fullwidth characters and emoji need two console cells. Treat
    # supplementary symbols conservatively; never split surrogate pairs.
    if ($code -ge 0x10000 -or $Element.Contains([string][char]0xFE0F) -or
        ($code -ge 0x1100 -and $code -le 0x115F) -or
        ($code -ge 0x231A -and $code -le 0x231B) -or
        ($code -ge 0x2329 -and $code -le 0x232A) -or
        ($code -ge 0x23E9 -and $code -le 0x23EC) -or
        $code -eq 0x23F0 -or
        $code -eq 0x23F3 -or
        ($code -ge 0x25FD -and $code -le 0x25FE) -or
        ($code -ge 0x2600 -and $code -le 0x27BF) -or
        ($code -ge 0x2B1B -and $code -le 0x2B1C) -or
        $code -eq 0x2B50 -or
        $code -eq 0x2B55 -or
        ($code -ge 0x2E80 -and $code -le 0xA4CF) -or
        ($code -ge 0xAC00 -and $code -le 0xD7A3) -or
        ($code -ge 0xF900 -and $code -le 0xFAFF) -or
        ($code -ge 0xFE10 -and $code -le 0xFE6F) -or
        ($code -ge 0xFF00 -and $code -le 0xFF60) -or
        ($code -ge 0xFFE0 -and $code -le 0xFFE6)) {return 2}
    return 1
}
function Get-TextWidth([string]$Text) {
    if ($Text -notmatch '[^\x00-\x7F]') {return $Text.Length}
    $width=0; $elements=[Globalization.StringInfo]::GetTextElementEnumerator($Text)
    while ($elements.MoveNext()) {
        $element=$elements.GetTextElement()
        if ($element.Length -eq 1 -and [int]$element[0] -lt 128) {$width++}
        else {$width+=Get-TextElementWidth $element}
    }
    return $width
}
function Get-TextPrefix([string]$Text,[int]$Width) {
    if ($Text -notmatch '[^\x00-\x7F]') {return $Text.Substring(0,[Math]::Max(0,[Math]::Min($Width,$Text.Length)))}
    $used=0; $length=0; $elements=[Globalization.StringInfo]::GetTextElementEnumerator($Text)
    while ($elements.MoveNext()) {
        $element=$elements.GetTextElement()
        $cells=1
        if ($element.Length -ne 1 -or [int]$element[0] -ge 128) {$cells=Get-TextElementWidth $element}
        if ($used+$cells -gt $Width) {break}
        $used+=$cells; $length+=$element.Length
    }
    # Keep the existing cell budget. If the legacy enumerator stopped inside
    # an emoji sequence, move the whole sequence to the next row when possible.
    if ($length -gt 0 -and $length -lt $Text.Length -and $Text -match '[\u200C\u200D]|\uD83C[\uDDE6-\uDDFF\uDFFB-\uDFFF]') {
        try {
            if ($script:InputTextLegacyElements -and $script:InputTextInitializationState -ne -1) {
                $starts=Get-InputTextStarts $Text
                $at=[Array]::BinarySearch($starts,$length)
                if ($at -lt 0) {
                    $start=$starts[(-bnot $at)-1]
                    if ($start -gt 0) {$length=$start}
                }
            }
        } catch {
            # Keep displaying results if the optional legacy helper cannot load.
        }
    }
    return $Text.Substring(0,$length)
}
function Fit-Text([string]$Text,[int]$Width) {
    $Text=$Text -replace '[\x00-\x1f\x7f-\x9f]',' '
    # Menu labels and padding are mostly ASCII. Keep grapheme-aware handling
    # for Unicode paths without enumerating every ordinary cell every frame.
    if ($Text -notmatch '[^\x00-\x7F]') {
        if ($Text.Length -gt $Width) {
            if ($Width -le 3) {return ('.'*$Width)}
            return ($Text.Substring(0,$Width-3)+'...')
        }
        return $Text.PadRight($Width)
    }
    if ((Get-TextWidth $Text) -gt $Width) {
        if ($Width -le 3) {return ('.'*$Width)}
        $Text=(Get-TextPrefix $Text ($Width-3))+'...'
    }
    return $Text+(' '*[Math]::Max(0,$Width-(Get-TextWidth $Text)))
}
# Keep helper availability independent from console/VT initialization. The parent
# also includes the literal helper in the precompiled isolated-worker assembly.
if($null -eq $script:InputTextInitializationState){$script:InputTextInitializationState=0;$script:InputTextType=$null}
$script:InputTextLegacyElements=([Globalization.StringInfo]::ParseCombiningCharacters((-join [char[]]@(0xD83C,0xDDEC,0xD83C,0xDDE7))).Length -ne 1)

function Initialize-InputText {
 if($script:InputTextInitializationState -eq 1){return $script:InputTextType}
 if($script:InputTextInitializationState -eq -1){throw [InvalidOperationException]::new('Unicode input editing could not initialize. Restart OptiMiyoo and try again.')}
 # Mark the attempt before invoking the compiler. Failure/reentry cannot cause
 # another compilation per key. Retain no ErrorRecord or private error text.
 $script:InputTextInitializationState=-1
 try {
  $candidate='OptiMiyoo.InputTextV1' -as [type]
  if($null -eq $candidate){
  Add-OptiMiyooType -TypeDefinition @'
// Unicode 15.0 property subsets: see third_party/unicode/SOURCE.txt
// and third_party/unicode/LICENSE.txt for provenance and permission.
// This legacy caret adapter intentionally does not implement all of UAX29.
using System;
using System.Globalization;

namespace OptiMiyoo {
    public static class InputTextV1 {
        private static readonly int[] PictographicRanges = new int[] { 0xA9, 0xA9,
            0xAE, 0xAE,
            0x203C, 0x203C,
            0x2049, 0x2049,
            0x2122, 0x2122,
            0x2139, 0x2139,
            0x2194, 0x2199,
            0x21A9, 0x21AA,
            0x231A, 0x231B,
            0x2328, 0x2328,
            0x2388, 0x2388,
            0x23CF, 0x23CF,
            0x23E9, 0x23F3,
            0x23F8, 0x23FA,
            0x24C2, 0x24C2,
            0x25AA, 0x25AB,
            0x25B6, 0x25B6,
            0x25C0, 0x25C0,
            0x25FB, 0x25FE,
            0x2600, 0x2605,
            0x2607, 0x2612,
            0x2614, 0x2685,
            0x2690, 0x2705,
            0x2708, 0x2712,
            0x2714, 0x2714,
            0x2716, 0x2716,
            0x271D, 0x271D,
            0x2721, 0x2721,
            0x2728, 0x2728,
            0x2733, 0x2734,
            0x2744, 0x2744,
            0x2747, 0x2747,
            0x274C, 0x274C,
            0x274E, 0x274E,
            0x2753, 0x2755,
            0x2757, 0x2757,
            0x2763, 0x2767,
            0x2795, 0x2797,
            0x27A1, 0x27A1,
            0x27B0, 0x27B0,
            0x27BF, 0x27BF,
            0x2934, 0x2935,
            0x2B05, 0x2B07,
            0x2B1B, 0x2B1C,
            0x2B50, 0x2B50,
            0x2B55, 0x2B55,
            0x3030, 0x3030,
            0x303D, 0x303D,
            0x3297, 0x3297,
            0x3299, 0x3299,
            0x1F000, 0x1F0FF,
            0x1F10D, 0x1F10F,
            0x1F12F, 0x1F12F,
            0x1F16C, 0x1F171,
            0x1F17E, 0x1F17F,
            0x1F18E, 0x1F18E,
            0x1F191, 0x1F19A,
            0x1F1AD, 0x1F1E5,
            0x1F201, 0x1F20F,
            0x1F21A, 0x1F21A,
            0x1F22F, 0x1F22F,
            0x1F232, 0x1F23A,
            0x1F23C, 0x1F23F,
            0x1F249, 0x1F3FA,
            0x1F400, 0x1F53D,
            0x1F546, 0x1F64F,
            0x1F680, 0x1F6FF,
            0x1F774, 0x1F77F,
            0x1F7D5, 0x1F7FF,
            0x1F80C, 0x1F80F,
            0x1F848, 0x1F84F,
            0x1F85A, 0x1F85F,
            0x1F888, 0x1F88F,
            0x1F8AE, 0x1F8FF,
            0x1F90C, 0x1F93A,
            0x1F93C, 0x1F945,
            0x1F947, 0x1FAFF,
            0x1FC00, 0x1FFFD };
        private static readonly int[] BarrierRanges = new int[] { 0x0, 0x1F,
            0x7F, 0x9F,
            0xAD, 0xAD,
            0x61C, 0x61C,
            0x180E, 0x180E,
            0x200B, 0x200B,
            0x200E, 0x200F,
            0x2028, 0x202E,
            0x2060, 0x206F,
            0xFEFF, 0xFEFF,
            0xFFF0, 0xFFFB,
            0x13430, 0x1343F,
            0x1BCA0, 0x1BCA3,
            0x1D173, 0x1D17A,
            0xE0000, 0xE001F,
            0xE0080, 0xE00FF,
            0xE01F0, 0xE0FFF };
        private static readonly bool LegacyElements =
            StringInfo.ParseCombiningCharacters("\uD83C\uDDEC\uD83C\uDDE7").Length != 1;

        public static bool UsesLegacyElements { get { return LegacyElements; } }

        private static bool Contains(int code, int[] ranges) {
            int low = 0, high = ranges.Length / 2 - 1;
            while (low <= high) {
                int middle = low + (high - low) / 2, at = middle * 2;
                if (code < ranges[at]) high = middle - 1;
                else if (code > ranges[at + 1]) low = middle + 1;
                else return true;
            }
            return false;
        }

        private static int ScalarAt(string text, int offset) {
            char unit = text[offset];
            if (Char.IsHighSurrogate(unit) && offset + 1 < text.Length && Char.IsLowSurrogate(text[offset + 1]))
                return Char.ConvertToUtf32(text, offset);
            return unit; // Preserve an isolated UTF-16 unit without throwing.
        }

        private static int PreviousScalar(string text, int offset) {
            int at = offset - 1;
            if (at > 0 && Char.IsLowSurrogate(text[at]) && Char.IsHighSurrogate(text[at - 1])) at--;
            return at;
        }

        private static bool ExtendSubset(string text, int offset, int code) {
            if (code == 0x200C || (code >= 0xFE00 && code <= 0xFE0F) ||
                (code >= 0xE0100 && code <= 0xE01EF) || (code >= 0x1F3FB && code <= 0x1F3FF)) return true;
            if (code >= 0xD800 && code <= 0xDFFF) return false;
            UnicodeCategory category = CharUnicodeInfo.GetUnicodeCategory(text, offset);
            return category == UnicodeCategory.NonSpacingMark || category == UnicodeCategory.EnclosingMark;
        }

        private static bool SuppressedBoundary(string text, int offset, int precedingIndicators) {
            if (offset <= 0 || offset >= text.Length) return false;
            int right = ScalarAt(text, offset), leftAt = PreviousScalar(text, offset);
            int left = ScalarAt(text, leftAt);
            if ((right >= 0xD800 && right <= 0xDFFF) || (left >= 0xD800 && left <= 0xDFFF)) return false;
            if (Contains(left, BarrierRanges) || Contains(right, BarrierRanges)) return false;
            if (right == 0x200C || right == 0x200D || (right >= 0x1F3FB && right <= 0x1F3FF)) return true;
            if (left == 0x200D && Contains(right, PictographicRanges)) {
                int scan = PreviousScalar(text, leftAt);
                while (scan >= 0) {
                    int code = ScalarAt(text, scan);
                    if (!ExtendSubset(text, scan, code)) return Contains(code, PictographicRanges);
                    scan = PreviousScalar(text, scan);
                }
                return false;
            }
            if (left >= 0x1F1E6 && left <= 0x1F1FF && right >= 0x1F1E6 && right <= 0x1F1FF) {
                int count = precedingIndicators;
                if (count < 0) {
                    count = 0;
                    int scan = leftAt;
                    while (scan >= 0) {
                        int code = ScalarAt(text, scan);
                        if (code < 0x1F1E6 || code > 0x1F1FF) break;
                        count++;
                        scan = PreviousScalar(text, scan);
                    }
                }
                return (count & 1) == 1;
            }
            return false;
        }

        private static bool HasCandidate(string text) {
            for (int i = 0; i < text.Length; i++) {
                char unit = text[i];
                if (unit == 0x200C || unit == 0x200D) return true;
                if (unit == 0xD83C && i + 1 < text.Length) {
                    int next = text[i + 1];
                    if ((next >= 0xDDE6 && next <= 0xDDFF) || (next >= 0xDFFB && next <= 0xDFFF)) return true;
                }
            }
            return false;
        }

        public static int[] GetStarts(string text) {
            if (text == null) text = String.Empty;
            int[] starts = StringInfo.ParseCombiningCharacters(text);
            if (!LegacyElements || !HasCandidate(text)) return starts;
            // Count scalar RI runs once. Recounting each prefix would be quadratic.
            // Non-RI scalars, including Extend and ZWJ, reset the run exactly as Move.
            int[] precedingIndicators = new int[text.Length + 1];
            int offset = 0, run = 0;
            while (offset < text.Length) {
                int code = ScalarAt(text, offset);
                run = code >= 0x1F1E6 && code <= 0x1F1FF ? run + 1 : 0;
                offset += code > 0xFFFF ? 2 : 1;
                precedingIndicators[offset] = run;
            }
            int[] kept = new int[starts.Length];
            int count = 0;
            for (int i = 0; i < starts.Length; i++) {
                int start = starts[i];
                if (!SuppressedBoundary(text, start, precedingIndicators[start]))
                    kept[count++] = start;
            }
            if (count == starts.Length) return starts;
            Array.Resize(ref kept, count);
            return kept;
        }
        public static int Move(string text, int caret, int direction) {
            if (text == null) text = String.Empty;
            caret = Math.Max(0, Math.Min(text.Length, caret));
            bool ascii = true;
            for (int i = 0; i < text.Length; i++) if (text[i] > 0x7F) { ascii = false; break; }
            if (ascii) return Math.Max(0, Math.Min(text.Length, caret + Math.Sign(direction)));
            int[] starts = StringInfo.ParseCombiningCharacters(text);
            int at = Array.BinarySearch(starts, caret);
            if (direction > 0) {
                at = at >= 0 ? at + 1 : ~at;
                if (at >= starts.Length) return text.Length;
            } else {
                at = at >= 0 ? at - 1 : (~at) - 1;
                if (at < 0) return 0;
            }
            if (LegacyElements && HasCandidate(text)) {
                int step = direction > 0 ? 1 : -1;
                while (at >= 0 && at < starts.Length && SuppressedBoundary(text, starts[at], -1)) at += step;
                if (at < 0) return 0;
                if (at >= starts.Length) return text.Length;
            }
            return starts[at];
        }
    }
}
'@
  $candidate='OptiMiyoo.InputTextV1' -as [type]
 }
  if($null -eq $candidate){throw 'Expected pure text helper was not created.'}
  $method=$candidate.GetMethod('Move',[type[]]@([string],[int],[int]))
  if($null -eq $method -or -not $method.IsStatic -or $method.ReturnType -ne [int]){throw 'Unexpected pure text helper signature.'}
  $startsMethod=$candidate.GetMethod('GetStarts',[type[]]@([string]))
  if($null -eq $startsMethod -or -not $startsMethod.IsStatic -or $startsMethod.ReturnType -ne [int[]]){throw 'Unexpected pure text starts signature.'}
  $script:InputTextType=$candidate;$script:InputTextInitializationState=1
  return $candidate
 } catch {
  $script:InputTextType=$null
  throw [InvalidOperationException]::new('Unicode input editing could not initialize. Restart OptiMiyoo and try again.')
 }
}

function Get-InputCaretOffset([string]$Text,[int]$Caret,[int]$Direction) {
 $Caret=[Math]::Max(0,[Math]::Min($Text.Length,$Caret))
 if($Text -notmatch '[^\x00-\x7F]'){return [Math]::Max(0,[Math]::Min($Text.Length,$Caret+[Math]::Sign($Direction)))}
 if($script:InputTextLegacyElements -and $Text -match '[\u200C\u200D]|\uD83C[\uDDE6-\uDDFF\uDFFB-\uDFFF]') {
  $textType=Initialize-InputText
  return $textType::Move($Text,$Caret,$Direction)
 }
 # Modern runtimes and simple legacy Unicode retain the exact original route.
 # They do not require a new compiler initialization, even after a failed attempt.
 $starts=[Globalization.StringInfo]::ParseCombiningCharacters($Text)
 $at=[Array]::BinarySearch($starts,$Caret)
 if($Direction -gt 0) {
  if($at -ge 0){$at++}else{$at=-bnot $at}
  if($at -ge $starts.Length){return $Text.Length}
 } else {
  if($at -ge 0){$at--}else{$at=(-bnot $at)-1}
  if($at -lt 0){return 0}
 }
 return $starts[$at]
}
function Get-InputTextStarts([string]$Text) {
 if($script:InputTextLegacyElements -and $Text -match '[\u200C\u200D]|\uD83C[\uDDE6-\uDDFF\uDFFB-\uDFFF]'){
  $textType=Initialize-InputText
  return ,($textType::GetStarts($Text))
 }
 return ,([Globalization.StringInfo]::ParseCombiningCharacters($Text))
}

function Get-InputTextLayout([string]$Text) {
 $starts=Get-InputTextStarts $Text
 $widths=[int[]]::new($starts.Length);[long]$total=0
 for($i=0;$i -lt $starts.Length;$i++){
  $end=$Text.Length;if($i+1 -lt $starts.Length){$end=$starts[$i+1]}
  $widths[$i]=Get-TextElementWidth $Text.Substring($starts[$i],$end-$starts[$i])
  $total+=$widths[$i]
 }
 return [pscustomobject]@{Starts=$starts;Widths=$widths;Total=$total}
}

function Fit-InputText([string]$Text,[int]$Width) {
 if($Width -le 0){return ''}
 $Text=$Text -replace '[\x00-\x1f\x7f-\x9f]',' '
 if($Text -notmatch '[^\x00-\x7F]'){return Fit-Text $Text $Width}
 $layout=Get-InputTextLayout $Text
 if($layout.Total -le $Width){return $Text+(' '*[int]($Width-$layout.Total))}
 if($Width -le 3){return ('.'*$Width)}
 [long]$used=0;$end=0;$budget=$Width-3
 for($i=0;$i -lt $layout.Starts.Length;$i++){
  if($used+$layout.Widths[$i] -gt $budget){break}
  $used+=$layout.Widths[$i]
  $end=$Text.Length;if($i+1 -lt $layout.Starts.Length){$end=$layout.Starts[$i+1]}
 }
 return $Text.Substring(0,$end)+'...'+(' '*[int]($Width-$used-3))
}

function Get-InputViewport([string]$Text,[int]$Caret,[int]$Width) {
 $Caret=[Math]::Max(0,[Math]::Min($Text.Length,$Caret))
 if($Width -lt 1){return [pscustomobject]@{Text='';Caret=0;CaretTextIndex=0}}
 if($Text -notmatch '[^\x00-\x7F]'){
  $offset=[Math]::Max(0,$Caret-$Width+1)
  return [pscustomobject]@{Text=$Text.Substring($offset,[Math]::Min($Width,$Text.Length-$offset));Caret=$Caret-$offset;CaretTextIndex=$Caret-$offset}
 }
 $starts=Get-InputTextStarts $Text;$at=$starts.Length
 # Cache width+1 so zero denotes an unvisited cluster, including zero-width ones.
 # Only the visible neighborhood needs PowerShell width calls on ordinary text.
 $widths=[int[]]::new($starts.Length)
 if($Caret -lt $Text.Length){
  $at=[Array]::BinarySearch($starts,$Caret)
  if($at -lt 0){$at=(-bnot $at)-1;$Caret=$starts[$at]}
 }
 $reserve=1
 if($Caret -lt $Text.Length){
  $elementEnd=$Text.Length;if($at+1 -lt $starts.Length){$elementEnd=$starts[$at+1]}
  $widths[$at]=(Get-TextElementWidth $Text.Substring($starts[$at],$elementEnd-$starts[$at]))+1
  $reserve=[Math]::Max(1,$widths[$at]-1)
 }
 if($reserve -gt $Width){return [pscustomobject]@{Text='';Caret=0;CaretTextIndex=0}}
 $offset=$Caret;$offsetIndex=$at;[long]$cells=0
 for($i=$at-1;$i -ge 0;$i--){
  if($widths[$i] -eq 0){
   $elementEnd=$Text.Length;if($i+1 -lt $starts.Length){$elementEnd=$starts[$i+1]}
   $widths[$i]=(Get-TextElementWidth $Text.Substring($starts[$i],$elementEnd-$starts[$i]))+1
  }
  $cellsHere=$widths[$i]-1
  if($cells+$cellsHere -gt $Width-$reserve){break}
  $cells+=$cellsHere;$offset=$starts[$i];$offsetIndex=$i
 }
 [long]$used=0;$end=$offset
 for($i=$offsetIndex;$i -lt $starts.Length;$i++){
  if($widths[$i] -eq 0){
   $elementEnd=$Text.Length;if($i+1 -lt $starts.Length){$elementEnd=$starts[$i+1]}
   $widths[$i]=(Get-TextElementWidth $Text.Substring($starts[$i],$elementEnd-$starts[$i]))+1
  }
  $cellsHere=$widths[$i]-1
  if($used+$cellsHere -gt $Width){break}
  $used+=$cellsHere
  $end=$Text.Length;if($i+1 -lt $starts.Length){$end=$starts[$i+1]}
 }
 return [pscustomobject]@{Text=$Text.Substring($offset,$end-$offset);Caret=$cells;CaretTextIndex=$Caret-$offset}
}

function Format-InputField($Viewport,[int]$Width,[bool]$ShowCaret=$true) {
 $text=Fit-InputText $Viewport.Text $Width
 $visible=($ShowCaret -and $script:UiVT)
 if(-not $visible -or $text.Length -eq 0){return $text}
 $index=[Math]::Max(0,[Math]::Min($text.Length-1,$Viewport.CaretTextIndex))
 if($text -notmatch '[^\x00-\x7F]'){
  return ($text.Substring(0,$index)+$script:Esc+'[7m'+$text[$index]+$script:Esc+'[27m'+$text.Substring($index+1))
 }
 $starts=Get-InputTextStarts $text;$at=[Array]::BinarySearch($starts,$index)
 if($at -lt 0){$at=(-bnot $at)-1}
 $start=$starts[$at];$end=$text.Length;if($at+1 -lt $starts.Length){$end=$starts[$at+1]}
 return ($text.Substring(0,$start)+$script:Esc+'[7m'+$text.Substring($start,$end-$start)+$script:Esc+'[27m'+$text.Substring($end))
}
function Clear-DisplayPanel {
    $script:UiIdleMenuCache=$null
    [void](Update-DisplaySize)
    if ($script:UiRows -gt 0) {
        # Plain questions use the area below the pinned banner. Their output
        # can scroll there without moving the logo out of the viewport.
        [Console]::Write($script:Esc+'[?25l'+$script:Esc+'['+($script:UiBannerRows+1)+';1H'+$script:Esc+'[J')
        $script:UiRows=0
    }
    if ($script:UiPendingEvents -and $script:UiPendingEvents.Count -gt 0) {
        [Console]::Write(($script:UiPendingEvents.ToArray() -join "`r`n")+"`r`n")
        $script:UiPendingEvents.Clear()
    }
}
function Restore-Display {
    $restore=$script:UiRestoreState
    if ($null -eq $restore) {return}
    $script:UiRestoreState=$null
    try {
        if ($script:UiFrameTimer) {try {$script:UiFrameTimer.Dispose()} catch {}}
        $script:UiFrameTimer=$null
        Complete-PreparationProgress
        Clear-DisplayPanel
    } finally {
        if ($script:UiPinned -or $restore.Pinned) {
            # Layout flags may have been reset by another Initialize-Display.
            try {[Console]::Write($script:Esc+'7'+$script:Esc+'[r'+$script:Esc+'8')} catch {}
        }
        $script:UiPinned=$false; $script:UiBannerRows=0
        # Reset display attributes before restoring the caller's native colors.
        if ($script:UiVT) {try {[Console]::Write($script:Esc+'[0m')} catch {}}
        if ($restore.ContainsKey('Cursor')) {try {[Console]::CursorVisible=$restore.Cursor} catch {}}
        if ($restore.ContainsKey('Foreground')) {try {$Host.UI.RawUI.BackgroundColor=$restore.Background;$Host.UI.RawUI.ForegroundColor=$restore.Foreground} catch {}}
        if ($restore.ContainsKey('Title')) {try {$Host.UI.RawUI.WindowTitle=$restore.Title} catch {}}
        if ($restore.ContainsKey('Encoding')) {try {[Console]::OutputEncoding=$restore.Encoding} catch {}}
        if ($restore.ContainsKey('NativeOutputCodePage')) {try {$null=[OptiMiyoo.Terminal]::RestoreOutputCodePage($restore.NativeOutputCodePage)} catch {}}
        if ($restore.ContainsKey('OutputMode')) {try {$null=[OptiMiyoo.Terminal]::RestoreMode($restore.OutputMode)} catch {}}
        if ($restore.ContainsKey('Rendering')) {try {$PSStyle.OutputRendering=$restore.Rendering} catch {}}
        $script:UiInteractive=$false; $script:UiAnsi=$false; $script:UiVT=$false
        $script:UiPanel=$false
    }
}
function Write-RetroStripe {
    Clear-DisplayPanel
    Write-Host ('  '+(Rainbow-Text ('='*$script:UiWidth)))
}
function Write-Event([string]$Label,[string]$Message) {
    Write-Log ($Label+': '+$Message)
    # The fixed panel owns routine per-file progress. Keep the area above it
    # for notices and retain every detailed event in the log (and plain output).
    if ($script:UiVT -and $Label -notin 'ERROR','FAILED','WARN','WARNING','UNSUPPORTED','CORE','MODE','SOURCE','OUTPUT','FOUND','QUEUE','NOTE','TAPES','DONE','EMPTY') {return}
    Write-Notice $Label $Message
}
function Write-Notice([string]$Label,[string]$Message) {
    $Label=ConvertTo-SafeExternalText $Label
    $Message=ConvertTo-SafeExternalText $Message
    # Rendering is separate from logging so a failed log can safely report
    # its own warning without recursion or writing through an active panel.
    $rgb='107;216;245'
    if ($Label -in 'ERROR','FAILED') {$rgb='255;153;205'}
    elseif ($Label -in 'SKIP','NOTE','CHECK','WARN','WARNING') {$rgb='255;221;144'}
    elseif ($Label -in 'READY','DONE','ORDER') {$rgb='194;174;255'}
    if ($script:UiVT -and $script:UiRows -gt 0 -and -not $script:UiDemo) {
        # Logging must not erase the live panel. Queue complete, explicitly
        # wrapped rows; the next frame appends them above the bunny in one write.
        $rows=@(Get-MenuRows @(('[{0,-7}] {1}' -f $Label,$Message)) ([Math]::Max(16,$script:UiColumns-4)))
        for ($i=0;$i -lt $rows.Count;$i++) {
            $row=$rows[$i]
            if ($i -eq 0) {$row=(Color-Text $row.Substring(0,9) $rgb)+$row.Substring(9)}
            $script:UiPendingEvents.Add('  '+$row)
        }
        Draw-DisplayPanel
    } else {
        Clear-DisplayPanel
        Write-Host ('  '+(Color-Text ('[{0,-7}]' -f $Label) $rgb)+' '+$Message)
    }
}
function Reset-MioSparseCrt([switch]$KeepIntro) {
    $script:UiSparseCrtPhase=-1
    $script:UiSparseCrtRegion=''
    $script:UiSparseCrtLastTimeMs=-1.0
    $script:MioSynchronizedCrtState=$null
    if (-not $KeepIntro) {
        $script:UiSparseCrtIntroPending=$true
        $script:MioSparseCrtGeometry=$null; $script:MioSparseCrtGeometryKey=''
    }
}
function Update-MioSparseCrt([double]$ElapsedMs,[bool]$HasText=$false,[bool]$VisibleBunny=$true) {
    $eligible=(-not $NoAnimation -and $script:UiVT -and $script:UiPanel -and $VisibleBunny -and
        -not $script:UiDemo -and $script:DisplayEffect -eq 'CRT')
    if (-not $eligible -or $ElapsedMs -lt 0 -or [double]::IsNaN($ElapsedMs) -or [double]::IsInfinity($ElapsedMs)) {
        $changed=($script:UiSparseCrtPhase -ge 0)
        Reset-MioSparseCrt -KeepIntro
        return $changed
    }
    $reversed=($script:UiSparseCrtLastTimeMs -ge 0 -and $ElapsedMs -lt $script:UiSparseCrtLastTimeMs)
    $script:UiSparseCrtLastTimeMs=$ElapsedMs
    return Update-MioSynchronizedCrt $ElapsedMs ($HasText -or $script:UiDemoPaused -or $reversed)
}
function Update-MioSynchronizedCrt([double]$ElapsedMs,[bool]$Cancel) {
    $idle=$script:MioIdleSchedulerState
    if (-not $script:MioSynchronizedCrtState) {
        $script:MioSynchronizedCrtState=@{GestureSerial=$idle.GestureSerial;InputSerial=$idle.InputSerial;Region='';StartMs=0.0;BunnyDueMs=-1.0}
    }
    $state=$script:MioSynchronizedCrtState
    $oldPhase=$script:UiSparseCrtPhase; $oldRegion=$script:UiSparseCrtRegion
    if ($Cancel -or $state.InputSerial -ne $idle.InputSerial) {
        $state.InputSerial=$idle.InputSerial; $state.GestureSerial=$idle.GestureSerial
        $state.Region=''; $state.BunnyDueMs=-1.0
        $script:UiSparseCrtIntroPending=$false
        $script:UiSparseCrtPhase=-1; $script:UiSparseCrtRegion=''
        return ($oldPhase -ge 0)
    }
    if ($state.GestureSerial -ne $idle.GestureSerial) {
        # The gesture scheduler is authoritative, including starts delayed by
        # sleep or work. Internal idle frames never start another sweep.
        $state.GestureSerial=$idle.GestureSerial
        $state.Region='Logo'; $state.StartMs=$ElapsedMs
        $state.BunnyDueMs=$ElapsedMs+$script:MioSparseCrtBunnyDelayMs
        $script:UiSparseCrtIntroPending=$false
    } elseif ($script:UiSparseCrtIntroPending) {
        $script:UiSparseCrtIntroPending=$false
        $state.Region='Bunny'; $state.StartMs=$ElapsedMs
    }
    if ($state.Region) {
        $frames=$script:MioSparseCrtBunnyFrameCount
        if ($state.Region -eq 'Logo') {$frames=$script:MioSparseCrtLogoFrameCount}
        $duration=$frames*1000.0/$script:MioSparseCrtFps
        if ($ElapsedMs-$state.StartMs -ge $duration) {$state.Region=''}
    }
    if (-not $state.Region -and $state.BunnyDueMs -ge 0 -and $ElapsedMs -ge $state.BunnyDueMs) {
        # An expired bunny pass is skipped, never replayed after a long stall.
        if ($ElapsedMs -lt $state.BunnyDueMs+$script:MioSparseCrtBunnyFrameCount*1000.0/$script:MioSparseCrtFps) {
            $state.Region='Bunny'; $state.StartMs=$state.BunnyDueMs
        }
        $state.BunnyDueMs=-1.0
    }
    if ($state.Region -eq 'Logo' -and $script:MioSparseCrtGeometry -and $script:MioSparseCrtGeometry.LogoRow -eq 0) {$state.Region=''}
    $phase=-1
    if ($state.Region) {$phase=[int][Math]::Floor([Math]::Max(0.0,$ElapsedMs-$state.StartMs)*$script:MioSparseCrtFps/1000.0)}
    $script:UiSparseCrtPhase=$phase; $script:UiSparseCrtRegion=$state.Region
    return ($phase -ne $oldPhase -or $state.Region -cne $oldRegion)
}

function Get-MioSweepLevels([int]$Phase) {
    $geometry=$script:MioSparseCrtGeometry
    $regionMode=$script:UiSparseCrtRegion
    $frames=$script:MioSparseCrtBunnyFrameCount; $sweepOffset=2*($geometry.BunnyRow-1)
    if ($regionMode -eq 'Logo') {$frames=$script:MioSparseCrtLogoFrameCount; $sweepOffset=2*($geometry.LogoRow-1)}
    $key=$geometry.Key+'|'+$regionMode+'|'+$frames
    if (-not $script:MioSweepLevels.ContainsKey($key)) {
        if ($script:MioSweepLevels.Count -ge 4) {$script:MioSweepLevels.Clear()}
        $templates=[object[]]::new($frames)
        $baseLevels=@{Logo=[int[]](@(100,84)*5);Bunny=[int[]](@(100,88)*12)}
        $offsets=@{Logo=2*($geometry.LogoRow-1);Bunny=2*($geometry.BunnyRow-1)}
        $gains=@(1.02,0.92,0.99)
        for ($step=0;$step -lt $frames;$step++) {
            # One physical half-cell row per frame in either artwork region.
            # The taller bunny therefore takes longer, at the same speed.
            $center=$sweepOffset+$step
            if ($regionMode -eq 'Logo' -and $geometry.LogoRow -eq 0) {$center=-1000000.0}
            $regions=@{}
            foreach ($region in 'Logo','Bunny') {
                $levels=$baseLevels[$region].Clone()
                # Only three half-cell rows can differ from the base scanlines.
                $first=$center-$offsets[$region]-1
                for ($row=[Math]::Max(0,$first);$row -lt [Math]::Min($levels.Length,$first+3);$row++) {
                    $levels[$row]=[int][Math]::Min(100,[Math]::Round($levels[$row]*$gains[$row-$first]))
                }
                $regions[$region]=$levels
            }
            $templates[$step]=$regions
        }
        $script:MioSweepLevels[$key]=$templates
    }
    return $script:MioSweepLevels[$key][$Phase]
}
function Get-MioFrame([string]$Mood,[int]$Tick,[string]$PoseOverride) {
    # Refined original 22 x 24 bunny, drawn as two pixel rows per terminal cell.
    if (-not $script:MioPixelFrames) {
        $script:MioPixelFrames=@{
            'idle'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWDWWWWWWDWWWO.../...OWWWDWWWWWWDWWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'blink'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWWWWWWWWWWWWO.../...OWWDDDWWWWDDDWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'scanleft'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWDWWWWWWDWWWWO.../...OWWDWWWWWWDWWWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'scanright'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWWDWWWWWWDWWO.../...OWWWWDWWWWWWDWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'work'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWWWWWWWWWWWWO.../...OWWWDWWWWWWDWWWO.../...OWBBDWWDWWWDBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'check'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWDWWWWWWWWWWO.../...OWWWDWWWWWDDDWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'happy'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWDWWWWWWDWWWO.../...OWWDWDWWWWDWDWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'happyturn'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWDWWWWWWDWWWO.../...OWWDWDWWWWDWDWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOWWOOOWWOWOOO../......OSWWSSSWWSWOWWO./......OSSSSSSSSSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'oops'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWDDWWWWDDWWWO.../...OWWWDDWWWWDDWWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWWWWWWWWWWO.../....OWWWWWDWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
            'wait'=('.......OO....OO......./......OWWO..OWWO....../......OWWO..OWWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWO..OPWO....../......OPWOOOOPWO....../......OWWWWWWWWO....../.....OWWWWWWWWWWO...../....OWWWWWWWWWWWWO..../...OWWWWWWWWWWWWWWO.../...OWWWDWWWWWWDWWWO.../...OWBBWWWDWWWWBBWO.../...OWWWWWDWDWWWWWWO.../....OWWWWWWWWWWWWO..../.....OSSSSSSSSSSO...../......OOSSOOOSSOWOOO../......OSWWSSSWWSWOWWO./......OSWWSSSWWSWOWWO./.......OSSSSSSSSOWWWO./......OOOOSSSOOOOOOO../.....OWWWWOSOWWWWO..../......OOOO...OOOO.....' -split '/')
        }
        $script:MioPixelColors=@{O='129;117;158';W='255;246;247';S='235;224;239';P='241;164;194';D='57;50;68';B='238;158;187'}
        Initialize-MioIdleLibrary $script:MioPixelFrames
    }
    $pose='idle'
    switch ($Mood) {
        'idle' {
            # A relaxed menu loop: glance around, wink and briefly lift both
            # paws. Pose timing stays on the shared clock, never on key presses.
            $idleBeat=$Tick%32
            if ($idleBeat -eq 6) {$pose='blink'}
            elseif ($idleBeat -ge 10 -and $idleBeat -le 12) {$pose='scanleft'}
            elseif ($idleBeat -ge 13 -and $idleBeat -le 15) {$pose='scanright'}
            elseif ($idleBeat -ge 19 -and $idleBeat -le 21) {$pose='check'}
            elseif ($idleBeat -ge 24 -and $idleBeat -le 25) {$pose='happyturn'}
            elseif ($idleBeat -ge 22 -and $idleBeat -le 27) {$pose='happy'}
        }
        'scan' {if (($Tick%16) -lt 8) {$pose='scanleft'} else {$pose='scanright'}}
        'work' {if (($Tick%18) -ge 12) {$pose='work'}}
        'check' {$pose='check'}
        'happy' {if (($Tick%12) -lt 6) {$pose='happy'} else {$pose='happyturn'}}
        'oops' {$pose='oops'}
        'wait' {$pose='wait'}
        default {if (($Tick%30) -ge 24) {$pose='work'}}
    }
    if (($Tick%28) -ge 26 -and $Mood -notin 'idle','happy','oops','wait') {$pose='blink'}
    if ($PoseOverride -and $script:MioPixelFrames.ContainsKey($PoseOverride)) {$pose=$PoseOverride}
    $pixels=$script:MioPixelFrames[$pose]
    # Cached row shading adds CRT texture without moving pixels or changing
    # menu, status, or input text.
    $artMode=Get-DisplayArtMode
    $useCrt=($script:DisplayEffect -eq 'CRT' -and $script:UiVT)
    # A logo-only sweep leaves these pixels static; reuse the ordinary pose
    # cache instead of retaining an identical bunny frame for every logo phase.
    $sparseCrt=($useCrt -and $script:UiSparseCrtPhase -ge 0 -and $script:MioSparseCrtGeometry -and $script:UiSparseCrtRegion -eq 'Bunny')
    $cacheKey=$pose+'|'+$artMode+'|'+$useCrt
    $phaseKey=$null
    if ($sparseCrt) {
        $phaseKey=$pose+'|'+$artMode+'|'+$script:UiSparseCrtPhase+'|'+$script:MioSparseCrtGeometry.Key+'|'+$script:UiSparseCrtRegion+'|'+$script:MioSparseCrtLogoFrameCount+'|'+$script:MioSparseCrtBunnyFrameCount
        if ($script:MioSparseCrtFrames.ContainsKey($phaseKey)) {return $script:MioSparseCrtFrames[$phaseKey]}
    } elseif ($script:MioRenderCache.ContainsKey($cacheKey)) {return $script:MioRenderCache[$cacheKey]}
    $pixelColors=$script:MioPixelColors
    if ($artMode -eq 'Gray') {
        # Preserve every pixel and face detail; only the palette changes.
        if (-not $script:MioGrayColors) {
            $script:MioGrayColors=@{}
            foreach ($key in $script:MioPixelColors.Keys) {$script:MioGrayColors[$key]=ConvertTo-DisplayGray $script:MioPixelColors[$key]}
        }
        $pixelColors=$script:MioGrayColors
    }
    $rowLevels=$null
    if ($useCrt) {
        if (-not $script:MioCrtPalettes.ContainsKey($artMode)) {
            $levels=@{}
            for ($level=65;$level -le 100;$level++) {
                $palette=@{}
                foreach ($key in $pixelColors.Keys) {
                    $rgb=$pixelColors[$key].Split(';')
                    $palette[$key]=((@($rgb | ForEach-Object {[int][Math]::Round([int]$_*$level/100.0)})) -join ';')
                }
                $levels[$level]=$palette
            }
            $script:MioCrtPalettes[$artMode]=$levels
        }
        $crtPalettes=$script:MioCrtPalettes[$artMode]
        if ($sparseCrt) {
            $rowLevels=(Get-MioSweepLevels $script:UiSparseCrtPhase).Bunny
        } else {
            # A visible scanline texture costs only the first render of a pose.
            # Sparse gestures reuse it without starting a CRT redraw clock.
            $rowLevels=@(for ($row=0;$row -lt 24;$row++) {if (($row%2) -eq 0) {100} else {88}})
        }
    }
    $result=[System.Collections.Generic.List[string]]::new()
    for ($y=0;$y -lt 24;$y+=2) {
        $topColors=$pixelColors; $bottomColors=$pixelColors
        if ($useCrt) {
            $rowKey=$pose+'|'+$artMode+'|'+$y+'|'+$rowLevels[$y]+'|'+$rowLevels[$y+1]
            if ($script:MioCrtRowCache.ContainsKey($rowKey)) {
                $result.Add($script:MioCrtRowCache[$rowKey]); continue
            }
            $topColors=$crtPalettes[$rowLevels[$y]]
            $bottomColors=$crtPalettes[$rowLevels[$y+1]]
        }
        $line=[Text.StringBuilder]::new()
        for ($x=0;$x -lt 22;$x++) {
            $top=[string]$pixels[$y][$x]; $bottom=[string]$pixels[$y+1][$x]
            if ($top -eq '.' -and $bottom -eq '.') {[void]$line.Append(' '); continue}
            if (-not $script:UiVT) {[void]$line.Append('#'); continue}
            if ($top -eq '.') {
                [void]$line.Append($script:Esc+'[38;2;'+$bottomColors[$bottom]+'m'+[char]0x2584+$script:Esc+'[0m')
            } elseif ($bottom -eq '.') {
                [void]$line.Append($script:Esc+'[38;2;'+$topColors[$top]+'m'+[char]0x2580+$script:Esc+'[0m')
            } else {
                [void]$line.Append($script:Esc+'[38;2;'+$topColors[$top]+';48;2;'+$bottomColors[$bottom]+'m'+[char]0x2580+$script:Esc+'[0m')
            }
        }
        $renderedRow=$line.ToString(); $result.Add($renderedRow)
        if ($useCrt) {
            # Reuse identical quantized CRT rows; bound memory across all poses.
            if ($script:MioCrtRowCache.Count -ge 1024) {
                $script:MioCrtRowCache.Remove($script:MioCrtRowOrder.Dequeue())
            }
            $script:MioCrtRowCache[$rowKey]=$renderedRow
            $script:MioCrtRowOrder.Enqueue($rowKey)
        }
    }
    $rendered=$result.ToArray()
    if ($sparseCrt) {
        # Cache a finite set of pose/phase combinations. Repeated sweep cycles
        # reuse complete rows; unusual gestures cannot grow this indefinitely.
        if ($script:MioSparseCrtFrames.Count -ge 256) {
            $script:MioSparseCrtFrames.Remove($script:MioSparseCrtFrameOrder.Dequeue())
        }
        $script:MioSparseCrtFrames[$phaseKey]=$rendered
        $script:MioSparseCrtFrameOrder.Enqueue($phaseKey)
    } else {$script:MioRenderCache[$cacheKey]=$rendered}
    return $rendered
}
function Get-DisplayMioFrame([string]$Mood,[string]$PoseOverride) {
    if ($script:UiIdlePoseOverride -and $Mood -in 'idle','wait' -and -not $script:UiDemo -and -not $PoseOverride) {
        $PoseOverride=$script:UiIdlePoseOverride
    }
    return (Get-MioFrame $Mood 0 $PoseOverride)
}
function Format-ProgressCells([string]$Cells) {
    if(-not $script:UiAnsi -or -not $Cells.Length){return $Cells}
    $text=[Text.StringBuilder]::new()
    $start=0;$previous=''
    for($i=0;$i -lt $Cells.Length;$i++){
        $rgb='71;78;103'
        if($Cells[$i] -eq '#'){$rgb=$script:Pride[([int][Math]::Floor($i*$script:Pride.Count/$Cells.Length))%$script:Pride.Count]}
        elseif($Cells[$i] -eq '='){$rgb=$script:Trans[($i+5)%5]}
        if($rgb -cne $previous){
            if($i -gt $start){[void]$text.Append((Color-Text $Cells.Substring($start,$i-$start) $previous))}
            $start=$i
            $previous=$rgb
        }
    }
    [void]$text.Append((Color-Text $Cells.Substring($start) $previous))
    return $text.ToString()
}
function Get-ProgressDisplayPercent([double]$Percent) {
    # Rounding the label must not make an incomplete stage look finished.
    if ($Percent -gt 99 -and $Percent -lt 100) {return 99.0}
    return $Percent
}
function Get-ProgressBar([double]$Percent,[int]$Width,[int]$Tick) {
    if ($Percent -ge 0) {
        $filled=[int][Math]::Floor($Width*[Math]::Min(100.0,$Percent)/100)
        $cells=('#'*$filled)+('.'*($Width-$filled))
    } else {
        $spot=$Tick%($Width+4)-4
        $cells=''
        for ($i=0;$i -lt $Width;$i++) {
            if ($i -ge $spot -and $i -lt $spot+4) {$cells+='='}
            else {$cells+='.'}
        }
    }
    return ('['+(Format-ProgressCells $cells)+']')
}
function Get-TerminalFrame([string[]]$Lines) {
    # Keep one blank row above every screen and one spare row below it.
    # A compact banner preserves both margins in short windows.
    $available=$script:UiHeight-$Lines.Count-2
    $fullBanner=($available -ge 7 -and $script:UiWidth -ge 72)
    $banner=@('')+@(Get-DisplayBanner $fullBanner)
    $rows=[System.Collections.Generic.List[string]]::new()
    foreach ($row in $banner) {$rows.Add($row)}
    $noticeCount=[Math]::Max(0,[Math]::Min(3,$script:UiHeight-$banner.Count-$Lines.Count-1))
    if ($script:UiDemo -or $script:UiMenuActive) {$noticeCount=0}
    if ($script:UiEventRows) {
        $first=[Math]::Max(0,$script:UiEventRows.Count-$noticeCount)
        for ($i=$first;$i -lt $script:UiEventRows.Count;$i++) {
            $row=$script:UiEventRows[$i]
            $plain=$row -replace '\x1b\[[0-9;]*m',''
            $noticeWidth=[Math]::Max(1,[Math]::Min($script:UiWidth+2,$script:UiColumns-2))
            if ((Get-TextWidth $plain) -gt $noticeWidth) {$row=Color-Text (Fit-Text $plain $noticeWidth) '255;221;144'}
            $rows.Add($row)
        }
    }
    foreach ($row in $Lines) {$rows.Add($row)}
    return [pscustomobject]@{Lines=$rows.ToArray(); BannerRows=$banner.Count;LogoRow=$(if ($fullBanner) {2} else {0})}
}
function Flush-DisplayEvents {
    if ($script:UiPendingEvents) {
        if ($script:UiPendingEvents.Count) {$script:UiIdleMenuCache=$null}
        foreach ($row in $script:UiPendingEvents) {$script:UiEventRows.Add($row)}
        $script:UiPendingEvents.Clear()
        while ($script:UiEventRows.Count -gt 100) {$script:UiEventRows.RemoveAt(0)}
    }
}
function Write-TerminalPanel([string[]]$Lines,[int]$InputColumn=0) {
    $script:UiIdleMenuCache=$null
    Flush-DisplayEvents
    $layout=Get-TerminalFrame $Lines
    $script:UiLastLogoRows=@()
    $script:UiLastLogoRow=$layout.LogoRow
    if ($layout.LogoRow -gt 0) {
        $first=$layout.LogoRow-1
        $script:UiLastLogoRows=@($layout.Lines[$first..($first+4)] | ForEach-Object {$_.Substring(2)})
    }
    $script:UiLastFrameRows=$layout.Lines.Count
    # Anchor the whole frame to the viewport. No trailing newline: even a
    # frame ending at the bottom must never scroll its own banner away.
    $frame=[Text.StringBuilder]::new()
    [void]$frame.Append($script:Esc+'[?25l'+$script:Esc+'[r'+$script:Esc+'[H')
    for ($i=0;$i -lt $layout.Lines.Count;$i++) {
        if ($i -gt 0) {[void]$frame.Append("`r`n")}
        [void]$frame.Append($layout.Lines[$i]+$script:Esc+'[K')
    }
    [void]$frame.Append($script:Esc+'[J')
    $script:UiBannerRows=$layout.BannerRows; $script:UiPinned=$true
    [void]$frame.Append($script:Esc+'['+($layout.BannerRows+1)+';'+$script:UiHeight+'r')
    $script:UiRows=$Lines.Count
    $cursorRow=[Math]::Min($script:UiHeight,$layout.Lines.Count+1); $cursorColumn=1
    if ($InputColumn -gt 0) {
        $cursorRow=$layout.Lines.Count; $cursorColumn=$InputColumn
    }
    [void]$frame.Append($script:Esc+'['+$cursorRow+';'+$cursorColumn+'H')
    # The input field paints its own timed caret. Keeping the native cursor
    # hidden avoids every animation frame restarting the terminal's blink.
    [Console]::Write($frame.ToString())
}

function Get-MenuRows([string[]]$Lines,[int]$Width,[ref]$DefaultRows,[bool[]]$SourceDefaults,[switch]$NoPathBreaks,[switch]$LiteralRows,[ref]$SourceRowCounts,[int]$MaximumRows=[int]::MaxValue) {
    $rows=[System.Collections.Generic.List[string]]::new()
    $defaults=[System.Collections.Generic.List[bool]]::new()
    $rowCounts=$null
    if($SourceRowCounts){$rowCounts=[int[]]::new($Lines.Count)}
    $sourceIndex=0
    foreach ($text in $Lines) {
        $start=$rows.Count
        $line=$text -replace '[\x00-\x1f\x7f-\x9f]',' '
        if (-not $LiteralRows) {$line=$line.TrimStart()}
        $isDefault=($line -match '^(?:\d+|[A-Z])\..*\(default\)')
        if ($null -ne $SourceDefaults -and $sourceIndex -lt $SourceDefaults.Count) {$isDefault=$SourceDefaults[$sourceIndex]}
        # Literal ASCII rows can be sliced directly without copying the unused
        # tail. Unicode rows can skip measurement only if the entire row fits,
        # even allowing two cells for every non-ASCII UTF-16 code unit.
        $direct=$false
        if ($LiteralRows -and $Width -gt 0) {
            $direct=$line -cnotmatch '[^\x00-\x7F]'
            if (-not $direct -and $line.Length -le $Width) {
                $direct=($line.Length+[regex]::Matches($line,'[^\x00-\x7F]').Count -le $Width)
            }
        }
        $offset=0
        while ($rows.Count -lt $MaximumRows) {
            if ($direct) {
                $count=[Math]::Min($Width,$line.Length-$offset)
                $rows.Add($line.Substring($offset,$count))
                $defaults.Add($isDefault)
                $offset+=$count
                if ($offset -ge $line.Length) {break}
                continue
            }
            $prefix=Get-TextPrefix $line $Width
            if ($prefix.Length -eq $line.Length) {
                $rows.Add($line)
                $defaults.Add($isDefault)
                break
            }
            # Literal filenames retain every wrapping space and leading character.
            $cut=$prefix.Length
            if (-not $LiteralRows) {$cut=$prefix.LastIndexOf(' ')}
            if (-not $LiteralRows -and $cut -lt [int]($prefix.Length/2)) {
                # Keep path components intact when a long token crosses the edge.
                $separator=-1
                if (-not $NoPathBreaks) {$separator=[Math]::Max($prefix.LastIndexOf('/'),$prefix.LastIndexOf('\'))}
                if ($separator -ge [int]($prefix.Length/2)) {$cut=$separator+1} else {$cut=$prefix.Length}
            }
            $rows.Add($line.Substring(0,$cut))
            $defaults.Add($isDefault)
            $line=$line.Substring($cut)
            if (-not $LiteralRows) {$line=$line.TrimStart()}
        }
        if($SourceRowCounts){$rowCounts[$sourceIndex]=$rows.Count-$start}
        $sourceIndex++
        if($rows.Count -ge $MaximumRows){break}
    }
    if($SourceRowCounts){$SourceRowCounts.Value=$rowCounts}
    if ($DefaultRows) {$DefaultRows.Value=$defaults.ToArray()}
    return $rows.ToArray()
}

function Get-MenuSpacing([string[]]$Rows,[bool[]]$DefaultRows,[int]$MaximumRows,[switch]$LiteralRows) {
    # Paragraph gaps are optional only when they cost artwork or usable space.
    # Remove the minimum number, starting at the bottom; never alter source rows.
    $remove=[Math]::Max(0,$Rows.Count-$MaximumRows)
    $dropped=New-Object 'Collections.Generic.HashSet[int]'
    for($i=$Rows.Count-1;$i -ge 0 -and $remove -gt 0;$i--) {
        $isGap=[string]::IsNullOrWhiteSpace($Rows[$i])
        if($LiteralRows){$isGap=[string]::IsNullOrEmpty($Rows[$i])}
        if($isGap){[void]$dropped.Add($i);$remove--}
    }
    $kept=New-Object 'Collections.Generic.List[string]'
    $defaults=New-Object 'Collections.Generic.List[bool]'
    for($i=0;$i -lt $Rows.Count;$i++) {
        if($dropped.Contains($i)){continue}
        $kept.Add($Rows[$i]);$defaults.Add(($i -lt $DefaultRows.Count -and $DefaultRows[$i]))
    }
    return [pscustomobject]@{Rows=$kept.ToArray();DefaultRows=$defaults.ToArray()}
}

function Get-MenuControlParts([string[]]$Rows,[bool[]]$DefaultRows,[switch]$LiteralRows) {
    $body=New-Object 'Collections.Generic.List[string]'
    $defaults=New-Object 'Collections.Generic.List[bool]'
    $controls=New-Object 'Collections.Generic.List[string]'
    $controlDefaults=New-Object 'Collections.Generic.List[bool]'
    for($i=0;$i -lt $Rows.Count;$i++) {
        $line=$Rows[$i].Trim()
        $isDefault=($line -match '^(?:\d+|[A-Z])\..*\(default\)')
        if($null -ne $DefaultRows -and $i -lt $DefaultRows.Count){$isDefault=$DefaultRows[$i]}
        # Result rows are data even when a filename resembles a menu legend.
        # Ordinary menus retain their control legends.
        $isControl=-not $LiteralRows -and $line -match '^(?:B\s*/\s*Esc(?:[.:]|\s+Back\b)|Q[.:]\s*(?:Exit|Quit)\b|A(?:\.|\s*/\s*Enter:)\s*Apply\b|Y Overwrite\s*\||A Overwrite all\s*\||Page \d+/\d+\s*\||Enter\s*/\s*B\s*/\s*Esc:|Space:\s*pause\b|N\s*/\s*Right\s*/\s*Enter:|P\s*/\s*Left:|R:\s*restart\b|E:\s*turn the CRT effect\b)'
        if($isControl){$controls.Add($line);$controlDefaults.Add($isDefault)}
        else {$body.Add($Rows[$i]);$defaults.Add($isDefault)}
    }
    if($controls.Count){while($body.Count -and [string]::IsNullOrWhiteSpace($body[$body.Count-1])){$body.RemoveAt($body.Count-1);$defaults.RemoveAt($defaults.Count-1)}}
    return [pscustomobject]@{Rows=$body.ToArray();DefaultRows=$defaults.ToArray();ControlRows=$controls.ToArray();ControlDefaults=$controlDefaults.ToArray()}
}

function Format-RightAlignedText([string]$Text,[int]$Width) {
    $text=(Fit-Text $Text.Trim() $Width).TrimEnd()
    return (' '*[Math]::Max(0,$Width-(Get-TextWidth $text)))+$text
}

function Format-MenuPrompt([string]$Text,[int]$Width,[switch]$HasFooter) {
    if($Text -match '^(?:Enter\s*/\s*B\s*/\s*Esc:|(?:DEMO|PAUSED|RESIZE PAUSED)\s*\||Space (?:pause|resume)\s*\||B/Esc back Q quit)') {
        return Format-RightAlignedText $Text $Width
    }
    if($Text -match '^(?<Detail>.*?)\s*/\s*(?<Controls>(?:B/Esc:|B or Esc:|A: Apply|Enter: Apply).*)$') {
        $detail=$Matches.Detail;$controls=$Matches.Controls
        # The footer already contains these keys. Keep the path/error prompt
        # readable instead of repeating them beside the same input field.
        if($HasFooter){return Fit-Text $detail $Width}
        $gap=$Width-(Get-TextWidth $detail)-(Get-TextWidth $controls)
        if($gap -ge 1){return $detail+(' '*$gap)+$controls}
    }
    return Fit-Text $Text $Width
}

function Get-MioPreviewControlRows([string]$Prompt,[string[]]$ControlRows,[bool[]]$ControlDefaults,[int]$Width) {
    $state=($Prompt -split ' \| ',2)[0]
    $action='Pause';if($state -eq 'PAUSED'){$action='Resume'}
    $effect='On';if($Prompt -match '\[E\] CRT: Off'){$effect='Off'}
    $rows=New-Object 'Collections.Generic.List[object]'
    # A simulated screen can show its own navigation. Label it separately so
    # the playback keys below are the only controls that appear to be live.
    for($i=0;$i -lt $ControlRows.Count;$i++) {
        $isDefault=($i -lt $ControlDefaults.Count -and $ControlDefaults[$i])
        foreach($line in @(Get-MenuRows @('Example: '+$ControlRows[$i].Trim()) $Width)) {
            $rows.Add([pscustomobject]@{Left='';Right=$line;IsDefault=$isDefault;Kind='DemoExample'})
        }
    }
    $transport='[Space] '+$action+'   [P] Previous   [N] Next'
    $utility='[R] Restart   [E] CRT: '+$effect+'   [B/Esc] Back   [Q] Quit'
    if($Width -lt 60) {
        $transport='[Space] '+$action+' [P] Prev [N] Next'
        $utility='[R] Restart [E] CRT [B] Back [Q] Quit'
    }
    if($state -eq 'RESIZE'){$transport='Enlarge window to continue'}
    $rows.Add([pscustomobject]@{Left=$state;Right=$transport;IsDefault=$false;Kind=('Demo'+$state)})
    $rows.Add([pscustomobject]@{Left='';Right=$utility;IsDefault=$false;Kind='DemoKeys'})
    return $rows.ToArray()
}

function Format-MioPreviewKeys([string]$Text) {
    $start=0
    $result=[Text.StringBuilder]::new()
    foreach($key in [regex]::Matches($Text,'\[[^\]]+\]')) {
        [void]$result.Append((Color-Text $Text.Substring($start,$key.Index-$start) '218;224;244'))
        [void]$result.Append((Color-Text $key.Value '107;216;245'))
        $start=$key.Index+$key.Length
    }
    [void]$result.Append((Color-Text $Text.Substring($start) '218;224;244'))
    return $result.ToString()
}

function Get-MenuFooterLayout([string]$Prompt,[string[]]$ControlRows,[bool[]]$ControlDefaults,[int]$Width) {
    if($Prompt -match '^(PLAYING|PAUSED|RESIZE) \| \[Space\] ') {
        return Get-MioPreviewControlRows $Prompt $ControlRows $ControlDefaults $Width
    }
    $controls=New-Object 'Collections.Generic.List[string]'
    $defaults=New-Object 'Collections.Generic.List[bool]'
    for($i=0;$i -lt $ControlRows.Count;$i++) {
        $controls.Add($ControlRows[$i]);$defaults.Add(($i -lt $ControlDefaults.Count -and $ControlDefaults[$i]))
    }
    $left=$Prompt.Trim()
    if($left -match '^(?:Enter\s*/\s*B\s*/\s*Esc:|(?:DEMO|PAUSED|RESIZE PAUSED)\s*\||Space (?:pause|resume)\s*\||B/Esc back Q quit)') {
        $controls.Add($left);$defaults.Add($false);$left=''
    } elseif($left -match '^(?<Detail>.*?)\s*/\s*(?<Controls>(?:B/Esc:|B or Esc:|A: Apply|Enter: Apply).*)$') {
        $left=$Matches.Detail
        if(-not $controls.Count){$controls.Add($Matches.Controls);$defaults.Add($false)}
    }
    $wrappedDefaults=$null
    $wrapped=@(Get-MenuRows $controls.ToArray() $Width ([ref]$wrappedDefaults) $defaults.ToArray())
    $rows=New-Object 'Collections.Generic.List[object]'
    if($left){foreach($line in @(Get-MenuRows @($left) $Width)){$rows.Add([pscustomobject]@{Left=$line;Right='';IsDefault=$false})}}
    for($i=0;$i -lt $wrapped.Count;$i++) {
        $wrapped[$i]=$wrapped[$i].TrimEnd()
        # Share the prompt row only when both complete texts fit with a clear gap.
        if($i -eq 0 -and $rows.Count -eq 1 -and (Get-TextWidth $rows[0].Left)+(Get-TextWidth $wrapped[$i])+2 -le $Width) {
            $rows[0].Right=$wrapped[$i];$rows[0].IsDefault=$wrappedDefaults[$i]
        } else {$rows.Add([pscustomobject]@{Left='';Right=$wrapped[$i];IsDefault=$wrappedDefaults[$i]})}
    }
    if(-not $rows.Count){$rows.Add([pscustomobject]@{Left='';Right='';IsDefault=$false})}
    return $rows.ToArray()
}

function Format-MenuFooterRows([object[]]$Rows,[int]$Width,[string]$PromptColor='249;202;226') {
    foreach($row in $Rows) {
        $gap=[Math]::Max(0,$Width-(Get-TextWidth $row.Left)-(Get-TextWidth $row.Right))
        if($row.PSObject.Properties['Kind']) {
            if($row.Kind -eq 'DemoExample') {
                $rgb='174;181;205';if($row.IsDefault){$rgb='255;221;144'}
                (' '*$gap)+(Color-Text $row.Right $rgb)
            } else {
                $rgb='144;225;173';if($row.Kind -in @('DemoPAUSED','DemoRESIZE')){$rgb='255;221;144'}
                (Color-Text $row.Left $rgb)+(' '*$gap)+(Format-MioPreviewKeys $row.Right)
            }
            continue
        }
        $rgb='107;216;245';if($row.IsDefault){$rgb='255;221;144'}
        (Color-Text $row.Left $PromptColor)+(' '*$gap)+(Color-Text $row.Right $rgb)
    }
}

function Get-PlainMenuRows([string[]]$Rows,[string]$Prompt,[switch]$LiteralRows) {
    $width=[Math]::Max(40,[Math]::Min($script:UiWidth,$script:UiColumns-4))
    $parts=Get-MenuControlParts $Rows -LiteralRows:$LiteralRows
    foreach($line in $parts.Rows){
        $safe=ConvertTo-SafeExternalText $line
        if($LiteralRows){$safe}else{$safe.TrimStart()}
    }
    if($PSBoundParameters.ContainsKey('Prompt')) {
        foreach($row in @(Get-MenuFooterLayout $Prompt $parts.ControlRows $parts.ControlDefaults $width)) {
            $gap=[Math]::Max(0,$width-(Get-TextWidth $row.Left)-(Get-TextWidth $row.Right))
            $row.Left+(' '*$gap)+$row.Right
        }
    } else {foreach($line in @(Get-MenuRows $parts.ControlRows $width)){Format-RightAlignedText $line $width}}
}

function Get-MenuLayout([string[]]$Rows,[switch]$NoInput,[bool[]]$DefaultRows,[string]$Prompt='',[switch]$LiteralRows) {
    # Keep source rows intact so a later wider window can unwrap them again.
    # Reserve top padding, the compact banner, borders, prompt and a spare row.
    $width=[Math]::Max(16,[Math]::Min($script:UiWidth,$script:UiColumns-4))
    $key=('{0}|{1}|{2}|{3}|{4}' -f $width,$script:UiColumns,$script:UiHeight,[bool]$NoInput,[bool]$LiteralRows)
    $key+='|'+($DefaultRows -join ',')+'|'+$Prompt
    $cached=$script:UiMenuLayoutCache
    if ($cached -and [string]::Equals($cached.Key,$key,[StringComparison]::Ordinal) -and $cached.Rows.Count -eq $Rows.Count) {
        $same=$true
        for ($i=0;$i -lt $Rows.Count;$i++) {if (-not [string]::Equals($Rows[$i],$cached.Rows[$i],[StringComparison]::Ordinal)) {$same=$false;break}}
        if ($same) {return $cached.Layout}
    }
    $parts=Get-MenuControlParts $Rows $DefaultRows -LiteralRows:$LiteralRows
    $controlDefaults=$null
    $controls=@(Get-MenuRows $parts.ControlRows $width ([ref]$controlDefaults) $parts.ControlDefaults)
    $footer=@(Get-MenuFooterLayout $Prompt $parts.ControlRows $parts.ControlDefaults $width)
    $overhead=7+$footer.Count;$fullOverhead=13+$footer.Count;if ($NoInput) {$overhead--;$fullOverhead--}
    $result=$null
    if ($width -ge 72) {
        $wrappedDefaults=$null
        $wrapped=@(Get-MenuRows $parts.Rows ($width-28) ([ref]$wrappedDefaults) $parts.DefaultRows -LiteralRows:$LiteralRows)
        $spacing=Get-MenuSpacing $wrapped $wrappedDefaults ([Math]::Max(12,$script:UiHeight-$fullOverhead)) -LiteralRows:$LiteralRows
        $wrapped=$spacing.Rows;$wrappedDefaults=$spacing.DefaultRows
        $body=[Math]::Max(12,$wrapped.Count)
        # Keep the full logo when a footer needs the space normally reserved
        # for Mio. A shorter, full-width body can fit both text and controls.
        $footerNeedsSpace=(($controls.Count -gt 0 -or $footer.Count -gt 1) -and $script:UiHeight -ge 26 -and $script:UiHeight -lt $body+$fullOverhead)
        if ($script:UiHeight -ge $body+$overhead -and -not $footerNeedsSpace) {
            $result=[pscustomobject]@{Rows=$wrapped;DefaultRows=$wrappedDefaults;Width=$width;TextWidth=($width-28);BodyRows=$body;RequiredHeight=($body+$overhead);ShowMio=$true;Fits=$true}
        }
    }
    # Reclaim the mascot column and empty padding before asking for more room.
    if (-not $result) {
        $wrappedDefaults=$null
        $wrapped=@(Get-MenuRows $parts.Rows ($width-4) ([ref]$wrappedDefaults) $parts.DefaultRows -LiteralRows:$LiteralRows)
        $budget=$script:UiHeight-$overhead;if($width -ge 72){$budget=$script:UiHeight-$fullOverhead}
        $spacing=Get-MenuSpacing $wrapped $wrappedDefaults $budget -LiteralRows:$LiteralRows
        $wrapped=$spacing.Rows;$wrappedDefaults=$spacing.DefaultRows
        $required=$wrapped.Count+$overhead
        $result=[pscustomobject]@{Rows=$wrapped;DefaultRows=$wrappedDefaults;Width=$width;TextWidth=($width-4);BodyRows=$wrapped.Count;RequiredHeight=$required;ShowMio=$false;Fits=($script:UiColumns -ge 44 -and $script:UiHeight -ge $required)}
    }
    $result | Add-Member NoteProperty ControlRows $controls
    $result | Add-Member NoteProperty ControlDefaults $controlDefaults
    $result | Add-Member NoteProperty FooterRows $footer
    $script:UiMenuLayoutCache=[pscustomobject]@{Key=$key;Rows=@($Rows);Layout=$result}
    return $result
}

function Draw-MenuPanel([string]$Title,[string[]]$Rows,[string]$Prompt,
                        [string]$InputText,[int]$Caret,[string]$Mood='idle',
                        [switch]$NoInput,[string]$Channel='SRC -> DST / LOCAL DISK LINK',[bool[]]$DefaultRows,
                        [string]$PromptColor='249;202;226',[switch]$LiteralRows) {
    $menuLayout=Get-MenuLayout $Rows -NoInput:$NoInput -DefaultRows $DefaultRows -Prompt $Prompt -LiteralRows:$LiteralRows
    if (-not $menuLayout.Fits) {
        Draw-ResizePanel $Title $Prompt $InputText $Caret $menuLayout.RequiredHeight 44
        return
    }
    $Rows=$menuLayout.Rows
    $w=$menuLayout.Width; $left=$menuLayout.TextWidth
    $bodyRows=$menuLayout.BodyRows; $controlRows=@($menuLayout.ControlRows);$borderHeight=$bodyRows+3
    Flush-DisplayEvents
    $geometryKey=('{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}|{8}' -f $w,$script:UiColumns,$script:UiHeight,$bodyRows,$script:UiMenuActive,$script:UiDemo,$script:UiEventRows.Count,[bool]$NoInput,$menuLayout.FooterRows.Count)
    if ($menuLayout.ShowMio -and $geometryKey -cne $script:MioSparseCrtGeometryKey) {
        $panelRows=$bodyRows+$menuLayout.FooterRows.Count+4;if ($NoInput) {$panelRows--}
        $placeholder=New-Object 'string[]' $panelRows
        $layout=Get-TerminalFrame $placeholder
        $bunnyRow=$layout.Lines.Count-$placeholder.Count+3
        $logoRow=$layout.LogoRow
        $script:MioSparseCrtGeometry=@{Key=($logoRow.ToString()+'|'+$bunnyRow);LogoRow=$logoRow;BunnyRow=$bunnyRow}
        $script:MioSparseCrtGeometryKey=$geometryKey
    }
    $mio=@();if ($menuLayout.ShowMio) {$mio=@(Get-DisplayMioFrame $Mood)}
    # A sparse gesture changes only Mio. Preserve the rest of the terminal,
    # including its steady input caret, and avoid rebuilding every border.
    $patchable=($menuLayout.ShowMio -and $script:UiVT -and -not $script:UiDemo -and -not $NoInput -and
        ($script:UiIdlePoseOverride -or $script:UiSparseCrtPhase -ge 0 -or $script:UiIdleMenuCache.SparseCrt) -and $mio.Count -eq 12 -and
        (-not $script:UiPendingEvents -or $script:UiPendingEvents.Count -eq 0))
    $rowsKey=([bool]$LiteralRows).ToString()+'|'+($Rows -join [char]0)+'|'+($menuLayout.DefaultRows -join ',')+'|'+($controlRows -join [char]0)+'|'+($menuLayout.ControlDefaults -join ',')
    $cached=$script:UiIdleMenuCache
    if ($patchable -and $cached -and $script:UiPinned -and
        $cached.Width -eq $w -and $cached.Height -eq $script:UiHeight -and
        $cached.Columns -eq $script:UiColumns -and $cached.BannerRows -eq $script:UiBannerRows -and
        $cached.PanelRows -eq $script:UiRows -and $cached.FrameRows -eq $script:UiLastFrameRows -and
        [string]::Equals($cached.Title,$Title,[StringComparison]::Ordinal) -and
        [string]::Equals($cached.RowsKey,$rowsKey,[StringComparison]::Ordinal) -and
        [string]::Equals($cached.Prompt,$Prompt,[StringComparison]::Ordinal) -and
        $cached.PromptColor -ceq $PromptColor -and
        [string]::Equals($cached.InputText,$InputText,[StringComparison]::Ordinal) -and $cached.Caret -eq $Caret -and $cached.Mood -ceq $Mood -and
        $cached.Ansi -eq $script:UiAnsi -and $cached.VT -eq $script:UiVT -and $cached.Version -ceq $script:AppVersion -and
        $cached.Effect -ceq $script:DisplayEffect -and $cached.MenuActive -eq $script:UiMenuActive -and
        $cached.EventCount -eq $script:UiEventRows.Count) {
        $patch=[Text.StringBuilder]::new()
        $logo=@()
        if ($cached.LogoRow -gt 0) {
            $logo=@(Get-OptiLogoRows)
            for ($i=0;$i -lt $logo.Count;$i++) {
                if ($logo[$i] -cne $cached.Logo[$i]) {[void]$patch.Append($script:Esc+'['+($cached.LogoRow+$i)+';3H'+$logo[$i])}
            }
        }
        for ($i=0;$i -lt $mio.Count;$i++) {
            if ($mio[$i] -cne $cached.Mio[$i]) {
                [void]$patch.Append($script:Esc+'['+($cached.BunnyRow+$i)+';'+($w-20)+'H'+$mio[$i])
            }
        }
        if ($patch.Length -gt 0) {
            [void]$patch.Append($script:Esc+'[0m'+$script:Esc+'['+$cached.FrameRows+';'+$cached.InputColumn+'H')
            [Console]::Write($patch.ToString())
        }
        $cached.Mio=$mio
        if ($logo.Count) {$cached.Logo=$logo}
        if ($script:UiSparseCrtPhase -ge 0) {$cached.SparseCrt=$true}
        return
    }
    $border=Get-BorderStyle $w $borderHeight
    $lines=[System.Collections.Generic.List[string]]::new()
    $heading=Fit-Text ('-- OptiMiyoo v'+$script:AppVersion+' / '+$Title+' ') ($w-2)
    $lines.Add('  '+(Format-BorderText ('+'+$heading.TrimEnd().PadRight($w-2,'-')+'+') 0 0 $border))
    if ($script:UiDemo) {
        $channel=('DEMO scene {0}/{1} / SIMULATION' -f $script:UiDemoScene,$script:UiDemoCount)
        if ($script:UiDemoPageCount -gt 1) {
            $channel=('DEMO scene {0}/{1} / page {2}/{3}' -f $script:UiDemoScene,$script:UiDemoCount,$script:UiDemoPage,$script:UiDemoPageCount)
        }
    }
    $mioStatus='    MIO // READY';if ($Mood -in 'work','scan','check') {$mioStatus='   MIO // WORKING'}
    $channelRight=' '
    if ($menuLayout.ShowMio) {$channelRight=(Color-Text ' | ' '91;104;151')+(Color-Text (Fit-Text $mioStatus 22) '249;172;204')}
    $lines.Add('  '+(Format-BorderText '|' 0 1 $border)+' '+(Color-Text (Fit-Text $channel $left) '107;216;245')+$channelRight+(Format-BorderText '|' ($w-1) 1 $border))
    # Match complete menu warnings, including explanations split across rows.
    $warnings=@()
    if ($script:UiAnsi -and -not $LiteralRows) {
        $warningPatterns=@(
            '\[[^\[\]]*(?:unsupported|unverified|not\s+installed|unpack)[^\[\]]*\]',
            '^[^\r\n]*\bcannot\s+(?:follow\s+playlist\s+links\s+inside\s+ZIPs|load\s+(?:playlists|ZIPs(?:\s+through\s+RetroArch)?))\.',
            '^Choose\s+Folders\s+or\s+Loose\s+files\s+for\s+playlists\.',
            '^ZIP\s+games\s+are\s+not\s+supported\s+in\s+the\s+default\s+Onion\s+setup\.',
            '(?<UnverifiedHint>^Playlists\s+pointing\s+inside\s+ZIPs\s+are\s+unverified\s+for\s+[^.]+\.|^Onion''s\s+docs\s+do\s+not\s+list\s+ZIP\s+games\s+for\s+this\s+default\s+core\.)'
        )
        $warnings=@([regex]::Matches(($Rows -join "`n"),'(?im)(?:'+($warningPatterns -join '|')+')'))
    }
    $rowOffset=0
    for ($i=0;$i -lt $bodyRows;$i++) {
        $text=''; if ($i -lt $Rows.Count) {$text=$Rows[$i]}
        $right=' '*22; if ($i -lt $mio.Count) {$right=$mio[$i]}
        $warningRow=$false; $unverifiedRow=$false
        foreach ($warning in $warnings) {
            if ($warning.Index -lt $rowOffset+$text.Length -and $warning.Index+$warning.Length -gt $rowOffset) {
                if (($warning.Groups['UnverifiedHint'].Success -or $warning.Value -match '(?i)unverified') -and $warning.Value -notmatch '(?i)unsupported|not\s+installed|unpack') {$unverifiedRow=$true}
                else {$warningRow=$true}
            }
        }
        $rgb='218;224;244'
        if (-not $LiteralRows) {
            if ($i -lt $menuLayout.DefaultRows.Count -and $menuLayout.DefaultRows[$i]) {$rgb='255;221;144'}
            elseif ($warningRow) {$rgb='255;96;96'}
            elseif ($unverifiedRow) {$rgb='255;190;96'}
            elseif ($text -match '^[A-Z]\.\s') {$rgb='107;216;245'}
        }
        $rightColumn=' '
        if ($menuLayout.ShowMio) {$rightColumn=(Color-Text ' | ' '91;104;151')+$right}
        $fitted=Fit-Text $text $left
        $progress=if (-not $LiteralRows) {[regex]::Match($fitted,'^(?<label>(?:Stage |Total )?)\[(?<cells>[#.=]+)\](?<suffix> +(\d+%|working) *)$')}
        if ($progress -and $progress.Success) {
            $content=(Color-Text ($progress.Groups['label'].Value+'[') $rgb)+(Format-ProgressCells $progress.Groups['cells'].Value)+(Color-Text (']'+$progress.Groups['suffix'].Value) $rgb)
        } else {$content=Color-Text $fitted $rgb}
        $lines.Add('  '+(Format-BorderText '|' 0 ($i+2) $border)+' '+$content+$rightColumn+(Format-BorderText '|' ($w-1) ($i+2) $border))
        $rowOffset+=$text.Length+1
    }
    $lines.Add('  '+(Format-BorderText ('+'+('-'*($w-2))+'+') 0 ($borderHeight-1) $border $true))
    foreach($line in @(Format-MenuFooterRows $menuLayout.FooterRows $w $PromptColor)){$lines.Add('  '+$line)}
    if ($NoInput) {Write-TerminalPanel $lines.ToArray();return}
    $fieldWidth=$w-8
    $inputView=Get-InputViewport $InputText $Caret $fieldWidth
    if ($script:UiDemo) {$lines.Add('  '+(Get-MioPreviewTourBar $w))}
    else {$lines.Add('  '+(Color-Text 'INPUT > ' '107;216;245')+(Format-InputField $inputView $fieldWidth))}
    Write-TerminalPanel $lines.ToArray() (11+$inputView.Caret)
    if ($patchable) {
        $script:UiIdleMenuCache=[pscustomobject]@{
            Width=$w;Height=$script:UiHeight;Columns=$script:UiColumns;BannerRows=$script:UiBannerRows
            PanelRows=$script:UiRows;FrameRows=$script:UiLastFrameRows;Title=$Title;RowsKey=$rowsKey;Prompt=$Prompt
            PromptColor=$PromptColor
            InputText=$InputText;Caret=$Caret;Mood=$Mood;Ansi=$script:UiAnsi;VT=$script:UiVT;Version=$script:AppVersion
            Effect=$script:DisplayEffect;MenuActive=$script:UiMenuActive;EventCount=$script:UiEventRows.Count
            Mio=$mio;SparseCrt=($script:UiSparseCrtPhase -ge 0);Logo=$script:UiLastLogoRows
            LogoRow=$script:UiLastLogoRow
            InputColumn=(11+$inputView.Caret);BunnyRow=($script:UiLastFrameRows-$lines.Count+3)
        }
    }
}

function Get-ProgressTextRows([string]$Text,[int]$Width,[int]$Count) {
    # A path or tool message must not add terminal controls or new panel rows.
    $safe=$Text -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' '
    # Fixed-height fields retain dense wrapping rather than spending a row on a path prefix.
    # One extra row distinguishes an exact fit from text that needs an ellipsis.
    $rows=@(Get-MenuRows @($safe) $Width -NoPathBreaks -MaximumRows ($Count+1))
    if ($rows.Count -gt $Count) {
        $rows=@($rows[0..($Count-1)])
        $rows[$Count-1]=(Get-TextPrefix $rows[$Count-1] ($Width-3)).TrimEnd()+'...'
    }
    while ($rows.Count -lt $Count) {$rows+=@('')}
    return $rows
}

function Get-OnionProgressRows([string]$Stage,[string]$Detail='',
                               [long]$Completed=0,[long]$Total=-1,[string]$Unit='systems',
                               [int]$Width=68,[switch]$Compact) {
    $Stage=$Stage -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' '
    $Unit=$Unit -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' '
    $Unit=(Fit-Text $Unit 20).TrimEnd()
    $Completed=[Math]::Max(0,$Completed)
    if ($Total -ge 0) {$Completed=[Math]::Min($Completed,$Total)}
    $count='Working...';$bar='';$basis=('Current step: '+$Stage)
    $next=switch ($Stage) {
        'Preparing SD setup' {'Next: Read SD configuration files'}
        'Reading config files' {'Next: Review file-type settings'}
        'Preparing selected changes' {'Next: Check selected changes'}
        'Checking selected changes' {'Next: Back up and save changes'}
        'Saving config changes' {'Next: Review setup results'}
        'SD setup finished' {'Next: Review setup results'}
        default {''}
    }
    if ($Total -ge 0) {
        $count=('{0} / {1} {2} complete' -f $Completed,$Total,$Unit)
        $percent=100.0;if ($Total -gt 0) {$percent=100.0*$Completed/$Total}
        $filled=[int][Math]::Floor(28*$percent/100)
        $bar='['+('#'*$filled)+('.'*(28-$filled))+('] {0:N0}%' -f (Get-ProgressDisplayPercent $percent))
    }
    $detailRows=@(Get-ProgressTextRows $Detail $Width 4)
    # Do not force four blank detail rows when the reported message is short.
    while ($detailRows.Count -gt 1 -and -not $detailRows[-1]) {$detailRows=@($detailRows[0..($detailRows.Count-2)])}
    $stageRows=@(Get-ProgressTextRows $Stage $Width 2)
    if (-not $stageRows[1]) {$stageRows=@($stageRows[0])}
    $rows=$stageRows+@('')+$detailRows+@('',$count,$bar)
    if (-not $Compact) {$rows+=@($basis);if ($next) {$rows+=@($next)}}
    $rows+=@('','Games and emulator cores stay unchanged.')
    return @(Get-MenuRows $rows $Width)
}

function Show-OnionProgress([string]$Stage,[string]$Detail='',
                            [long]$Completed=0,[long]$Total=-1,[string]$Unit='systems',[switch]$Force) {
    # Refresh only when work reports progress; no background animation loop.
    $Stage=$Stage -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' '
    $Detail=$Detail -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' '
    $Unit=$Unit -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' '
    $Completed=[Math]::Max(0,$Completed)
    if ($Total -ge 0) {$Completed=[Math]::Min($Completed,$Total)}
    $changed=($Stage -cne $script:UiOnionProgressStage)
    $finished=($Total -ge 0 -and $Completed -eq $Total)
    if (-not $Force -and -not $changed -and -not ($finished -and -not $script:UiOnionProgressFinished) -and $script:UiPreparationWatch.ElapsedMilliseconds -lt 150) {return}
    $script:UiOnionProgressStage=$Stage;$script:UiOnionProgressFinished=$finished
    $script:UiPreparationWatch.Restart()
    if (-not $script:UiVT) {
        $count='Working...'
        if ($Total -ge 0) {$count=('{0} / {1} {2} complete' -f $Completed,$Total,$Unit)}
        Write-Host ($Stage+' / '+$count+' / '+$Detail)
        return
    }
    [void](Update-DisplaySize)
    $width=[Math]::Max(12,$script:UiWidth-28)
    if ($script:UiWidth -lt 72) {$width=[Math]::Max(12,$script:UiWidth-4)}
    $rows=@(Get-OnionProgressRows $Stage $Detail $Completed $Total $Unit $width -Compact:($script:UiHeight -lt 35))
    if (-not (Get-MenuLayout $rows -NoInput -Prompt 'Please wait...').ShowMio) {
        $width=[Math]::Max(12,$script:UiWidth-4)
        $rows=@(Get-OnionProgressRows $Stage $Detail $Completed $Total $Unit $width -Compact:($script:UiHeight -lt 35))
    }
    Draw-MenuPanel -Title 'Onion SD setup / progress' -Rows $rows -Prompt 'Please wait...' -Caret -1 -Mood 'scan' -NoInput -Channel 'ONION SD SETUP'
}

function Draw-ResizePanel([string]$Title,[string]$Detail,[string]$InputText='',
                          [int]$Caret=-1,[int]$RequiredHeight=20,[int]$RequiredWidth=76) {
    if ($script:UiDemo) {$script:UiDemoNeedsSpace=$true}
    if ($script:UiColumns -lt 20 -or $script:UiHeight -lt 7) {return}
    $width=[Math]::Min(92,$script:UiColumns-4)
    $lines=[System.Collections.Generic.List[string]]::new()
    $lines.Add('  '+(Fit-Text ('OptiMiyoo / '+$Title) $width))
    $lines.Add('  '+(Fit-Text ('Enlarge window: '+$RequiredHeight+' rows, '+$RequiredWidth+'+ columns.') $width))
    if($script:UiDemo) {
        # An undersized viewport pauses the tour automatically. Keep the way
        # back visible even when there is no room for the full playback strip.
        if($width -ge 40 -and $script:UiHeight -ge 9) {
            foreach($row in @(Format-MenuFooterRows @(Get-MenuFooterLayout (Get-MioPreviewControls $true $true) @() @() $width) $width)) {
                $lines.Add('  '+$row)
            }
        } else {
            foreach($row in @('[B/Esc] Back','[Q] Quit')) {$lines.Add('  '+(Format-MioPreviewKeys (Format-RightAlignedText $row $width)))}
        }
        Write-TerminalPanel $lines.ToArray()
        return
    }
    $lines.Add('  '+(Format-MenuPrompt $Detail $width))
    if ($Caret -ge 0) {
        $fieldWidth=$width-8; $inputView=Get-InputViewport $InputText $Caret $fieldWidth
        $lines.Add('  INPUT > '+(Format-InputField $inputView $fieldWidth (-not $script:UiDemo)))
        Write-TerminalPanel $lines.ToArray() (11+$inputView.Caret)
    } else {
        $message='Processing continues.'
        if ($script:UiDemo) {$message='DEMO / no files are accessed'}
        $lines.Add('  '+(Fit-Text $message $width))
        Write-TerminalPanel $lines.ToArray()
    }
}

function Read-PlainMenuInput([string]$Prompt,[switch]$PromptShown) {
    $width=[Math]::Max(40,[Math]::Min($script:UiWidth,$script:UiColumns-4))
    if($PromptShown){Write-Host '  INPUT > ' -NoNewline}
    else {Write-Host ((Format-MenuPrompt $Prompt $width).TrimEnd()+': ') -NoNewline}
    if ([Console]::IsInputRedirected) {
        $line=[Console]::ReadLine()
        [Console]::WriteLine()
        if ($null -eq $line) {return 'Q'}
        if ([string]::Equals($line,([string][char]27),[StringComparison]::Ordinal)) {return 'B'}
        return $line.Trim()
    }
    # Choice menus still submit letters with Enter. Escape must also work when
    # ANSI rendering is unavailable, where Read-Host cannot report that key.
    $text=''
    while ($true) {
        $key=[Console]::ReadKey($true)
        if ($key.Key -eq [ConsoleKey]::Escape) {[Console]::WriteLine();return 'B'}
        if ($key.Key -eq [ConsoleKey]::Enter) {[Console]::WriteLine();return $text.Trim()}
        if ($key.Key -eq [ConsoleKey]::Backspace -and $text.Length) {
            $previous=Get-InputCaretOffset $text $text.Length -1
            $width=Get-TextElementWidth $text.Substring($previous)
            $text=$text.Substring(0,$previous)
            [Console]::Write(("`b"*$width)+(' '*$width)+("`b"*$width))
        } elseif (-not [char]::IsControl($key.KeyChar) -and $text.Length -lt 4096) {
            $text+=[string]$key.KeyChar;[Console]::Write($key.KeyChar)
        }
    }
}

function Read-DisplayInput([string]$Prompt,[string]$Title='Selection',
                           [string[]]$Lines=@(),[string]$Mood='idle') {
    $Prompt=ConvertTo-SafeExternalText $Prompt
    [void](Update-DisplaySize)
    $layout=Get-MenuLayout $Lines -Prompt $Prompt
    $canDraw=$script:UiPanel
    try {
        # An undersized interactive window gets the resize panel and can
        # recover in this input loop as soon as it is enlarged.
        $canDraw=$script:UiVT
        if ($canDraw) {$null=[Console]::KeyAvailable}
    } catch {$canDraw=$false}
    if (-not $canDraw) {
        Clear-DisplayPanel
        foreach ($line in @(Get-PlainMenuRows $Lines -Prompt $Prompt)) {Write-Host ('  '+$line)}
        if ($script:UiInteractive) {try {[Console]::CursorVisible=$true} catch {}}
        return Read-PlainMenuInput $Prompt -PromptShown
    }
    $text=''; $caret=0; $dirty=$true
    $idleWatch=[Diagnostics.Stopwatch]::StartNew()
    $sparseIdle=(-not $NoAnimation -and $Mood -eq 'idle' -and -not $script:UiDemo)
    $script:UiIdlePoseOverride=$null
    Reset-MioSparseCrt
    if ($sparseIdle) {Reset-MioIdleInput}
    try {
        while ($true) {
            if (Update-DisplaySize -Throttled) {
                $layout=Get-MenuLayout $Lines -Prompt $Prompt
                $dirty=$true
            }
            $bunnyVisible=($layout.Fits -and $layout.ShowMio)
            if ($sparseIdle) {
                $idlePose=Get-MioIdlePose $idleWatch.Elapsed.TotalMilliseconds ($text.Length -gt 0 -or -not $bunnyVisible)
                if ($idlePose -cne $script:UiIdlePoseOverride) {
                    $script:UiIdlePoseOverride=$idlePose
                    $dirty=$true
                }
            }
            if (Update-MioSparseCrt $script:UiEffectClock.Elapsed.TotalMilliseconds ($text.Length -gt 0) $bunnyVisible) {$dirty=$true}
            if ($dirty) {
                Draw-MenuPanel $Title $Lines $Prompt $text $caret $Mood
                $dirty=$false
            }
            if ([Console]::KeyAvailable) {
                $key=[Console]::ReadKey($true)
                if ($sparseIdle) {
                    $idleWatch.Restart(); Reset-MioIdleInput
                    $script:UiIdlePoseOverride='idle'
                }
                if ($key.Key -eq [ConsoleKey]::Escape) {return 'B'}
                if ($key.Key -eq [ConsoleKey]::Enter -and (Update-DisplaySize)) {
                    $layout=Get-MenuLayout $Lines -Prompt $Prompt;$dirty=$true;continue
                }
                # Never accept an unseen default or confirmation on a tiny screen.
                if (-not $layout.Fits) {
                    if ($key.Key -eq [ConsoleKey]::Q) {return 'Q'}
                    if ($key.Key -eq [ConsoleKey]::B) {return 'B'}
                    continue
                }
                if ($key.Key -eq [ConsoleKey]::Enter) {return $text.Trim()}
                if ($key.Key -eq [ConsoleKey]::Backspace -and $caret -gt 0) {$previous=Get-InputCaretOffset $text $caret -1;$next=Get-InputCaretOffset $text $previous 1;$text=$text.Remove($previous,$next-$previous);$caret=$previous}
                elseif ($key.Key -eq [ConsoleKey]::Delete -and $caret -lt $text.Length) {$next=Get-InputCaretOffset $text $caret 1;$previous=Get-InputCaretOffset $text $next -1;$text=$text.Remove($previous,$next-$previous);$caret=$previous}
                elseif ($key.Key -eq [ConsoleKey]::LeftArrow) {$caret=Get-InputCaretOffset $text $caret -1}
                elseif ($key.Key -eq [ConsoleKey]::RightArrow) {$caret=Get-InputCaretOffset $text $caret 1}
                elseif ($key.Key -eq [ConsoleKey]::Home) {$caret=0}
                elseif ($key.Key -eq [ConsoleKey]::End) {$caret=$text.Length}
                elseif ($key.Key -eq [ConsoleKey]::U -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {$text='';$caret=0}
                elseif (-not [char]::IsControl($key.KeyChar) -and $text.Length -lt 4096) {$text=$text.Insert($caret,[string]$key.KeyChar);$caret++}
                $dirty=$true
            } else {
                Wait-DisplayFrame 30
            }
        }
    } finally {$script:UiIdlePoseOverride=$null; Reset-MioSparseCrt; $idleWatch.Stop(); Clear-DisplayPanel}
}

function Show-ConversionStart([string]$System) {
    $script:UiSystem=$System; $script:UiGame='Preparing the input batch'
    $script:UiProcessingStartSeconds=0.0
    Show-PreparationProgress 'Scanning SRC' 'Reading source files and preparing the queue.' 0 -1 'files' -Force
}

function Show-PreparationProgress([string]$Stage,[string]$Detail,[long]$Completed=0,[long]$Total=-1,[string]$Unit='items',[switch]$Force) {
    # A discovered-file count is not a percentage until the total is known.
    # Refresh at most ~7 times/second, except stage boundaries and completion.
    $changed=(-not $script:UiPreparing -or $script:UiLastStage -ne $Stage)
    $finished=($Total -ge 0 -and $Completed -ge $Total)
    $wasFinished=(-not $changed -and $script:UiPreparing -and $script:UiPreparationTotal -eq $Total -and $script:UiPreparationCompleted -ge $Total)
    if (-not $Force -and -not $changed -and -not ($finished -and -not $wasFinished) -and $script:UiPreparationWatch.ElapsedMilliseconds -lt 150) {return}
    $script:UiPreparationWatch.Restart()
    $script:UiPreparing=$true; $script:UiPreparationCompleted=[Math]::Max(0,$Completed)
    $script:UiPreparationTotal=$Total; $script:UiPreparationUnit=$Unit
    $script:UiGame='Preparing the input batch'; $script:UiStage=$Stage; $script:UiDetail=$Detail
    $script:UiPercent=-1
    if ($Total -ge 0) {
        $script:UiPercent=100
        if ($Total -gt 0) {$script:UiPercent=[Math]::Max(0.0,[Math]::Min(100.0,100.0*$Completed/$Total))}
    }
    $script:UiMood='scan'; $script:UiSay='Preparing the queue before processing begins.'
    if ($Stage -match 'Check|Verif|Hash') {$script:UiMood='check'; $script:UiSay='Checking game groups, source files and output paths.'}
    $status=('{0:N0} {1} found' -f $Completed,$Unit)
    if ($Total -ge 0) {$status=('{0:N0} / {1:N0} {2} checked' -f $Completed,$Total,$Unit)}
    if ($changed) {$script:UiLastStage=$Stage; Write-Event 'STAGE' ($Stage+' / '+$status+' / '+$Detail)}
    if (-not $script:UiVT -and $script:UiInteractive) {
        Write-Progress -Id 2 -Activity $Stage -Status ($status+' / '+$Detail) -PercentComplete ([int](Get-ProgressDisplayPercent $script:UiPercent))
    }
    if (-not $script:UiVT -and $finished -and -not $wasFinished) {Write-Log ('PREPARED: '+$Stage+' / '+$status)}
    Draw-DisplayPanel -Force:($Force -or $changed -or ($finished -and -not $wasFinished))
}
function Complete-PreparationProgress {
    if ($script:UiPreparing) {
        $script:UiPreparing=$false
        if ($script:Clock) {$script:UiProcessingStartSeconds=$script:Clock.Elapsed.TotalSeconds}
        if ($script:UiInteractive -and -not $script:UiVT) {Write-Progress -Id 2 -Activity 'Preparing batch' -Completed}
    }
}

# A result can trigger a redraw before the worker releases its files and
# advances Processed. Keep the current set number until cleanup finishes.
function Set-GameOutcomeDisplay([ValidateSet('Ready','Skipped','Failed')][string]$Outcome,[string]$Detail,[switch]$Playlist) {
    $script:UiSetOutcome=$Outcome
    $script:UiDetail=$Detail
    $script:UiPercent=0
    switch ($Outcome) {
        'Ready' {
            $script:UiMood='happy'; $script:UiPercent=100
            $script:UiStage='Game prepared'; $script:UiSay='Game prepared for final verification.'
            if ($Playlist) {
                $script:UiStage='Playlist prepared'
                $script:UiSay='Playlist and game files prepared for final verification.'
            }
        }
        'Skipped' {
            $script:UiMood='wait'; $script:UiStage='Game skipped'
            $script:UiSay='Original files kept.'
        }
        'Failed' {
            $script:UiMood='oops'; $script:UiStage='Preparation failed'
            $script:UiSay='Processing failed. Source files are preserved.'
        }
    }
}

function Draw-DisplayPanel([switch]$Force) {
    if (-not $script:UiVT) {return}
    if (Update-DisplaySize) {$Force=$true}
    if (-not $Force -and $script:UiWatch.ElapsedMilliseconds -lt 95) {return}
    $script:UiWatch.Restart()
    if ($script:UiColumns -lt 44) {
        Draw-ResizePanel $script:UiStage $script:UiDetail -RequiredWidth 44
        return
    }
    $w=$script:UiWidth; $left=$w-28; $inner=$w-4
    $compact=(-not $script:UiPanel -or (-not $script:UiDemo -and $script:UiHeight -lt 21))
    if ($compact) {$left=$inner}
    $expanded=(-not $compact -and $script:UiHeight -ge 35)
    $mio=@(Get-DisplayMioFrame $script:UiMood $script:UiPoseOverride)
    $count=[Math]::Min($script:Total,$script:Processed+1)
    $completed=$script:Processed
    if ($script:UiSetOutcome) {$completed=$count}
    $elapsed=0.0; $clock='00:00:00'
    if ($script:Clock) {$elapsed=$script:Clock.Elapsed.TotalSeconds; $clock=Format-Duration $elapsed}
    $pct='working'; if ($script:UiPercent -ge 0) {$pct=('{0,3:N0}%' -f (Get-ProgressDisplayPercent $script:UiPercent))}
    if ($script:UiSetOutcome -in 'Skipped','Failed') {$pct='  --'}
    $barPrefix=''; if ($script:UiDemo -or $expanded) {$barPrefix='Stage '}
    $barWidth=$left-13-$barPrefix.Length
    $barTick=$script:UiTick
    if ($script:UiDemo) {$barTick=$script:UiDemoProgressTick}
    $bar=$barPrefix+(Get-ProgressBar $script:UiPercent $barWidth $barTick)+' '+$pct
    $queuePercent=[Math]::Max(0.0,[Math]::Min(100.0,100.0*$completed/[Math]::Max(1,$script:Total)))
    $queue=('Queue {0}/{1} complete' -f $completed,$script:Total)
    # Overall work uses completed sets, independently of the current stage.
    # Reuse the spare body row so the panel keeps its existing minimum size.
    $showQueueBar=(-not $script:UiPreparing -and $script:Total -gt 0)
    if ($script:UiDemo) {
        $tour=Get-MioPreviewTourProgress
        $queuePercent=$tour.Percent; $queue=$tour.Caption
        $showQueueBar=($tour.Count -gt 0)
    }
    $queuePct=('{0,3:N0}%' -f (Get-ProgressDisplayPercent $queuePercent)); $queueBar=''; $queueBarWidth=$left-19
    if ($showQueueBar) {$queueBar='Total '+(Get-ProgressBar $queuePercent $queueBarWidth $barTick)+' '+$queuePct}
    $setLine=('SET '+$count+' / '+$script:Total+'  '+$script:UiGame)
    if ($script:Total -eq 0 -and $script:UiStage -ne 'Preparation finished') {$queue='Queue: scanning source files'; $setLine=$script:UiGame}
    if ($script:UiStage -eq 'Preparation finished') {$setLine=$script:UiGame}
    $eta='ETA: pending first completed set'
    if ($script:UiStage -eq 'Preparation finished' -or ($script:Total -gt 0 -and $completed -ge $script:Total)) {
        $eta=''
        if ($script:Ok -gt 0) {$eta='Final verification pending'}
    }
    elseif ($completed -ge 1 -and $script:Clock -and $script:Total -gt $completed) {
        $processingSeconds=[Math]::Max(0.0,$elapsed-$script:UiProcessingStartSeconds)
        $eta='ETA ~'+(Format-Duration ($processingSeconds/$completed*($script:Total-$completed)))+' (by completed sets)'
    }
    if ($script:UiPreparing) {
        $setLine='PREPARING INPUT BATCH'
        if ($script:UiPreparationTotal -ge 0) {
            $queue=('{0:N0} / {1:N0} {2} checked' -f $script:UiPreparationCompleted,$script:UiPreparationTotal,$script:UiPreparationUnit)
        } else {$queue=('{0:N0} {1} found / scanning' -f $script:UiPreparationCompleted,$script:UiPreparationUnit)}
        $eta='Processing starts after these checks'
    }
    if ($script:UiDemo) {
        $queue=$tour.Caption
        $setLine='Example: '+$script:UiGame
        $eta='SIMULATION / no files are accessed'
    }
    $resultsLine=('Ready '+$script:Ok+'   Skipped '+$script:Skipped+'   Failed '+$script:Failed)
    if ($script:UiDemo) {$resultsLine='Sample: '+$resultsLine}
    $navigation='B/Esc: Back | Q: Exit';if ($script:UiDemo) {$navigation=''}
    $title='Progress'; $channel='SRC -> DST / LOCAL DISK LINK'
    if ($script:UiDemo) {
        $title='DEMO / '+$script:UiStage
        $channel=('DEMO scene {0}/{1} / SIMULATION' -f $script:UiDemoScene,$script:UiDemoCount)
    }
    $data=@(
        $script:UiSystem,
        $setLine,
        $navigation,
        $script:UiStage,
        $script:UiDetail,
        $bar,
        $queue,
        $queueBar,
        $resultsLine,
        'Source: SRC / Output: DST',
        ('Elapsed '+$clock),
        $eta
    )
    $stageIndex=3;$barIndex=5;$queueBarIndex=7
    if ($expanded) {
        $basis=('Current step: '+$script:UiStage)
        $progressNote=$eta
        if ($script:UiPreparing) {
            $basis=('Current check: '+$script:UiStage);$progressNote='Next: Process prepared games'
        }
        if ($script:UiDemo) {
            $basis='Sample step progress / no real files processed'
            $progressNote='Total bar tracks demo scenes, not game files.'
        }
        $data=@($script:UiSystem)+@(Get-ProgressTextRows $setLine $left 2)+@('')+
              @(Get-ProgressTextRows $script:UiStage $left 2)+
              @(Get-ProgressTextRows $script:UiDetail $left 3)+
              @($bar,$basis,'',$queue,$queueBar,$progressNote,$navigation,$resultsLine,'Source: SRC / Output: DST',('Elapsed '+$clock))
        if ($script:UiDemo) {$data+=@($eta)}
        $stageIndex=4;$barIndex=9;$queueBarIndex=13
    }
    if ($compact) {
        if ($script:UiDemo -and $script:UiDemoProgressStatus) {$data[5]='Status: '+$script:UiDemoProgressStatus}
        $plain=@($data | ForEach-Object {$_ -replace '\x1b\[[0-9;?]*[ -/]*[@-~]',''} | Where-Object {$_})
        $prompt='MIO > '+$script:UiSay
        if($script:UiDemo){$prompt=$script:UiSay}
        Draw-MenuPanel -Title $title -Rows $plain -Prompt $prompt -Caret -1 -Mood $script:UiMood -NoInput -Channel $channel
        return
    }
    $lines=[System.Collections.Generic.List[string]]::new()
    $bodyCount=$data.Count
    $border=Get-BorderStyle $w ($bodyCount+3)
    $heading=Fit-Text ('-- OptiMiyoo v'+$script:AppVersion+' / '+$title+' ') ($w-2)
    $lines.Add('  '+(Format-BorderText ('+'+$heading.TrimEnd().PadRight($w-2,'-')+'+') 0 0 $border))
    $mioStatus='    MIO // READY'
    if ($script:UiMood -in 'work','scan','check') {$mioStatus='   MIO // WORKING'}
    $lines.Add('  '+(Format-BorderText '|' 0 1 $border)+' '+(Color-Text (Fit-Text $channel $left) '107;216;245')+(Color-Text ' | ' '91;104;151')+(Color-Text (Fit-Text $mioStatus 22) '249;172;204')+(Format-BorderText '|' ($w-1) 1 $border))
    for ($i=0;$i -lt $bodyCount;$i++) {
        $right=' '*22;if ($i -lt $mio.Count) {$right=$mio[$i]}
        if($navigation -and $data[$i] -ceq $navigation){$data[$i]=''}
        $content=Fit-Text ($data[$i] -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' ') $left
        if ($i -eq $barIndex) {
            if ($script:UiDemo -and $script:UiDemoProgressStatus) {$content=Color-Text (Fit-Text ('Status: '+$script:UiDemoProgressStatus) $left) '218;224;244'}
            else {$content=$bar+(' '*[Math]::Max(0,$left-($barPrefix.Length+$barWidth+2+1+$pct.Length)))}
        }
        elseif ($i -eq $queueBarIndex -and $showQueueBar) {$content=$queueBar+(' '*[Math]::Max(0,$left-(6+$queueBarWidth+2+1+$queuePct.Length)))}
        else {$content=Color-Text $content $(if ($i -eq 0) {'107;216;245'} elseif ($i -eq $stageIndex) {'249;172;204'} else {'218;224;244'})}
        $lines.Add('  '+(Format-BorderText '|' 0 ($i+2) $border)+' '+$content+(Color-Text ' | ' '91;104;151')+$right+(Format-BorderText '|' ($w-1) ($i+2) $border))
    }
    $safeSay=$script:UiSay -replace '[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',' '
    $prompt='MIO > '+$safeSay;$controls=@($navigation)
    if($script:UiDemo){$prompt=$safeSay;$controls=@()}
    $footer=@(Get-MenuFooterLayout $prompt $controls @() $w)
    $lines.Add('  '+(Format-BorderText ('+'+('-'*($w-2))+'+') 0 ($bodyCount+2) $border $true))
    foreach($line in @(Format-MenuFooterRows $footer $w)){$lines.Add('  '+$line)}
    try {[Console]::CursorVisible=$false} catch {}
    Write-TerminalPanel $lines.ToArray()
}
function Show-Stage([string]$Stage,[string]$Detail,[double]$MeasuredPercent=-1,[switch]$Force) {
    Complete-PreparationProgress
    $script:UiStage=$Stage; $script:UiDetail=$Detail; $script:UiPercent=$MeasuredPercent
    $script:UiMood='work'; $script:UiSay='Processing the current game.'
    if ($Stage -match 'Hash|Verif|Check') {$script:UiMood='check'; $script:UiSay='Checking file integrity.'}
    elseif ($Stage -match 'Scan|Prepar|Read') {$script:UiMood='scan'; $script:UiSay='Reading game files and checking their order.'}
    elseif ($Stage -match 'HxC|IPF.*DSK') {$script:UiSay='Running the disk-image engine.'}
    elseif ($Stage -match 'Convert') {$script:UiSay='Converting disk images.'}
    elseif ($Stage -match 'Playlist|Install') {$script:UiSay='Preparing the playlist and game files.'}
    $changed=($script:UiLastStage -ne $Stage)
    if ($changed) {
        $script:UiLastStage=$Stage
        Write-Event 'STAGE' ($Stage+' / '+$Detail)
    }
    # Fast batches may change stage many times in one frame. Keep the panel
    # present and coalesce these updates at the regular refresh rate.
    Draw-DisplayPanel -Force:$Force
}
function Show-SourceCleanupProgress([string]$Stage,[string]$Detail,[long]$CompletedBytes=0,[long]$TotalBytes=0) {
    Complete-PreparationProgress
    # Cleanup can reread large installed sets. Keep it visibly separate from
    # conversion, and show a percentage only when the callback measures bytes.
    $script:UiSystem='SOURCE CLEANUP'; $script:UiGame='Verifying before original removal'
    $script:UiStage=$Stage; $script:UiDetail=$Detail; $script:UiPercent=-1
    if ($TotalBytes -gt 0) {
        $script:UiPercent=[Math]::Max(0.0,[Math]::Min(100.0,100.0*$CompletedBytes/$TotalBytes))
    }
    $script:UiMood='check'; $script:UiSay='Checking saved output and originals before removal.'
    $changed=($script:UiLastStage -ne $Stage)
    if ($changed) {
        $script:UiLastStage=$Stage
        Write-Event 'STAGE' ($Stage+' / '+$Detail)
    }
    Draw-DisplayPanel -Force:$changed
}
function Get-BannerPalette {
    return @($script:Pride[0],$script:Pride[1],$script:Pride[2],$script:Pride[3],
              $script:Trans[0],$script:Trans[1],$script:Trans[2],$script:Trans[3],$script:Trans[4])
}
function Get-DisplayBanner([bool]$Full=$true) {
    if ($Full) {
        foreach ($line in @(Get-OptiLogoRows)) {'  '+$line}
        '  '+(Color-Text (Fit-Text ('OptiMiyoo v'+$script:AppVersion+' // Disk conversion and playlists') $script:UiWidth) '249;172;204')
        '  '+(Format-DisplayStripe ('='*$script:UiWidth))
    } else {
        $palette=@(Get-BannerPalette)
        '  '+(Color-Text (Fit-Text ('OPTIMIYOO v'+$script:AppVersion+' // DISK LINK') ([Math]::Max(1,[Math]::Min($script:UiWidth,$script:UiColumns-4)))) $palette[0])
    }
}
function Format-CrtLogoGlyph([string]$Glyph,[string]$Rgb,[int]$TopLevel=100,[int]$BottomLevel=84) {
    $upper=$Rgb
    if ($TopLevel -ne 100) {$upper=(@($Rgb.Split(';') | ForEach-Object {[int][Math]::Round([int]$_*$TopLevel/100.0)})) -join ';'}
    $lower=(@($Rgb.Split(';') | ForEach-Object {[int][Math]::Round([int]$_*$BottomLevel/100.0)})) -join ';'
    $top=$script:Esc+'[38;2;'+$upper+'m'
    $bottom=$script:Esc+'[38;2;'+$lower+'m'
    $both=$script:Esc+'[38;2;'+$upper+';48;2;'+$lower+'m'
    $reset=$script:Esc+'[0m'; $result=[Text.StringBuilder]::new()
    foreach ($pixel in $Glyph.ToCharArray()) {
        # Keep the same occupied pixel halves, including the bevels and gaps.
        if ($pixel -eq [char]0x2588) {[void]$result.Append($both+[char]0x2580+$reset)}
        elseif ($pixel -eq [char]0x2580) {[void]$result.Append($top+$pixel+$reset)}
        elseif ($pixel -eq [char]0x2584) {[void]$result.Append($bottom+$pixel+$reset)}
        else {[void]$result.Append($pixel)}
    }
    return $result.ToString()
}
function Get-OptiLogoRows {
    # Solid terminal blocks, beveled caps and a small forward rake. The five
    # rows retain the original banner height and fit an 80-column console.
    if (-not $script:OptiLogoFont) {$script:OptiLogoFont=@{
        'O'=@('▄████▄','██  ██','██  ██','██  ██','▀████▀')
        'P'=@('█████▄','██  ██','█████▀','██    ','██    ')
        'T'=@('██████','  ██  ','  ██  ','  ██  ','  ██  ')
        'I'=@('████',' ██ ',' ██ ',' ██ ','████')
        'M'=@('██   ██','███ ███','███████','██ ▀ ██','██   ██')
        'Y'=@('██  ██','▀████▀','  ██  ','  ██  ','  ██  ')
    }}
    $title='OPTIMIYOO'
    $colors=@(Get-BannerPalette)
    $artMode=Get-DisplayArtMode
    if ($artMode -eq 'Gray') {
        $paletteKey=$colors -join '|'
        if ($script:OptiLogoGrayPaletteKey -cne $paletteKey) {
            $script:OptiLogoGrayPalette=@($colors | ForEach-Object {ConvertTo-DisplayGray $_})
            $script:OptiLogoGrayPaletteKey=$paletteKey
        }
        $colors=$script:OptiLogoGrayPalette
    }
    $crt=($script:UiVT -and $script:DisplayEffect -eq 'CRT')
    $cacheKey=$artMode+'|'+$crt+'|'+($colors -join '|')
    # The later bunny sweep cannot shade the logo. Its steady rows already
    # have a cache entry and need no per-phase copies.
    $motion=($crt -and $script:UiSparseCrtPhase -ge 0 -and $script:MioSparseCrtGeometry.LogoRow -gt 0 -and $script:UiSparseCrtRegion -eq 'Logo')
    $levels=$null
    if ($motion) {
        $cacheKey+='|'+$script:MioSparseCrtGeometry.Key+'|'+$script:UiSparseCrtRegion+'|'+$script:MioSparseCrtLogoFrameCount+'|'+$script:MioSparseCrtBunnyFrameCount+'|'+$script:UiSparseCrtPhase
        if ($script:OptiLogoMotionCache.ContainsKey($cacheKey)) {return $script:OptiLogoMotionCache[$cacheKey]}
        $levels=(Get-MioSweepLevels $script:UiSparseCrtPhase).Logo
    } elseif ($script:OptiLogoCache.ContainsKey($cacheKey)) {return $script:OptiLogoCache[$cacheKey]}
    $rows=[System.Collections.Generic.List[string]]::new()
    $rake=@(2,2,1,1,0)
    $prefix=$script:Esc+'[38;2;'; $reset=$script:Esc+'[0m'
    for ($row=0;$row -lt 5;$row++) {
        $topLevel=100; $bottomLevel=84
        if ($levels) {$topLevel=$levels[$row*2]; $bottomLevel=$levels[$row*2+1]}
        $rowKey=$row.ToString()+'|'+$artMode+'|'+$crt+'|'+($colors -join '|')+'|'+$topLevel+'|'+$bottomLevel
        if ($script:OptiLogoRowCache.ContainsKey($rowKey)) {$rows.Add($script:OptiLogoRowCache[$rowKey]);continue}
        $line=[Text.StringBuilder]::new()
        [void]$line.Append(' '*$rake[$row])
        for ($column=0;$column -lt $title.Length;$column++) {
            $rgb=$colors[$column]
            # Light on the upper bevel, deeper color along the lower edge.
            if ($row -eq 0 -or $row -eq 4) {
                $channels=$rgb.Split(';'); $gain=0.82; $offset=0.0
                if ($row -eq 0) {$gain=0.86; $offset=255*0.14}
                $r=[int][Math]::Round([int]$channels[0]*$gain+$offset)
                $g=[int][Math]::Round([int]$channels[1]*$gain+$offset)
                $b=[int][Math]::Round([int]$channels[2]*$gain+$offset)
                $rgb=('{0};{1};{2}' -f $r,$g,$b)
            }
            if ($column -gt 0) {[void]$line.Append(' ')}
            if ($column -eq 4) {[void]$line.Append(' ')}
            $glyph=$script:OptiLogoFont[[string]$title[$column]][$row]
            if ($crt) {[void]$line.Append((Format-CrtLogoGlyph $glyph $rgb $topLevel $bottomLevel))}
            elseif ($script:UiVT) {[void]$line.Append($prefix+$rgb+'m'+$glyph+$reset)}
            else {[void]$line.Append($glyph)}
        }
        $renderedRow=$line.ToString(); $rows.Add($renderedRow)
        if ($script:OptiLogoRowCache.Count -ge 256) {$script:OptiLogoRowCache.Remove($script:OptiLogoRowOrder.Dequeue())}
        $script:OptiLogoRowCache[$rowKey]=$renderedRow; $script:OptiLogoRowOrder.Enqueue($rowKey)
    }
    $rendered=$rows.ToArray()
    if ($motion) {
        if ($script:OptiLogoMotionCache.Count -ge 256) {$script:OptiLogoMotionCache.Remove($script:OptiLogoMotionOrder.Dequeue())}
        $script:OptiLogoMotionCache[$cacheKey]=$rendered; $script:OptiLogoMotionOrder.Enqueue($cacheKey)
    } else {$script:OptiLogoCache[$cacheKey]=$rendered}
    return $rendered
}
function Show-Header {
    Initialize-Display
    if ($script:UiVT) {
        if ($script:UiColumns -ge 20 -and $script:UiHeight -ge 6) {Write-TerminalPanel @()}
        return
    }
    Write-Host ''
    Write-RetroStripe
    foreach ($line in @(Get-OptiLogoRows)) {
        Write-Host ('     '+$line)
    }
    Write-Host ('     '+(Color-Text ('OptiMiyoo v'+$script:AppVersion+' // Disk conversion and playlist management') '249;172;204'))
    Write-Host ('     '+(Color-Text 'LOCAL DISK LINK  /  PLAYLISTS + C64 + ZX' '107;216;245'))
    Write-RetroStripe
    $boot=@('Interface online.','Mio status display initialized.','Default source policy: preserve originals.','System profiles loaded.')
    foreach ($line in $boot) {Write-Host ('  :: '+$line)}
    Write-Host ''
}
function Get-MioPreviewTourProgress {
    $count=[Math]::Max(0,[int]$script:UiDemoCount)
    $scene=[Math]::Max(0,[Math]::Min($count,[int]$script:UiDemoScene))
    return [pscustomobject]@{Scene=$scene;Count=$count;Percent=(100.0*$scene/[Math]::Max(1,$count));Caption=('Demo {0}/{1}' -f $scene,$count)}
}
function Get-MioPreviewTourBar([int]$Width) {
    $tour=Get-MioPreviewTourProgress
    $suffix=(' {0,3:N0}%  {1}' -f $tour.Percent,$tour.Caption)
    $barWidth=[Math]::Max(1,$Width-8-$suffix.Length)
    return ('Total '+(Get-ProgressBar $tour.Percent $barWidth 0)+$suffix)
}
function Get-MioPreviewScenes([string]$Section='Tour') {
    # Only the installed profiles are read. All games, paths, results and work
    # below are invented; never call a scanner, converter or SD setup worker.
    $profileData=Get-Content -LiteralPath (Join-Path $PSScriptRoot '../systems.json') -Raw | ConvertFrom-Json
    $profiles=@($profileData)
    $byFolder=@{};foreach ($profile in $profiles) {$byFolder[$profile.Folder]=$profile}
    $sdItems=@(foreach($id in 'AMIGA','COMMODORE','DOS','MSX','PS','SEGACD','VIC20','CPC','ZXS','LYNX') {
        $state='On';$reason='';$available=$true
        if($id -eq 'COMMODORE'){$state='Partial'}
        if($id -in 'PS','CPC','ZXS','LYNX'){$state='Off'}
        if($id -eq 'DOS'){$state='Unavailable';$available=$false;$reason='No config found'}
        [pscustomobject]@{Id=$id;State=$state;Available=$available;Intent='Keep';Reason=$reason}
    })
    # Independent snapshots let Previous/Restart show the original scan again.
    $sdSelected=@(foreach($item in $sdItems) {
        $state=$item.State;$intent='Keep'
        if($item.Id -in 'COMMODORE','PS'){$state='On';$intent='On'}
        if($item.Id -eq 'MSX'){$state='Off';$intent='Off'}
        [pscustomobject]@{Id=$item.Id;State=$state;Available=$item.Available;Intent=$intent;Reason=$item.Reason}
    })
    $sdBackup='Backups/OptiMiyoo_2026-10-31-10-30-00/Emu/'
    $sdResult=[pscustomobject]@{
        Changed=3;Skipped=6;Failed=0;Cancelled=$false
        Results=@(foreach($item in @($sdSelected | Where-Object {$_.Available} | Sort-Object Id)) {
            $folder=$item.Id;if($folder -eq 'PS'){$folder='PSX'}
            $state='Kept';if($item.Intent -ne 'Keep'){$state='Updated'}
            [pscustomobject]@{System=$folder;State=$state;FileTypeState=$item.State;Failed=$false}
        })
        VerifiedBackups=@(foreach($folder in 'COMMODORE','MSX','PSX') {
            [pscustomobject]@{System=$folder;Path=($sdBackup+$folder+'/config.json')}
        })
        UnverifiedBackups=@()
    }
    $scenes=@(
        @{Group='Tour';Mood='happy';Stage='Welcome to the demo';System='MENU';Menu=@(
            'A guided tour of every menu and the main features.',
            'All games, progress and results here are examples.',
            'No game files or SD cards are read or changed.','',
            'Use the controls below to explore at your own pace.',
            'Left / Right also move between screens.',
            'Enter goes forward; Esc goes back to demo selection.');Detail='Use the controls below at any time.';Duration=13000},
        @{Group='Tour';Mood='idle';Stage='Main menu';System='MENU';MenuPage='Main';Lesson='S prepares an SD card. C/Z convert. Numbers create playlists.';Duration=12000},
        @{Group='Tour';Mood='idle';Stage='Choose a demo';System='MENU';MenuPage='Demo';Lesson='Each section can also be watched on its own.';Duration=10000},
        @{Group='Tour';Mood='idle';Stage='Start with SRC and DST';System='MENU';Menu=@(
            'Put one system''s games in SRC.',
            'Use ZIPs, game folders or individual files.',
            'Finished files go into DST.','',
            'C / Z: convert disk images; no playlists.',
            '1-9: make playlists; keep media formats.',
            'S: choose enabled file types on an Onion SD card.');Detail='Choose the task that matches your files.';Duration=10000},
        @{Group='Setup';Mood='idle';Stage='Onion SD setup';System='MENU';Menu=@(Get-OnionSetupPathRows);Duration=10000},
        @{Group='Setup';Mood='scan';Stage='Reading config files';System='SD SETUP';Game='Example SD';Detail='Read each installed system''s file-type list. Nothing is saved yet.';SdProgress=$true;Progress=$true;SdTotal=10;SdUnit='systems';Duration=5000},
        @{Group='Setup';Mood='idle';Stage='Choose SD file types';System='MENU';SdItems=$sdItems;Menu=@((Get-OnionSetupChecklistModel -Items $sdItems).Lines);Detail='Example scan: C64 is partly enabled; DOS has no config.';Duration=14000},
        @{Group='Setup';Mood='idle';Stage='Change the selection';System='MENU';Menu=@(
            'In SD setup, enter one number at a time.','',
            '3   C64           Partly enabled -> On',
            '5   MSX           On -> Off',
            '6   PlayStation   Off -> On','',
            'Turning a file type off hides it from the game list.',
            'The game files stay on the card.','',
            '1 toggles all available systems. It requests On unless',
            'all are on or marked for On. Then it requests Off.',
            'Unavailable and unfiltered systems stay as they are.','',
            'If Off would empty the filter or On would push the',
            'config over 1 MiB, that system keeps its old setting.',
            'Others can still change. Check the boxes before Apply.');Detail='The checklist shows which changes can be saved.';Duration=18000},
        @{Group='Setup';Mood='idle';Stage='Review SD changes';System='MENU';SdItems=$sdSelected;Menu=@((Get-OnionSetupChecklistModel -Items $sdSelected).Lines);Detail='C64 and PlayStation are now On; MSX is Off. Nothing is saved yet.';Duration=14000},
        @{Group='Setup';Mood='idle';Stage='Apply or cancel SD changes';System='MENU';Menu=@(
            'A / Enter: apply your selection.',
            'B / Esc: back without saving these choices.',
            'Q: exit without saving.','',
            'This example applies three changes:',
            'C64: add the missing playlist and tape extensions.',
            'MSX: remove the playlist extension.',
            'PlayStation: add the playlist extension.','',
            'Other extensions and game files stay unchanged.',
            'S does not install or switch emulator cores.',
            'S does not change the other menu defaults.');Detail='The following screens simulate applying the selection.';Duration=11000},
        @{Group='Setup';Mood='check';Stage='Preparing selected changes';System='SD SETUP';Game='Example SD';Detail='Prepare the chosen file-type lists in temporary config copies.';SdProgress=$true;Progress=$true;SdTotal=10;SdUnit='systems';Duration=4500},
        @{Group='Setup';Mood='check';Stage='Checking selected changes';System='SD SETUP';Game='Example SD';Detail='Verify the prepared configs contain only the selected changes.';SdProgress=$true;Progress=$true;SdTotal=9;SdUnit='files';Duration=4500},
        @{Group='Setup';Mood='work';Stage='Saving config changes';System='SD SETUP';Game='Example SD';Detail='Back up each changed config, then save and verify its new settings.';SdProgress=$true;Progress=$true;SdTotal=9;SdUnit='systems';Duration=5000},
        @{Group='Setup';Mood='happy';Stage='SD setup results';System='MENU';SdResult=$sdResult;Menu=@(
            'SD setup finished.','Updated: 3 | Skipped: 6 | Failed: 0',
            'Refresh Onion''s game list.','',
            'AMIGA: Already on','COMMODORE: Enabled','CPC: Already off',
            'LYNX: Already off','MSX: Disabled','PSX: Enabled',
            'SEGACD: Already on','VIC20: Already on','ZXS: Already off','',
            'Verified original config backups:')+@($sdResult.VerifiedBackups | ForEach-Object {$_.System+': '+$_.Path})+@('',
            'Enter / B / Esc: Main menu | Q: Exit');Detail='Three configs changed. Six already matched; DOS had no config.';Duration=14000},
        @{Group='Setup';Mood='idle';Stage='Read the SD results';System='MENU';Menu=@(
            'Playlists are now enabled for C64 and PlayStation,',
            'and disabled for MSX. DOS had no config to update.','',
            'Already on or Already off means no edit was needed.',
            'If you see Retry setup, the change did not take effect.',
            'Choose S again, check the system and retry the change.','',
            'Use > and < in the results to find backup paths.',
            'To undo a change, match the system under Emu and',
            'restore only its verified copy of config.json.',
            'Never restore an incomplete or unverified backup.','',
            'Refresh the game list in Onion after making changes.');Detail='Keep the verified backup paths until you have checked the card.';Duration=18000},
        @{Group='Setup';Mood='wait';Stage='Stopping SD setup';System='MENU';Menu=@(
            'Before Apply, B or Esc goes back without saving.',
            'Q quits without saving.','',
            'After Apply, B or Esc asks setup to stop.',
            'Q or Ctrl+C asks it to stop and quit.',
            'A save in progress may finish first. Completed changes',
            'and backups stay on the card.','',
            'If results appear, check which systems changed.',
            'The bottom line tells you where Enter goes.','',
            'If you asked to quit or a save failed, Enter exits.',
            'Otherwise, Enter takes you back to the SD path.');Detail='Check the settings on the card before retrying.';Duration=17000}
    )
    foreach ($converter in @(
        @{Group='C64';Name='Commodore 64';System='COMMODORE 64';Input='NIB/NBZ';Source='NIB';Target='G64';Game='Demo disk set';Engine='Converting NIB to G64'},
        @{Group='ZX';Name='ZX Spectrum';System='ZX SPECTRUM';Input='IPF';Source='IPF';Target='DSK';Game='Demo Spectrum';Engine='Converting IPF to DSK'}
    )) {
        $group=$converter.Group;$target=$converter.Target;$game=$converter.Game
        $scenes+=@(
            @{Group=$group;Mood='idle';Stage=($converter.Name+' settings');System='MENU';MenuPage=$group;Lesson='Choose the output layout, then Keep or Remove originals.';Duration=10000},
            @{Group=$group;Mood='idle';Stage='How converter Auto works';System='MENU';Menu=@(
                '1. Auto / keep the input layout',
                'A game ZIP becomes a game ZIP.',
                'A game folder stays a game folder.',
                'Individual files stay individual files.','',
                ('The images inside are converted to '+$target+'.'),'',
                '2. ZIPs puts each game into a ZIP.',
                '3. Folders makes a folder for each game.',
                '4. Loose files adds no game folder.');Detail='Auto preserves the layout, not the source image format.';Duration=11000},
            @{Group=$group;Mood='idle';Stage='Choose what happens to originals';System='MENU';Menu=@(Get-OptiOriginalsRows);Detail='These choices also apply to numbered playlist batches.';Duration=10000},
            @{Group=$group;Mood='scan';Stage=('Reading '+$converter.Input+' images');System=$converter.System;Game=($game+'.zip');Detail=('Two images found; existing '+$target+' images need no conversion.');Total=1},
            @{Group=$group;Mood='work';Stage=$converter.Engine;System=$converter.System;Game=($game+' / Disk 1.'+$converter.Source.ToLowerInvariant());Detail='The converter reports activity, not a measured percentage.';Total=1;Duration=4500},
            @{Group=$group;Mood='check';Stage=('Preserving an existing '+$target);System=$converter.System;Game=($game+' / Disk 2.'+$target.ToLowerInvariant());Detail=('Existing '+$target+' bytes are copied and verified.');Total=1;Progress=$true},
            @{Group=$group;Mood='check';Stage=('Verifying and saving '+$target+' output');System=$converter.System;Game=$game;Detail='Check the finished files, then save the chosen layout in DST.';Total=1;Progress=$true;CompleteSet=$true},
            @{Group=$group;Mood='happy';Stage='Conversion complete';System='MENU';Menu=@(
                ('Example with ZIP output: DST/'+$game+'.zip'),
                ('Inside: Disk 1.'+$target.ToLowerInvariant()+', Disk 2.'+$target.ToLowerInvariant()),
                'Converted games stay visible in DST.',
                'No playlist or .hidden folder is created.','',
                'To create a playlist later, use the converted files',
                'as input for the matching numbered system.');Detail=('Finished '+$target+' output is ready in DST.');Duration=10000}
        )
    }
    $zxResult=@($scenes | Where-Object {$_.Group -eq 'ZX' -and $_.Stage -eq 'Conversion complete'})[0]
    $zxResult.Menu+=@('The default Fuse core cannot load playlists.')
    $scenes+=@{Group='Playlists';Mood='idle';Stage='Two separate storage choices';System='MENU';Menu=@(
        'First: single games',
        'Choose how games with one disc or tape side stay in DST.','',
        'Second: playlist media',
        'Choose how multi-disc media is stored in DST/.hidden.',
        'The playlist itself stays outside .hidden.','',
        'The two choices are independent.',
        'Auto keeps the input ZIP, folder or individual-file layout.',
        'ZIPs, Folders and Loose files set a different layout.');Detail='Next: both menus for each of the nine systems.';Duration=12000}
    $lessons=@{
        AMIGA='Amiga keeps IPF/ADF formats. PUAE2021 supports links into ZIPs.'
        COMMODORE='C64 keeps disks and TAP/T64 tape sides in their original formats.'
        DOS='DOS uses .m3u8 playlists. ZIP games and ZIP playlist links differ.'
        MSX='blueMSX loads ZIP games, but not playlist links inside ZIPs.'
        PS='PlayStation defaults to loose single games and folders for playlists.'
        SEGACD='Sega CD defaults to loose single games and folders for playlists.'
        VIC20='VIC-20 disk playlists can point to images inside ZIPs.'
        CPC='CrocoDS supports neither ZIP games nor playlists.'
        ZXS='Fuse loads ZIP games. Its playlist limits are shown separately.'
    }
    foreach ($profile in $profiles) {
        $scenes+=@(
            @{Group='Playlists';Mood='idle';Stage=($profile.Name+' / single games');System='MENU';MenuPage='SingleStorage';Folder=$profile.Folder;Lesson=$lessons[$profile.Folder];Duration=10000},
            @{Group='Playlists';Mood='idle';Stage=($profile.Name+' / playlist media');System='MENU';MenuPage='Storage';Folder=$profile.Folder;Duration=11000}
        )
    }
    $scenes+=@(
        @{Group='Playlists';Mood='idle';Stage='Name and group the discs';System='MENU';Menu=@(
            'Separate images:','Demo Adventure (Disc 1).chd','Demo Adventure (Disc 2).chd','',
            'Inside a named game folder: Disc 1.chd, Disc 2.chd',
            'There, (Disc 1).chd and [Disc 2].chd also work.',
            'At SRC root, include the game name in each filename.',
            'C64 tapes: Game (Side A).tap, Game (Side B).tap','',
            'Keep a CUE with its tracks and any matching SBI files.',
            'Keep different versions of a disc in separate batches.');Detail='Numbered systems do not convert image formats.';Duration=12000},
        @{Group='Playlists';Mood='scan';Stage='Ordering multiple disks';System='PLAYLISTS';Game='Demo Adventure';Detail='Natural order: Disk 1, Disk 2, Disk 10.';Total=1},
        @{Group='Playlists';Mood='work';Stage='Preparing hidden media';System='PLAYLISTS';Game='Demo Adventure';Detail='Folder choice: DST/.hidden/Demo Adventure/';Progress=$true;Total=1},
        @{Group='Playlists';Mood='check';Stage='Writing and verifying the playlist';System='PLAYLISTS';Game='Demo Adventure.m3u';Detail='Check relative paths and their media before saving.';Progress=$true;CompleteSet=$true;Total=1},
        @{Group='Playlists';Mood='happy';Stage='Finished playlist layout';System='MENU';Menu=@(
            'DST/','  Demo Adventure.m3u','  .hidden/','    Demo Adventure/','      Disc 1.chd','      Disc 2.chd','',
            'The playlist contains relative paths:',
            '.hidden/Demo Adventure/Disc 1.chd',
            '.hidden/Demo Adventure/Disc 2.chd');Detail='One visible playlist; its disc images stay in .hidden.';Duration=11000},
        @{Group='Playlists';Mood='happy';Stage='Finished single-game layouts';System='MENU';Menu=@(
            'A single game does not need a playlist.',
            'Its output stays visible in DST.','',
            'Auto: preserve the original ZIP, folder or loose layout.',
            'ZIPs: DST/Demo Solo.zip',
            'Folders: DST/Demo Solo/Demo Solo (Disc 1).chd',
            'Loose files: DST/Demo Solo (Disc 1).chd');Detail='Single-game storage is independent of .hidden storage.';Duration=11000},
        @{Group='Playlists';Mood='idle';Stage='C64 tapes with mixed labels';System='MENU';Menu=@(
            'Two files in SRC/Game/',
            '  (Tape 1) Side B.tap',
            '  Tape 1 (Side A).tap','',
            'Choose Folders for C64 playlist media.',
            'OptiMiyoo sorts by tape number, then side.','',
            'DST/Game.m3u lists side A first.',
            '.hidden/Game/Tape 1 (Side A).tap',
            '.hidden/Game/(Tape 1) Side B.tap','',
            'Use each tape and side combination only once.');Detail='Both labels identify sides of the same tape.';Duration=14000},
        @{Group='Playlists';Mood='idle';Stage='Copy to the SD card';System='MENU';Menu=@(
            'Copy the contents of DST to the system''s ROM folder.',
            'Include .hidden when it exists.',
            'Use S if supported file types are missing from the game list.',
            'Refresh Onion''s game list.','',
            'With a playlist-capable core, launch the game''s playlist.',
            'RetroArch: Quick Menu > Disk Control',
            'Eject, select the next image, then insert it.',
            'DOSBox Pure has its own disc-selection controls.',
            'C64 tapes may also need keyboard/load commands.');Detail='Use S if supported file types are missing from the game list.';Duration=12000},
        @{Group='Results';Mood='wait';Stage='Overwrite choices';System='MENU';Menu=@(
            'The first set is ready. Set 2 has two conflicts.','',
            'DST/Demo Adventure.m3u',
            'DST/.hidden/Demo Adventure/','',
            'Replacing a folder replaces ALL its contents.',
            'Use > and < in the prompt to review long lists.',
            'If another game needs these files, process this set',
            'separately with an empty DST.','',
            'This example takes the default, Skip. The old output',
            'stays in DST and the original stays in SRC.','',
            'The ETA uses the average time per completed set.','')+@(Get-OverwriteChoiceRows);Detail='Only the playback controls work in this example.';Duration=17000},
        @{Group='Results';Mood='wait';Stage='Waiting for an overwrite choice';System='EXISTING OUTPUT';Game='Demo Adventure.m3u';Detail='Queue 1/3 complete   ETA ~00:00:20';Status='Waiting for your choice';Total=3;Ok=1;Duration=5000},
        @{Group='Results';Mood='wait';Stage='Skipped: overwrite declined';System='RESULT';Game='Demo Adventure.m3u';Detail='Queue 2/3 complete   ETA ~00:00:10';Total=3;Ok=1;Skipped=1;Status='Skipped / originals kept';Duration=5000},
        @{Group='Results';Mood='oops';Stage='Failed: a CUE track is missing';System='RESULT';Game='Demo Disc 2.cue';Detail='3/3 complete. Final verification pending.';Total=3;Ok=1;Skipped=1;Failed=1;Status='Failed / originals kept';Duration=5000},
        @{Group='Results';Mood='oops';Stage='Batch complete';System='SUMMARY';Game='3 sets finished, 1 published';Detail='The ETA counts skips and failures too.';Progress=$true;Complete=$true;Total=3;Ok=1;Skipped=1;Failed=1;Duration=6000},
        @{Group='Results';Mood='idle';Stage='Review the batch results';System='MENU';Menu=@(
            'Batch finished.',
            'Published: 1 | Skipped: 1 | Failed: 1','',
            'Source policy: KEEP',
            'Originals in this batch: 0 removed | 3 kept | 0 removal failures','',
            'Report: .\OptiMiyoo_20261213_103000_000_7ac013bb.csv',
            'Log: .\OptiMiyoo_20261213_103000_000_7ac013bb.log','',
            'Output details:',
            'Arcade.zip: Written / Output verified and published.',
            'Demo Adventure.zip: Skipped / Overwrite declined.',
            'Demo Discs.zip: Failed / Missing CUE track: Track 02.bin','',
            'Use > and < in the results to review all entries.',
            'Find the CSV and log beside SRC and DST.','',
            'Enter / B / Esc: Main menu | Q: Exit');Detail='The sample report and log share the same batch name.';Duration=18000},
        @{Group='Results';Mood='check';Stage='Retrying a corrected disk set';System='RESULT';Game='Demo Discs.zip';Detail='Restore Track 02.bin and retry this set.';Total=1;Progress=$true;CompleteSet=$true;Duration=5000},
        @{Group='Results';Mood='happy';Stage='Corrected set complete';System='RESULT';Game='Demo Discs.zip';Detail='One verified output saved to DST.';Progress=$true;Complete=$true;Total=1;Ok=1},
        @{Group='Results';Mood='oops';Stage='Overwrite blocked by another CUE';System='MENU';Menu=@(
            'In a separate PlayStation batch, you choose',
            'Overwrite for Game.cue and Track.bin.',
            'DST/Other.cue still needs DST/Track.bin.','',
            'The results, CSV and log explain the failure.',
            'Another CUE uses this output (DST/Other.cue).',
            'Original kept. Use a separate DST.','',
            'Leave Other.cue and its track together.',
            'Retry the new game in an empty DST.');Detail='The existing files in DST stay intact.';Duration=14000},
        @{Group='Results';Mood='wait';Stage='No matching inputs';System='EMPTY BATCH';Game='Demo empty SRC';Detail='Add matching files to SRC, then start a new batch.';Status='No matching inputs';Total=0},
        @{Group='Results';Mood='wait';Stage='Stopping a batch';System='MENU';Menu=@(
            'Use B or Esc to stop and return to output settings.',
            'Use Q or Ctrl+C to stop and quit.','',
            'The current save may finish. Later sets stay in SRC.',
            'Verified outputs stay in DST.','',
            'If removal has started, OptiMiyoo may finish removing',
            'a group of related originals. Stopping cannot undo it.','',
            'If results appear, check the published and kept counts.',
            'Use > and < to find the report and any recovery paths.','',
            'Read the bottom line before pressing Enter. If you asked',
            'to quit or the batch failed, Enter closes the app.');Detail='Returning to settings does not start another batch.';Duration=17000}
    )
    $poseNames=@{idle='At rest';blink='Blink';scanleft='Look left';scanright='Look right';work='Working';check='Checking';happy='Happy';happyturn='Happy turn';oops='Oops';wait='Waiting'}
    foreach ($pose in 'idle','blink','scanleft','scanright','work','check','happy','happyturn','oops','wait') {
        $scenes+=@{Group='Bunny';Mood='idle';Pose=$pose;Stage=('Mio / '+$poseNames[$pose]);System='ANIMATION GALLERY';Game='Mio';Detail='E turns CRT styling on or off. Space holds this pose.';Status='Bunny preview';Total=0;Duration=2000}
    }
    # The gallery uses its own scene clock; normal menus retain 12-second gaps.
    [void](Get-MioFrame 'idle' 0)
    foreach ($gesture in $script:MioIdleGestures) {
        $scenes+=@{Group='Bunny';Mood='idle';IdleGesture=$gesture;Stage=('Idle gesture / '+$gesture.Name);System='ANIMATION GALLERY';Game='Mio';Detail='Brief gestures with a 12-second rest between them in menus.';Status='Idle animation preview';Total=0;Duration=2200}
    }
    $scenes+=@{Group='Tour';Mood='happy';Stage='Ready to try it';System='MENU';Menu=@(
        'That is the full walkthrough.','',
        'S prepares your SD card.',
        'C / Z convert disk images.',
        '1-9 create playlists for the chosen system.',
        'D opens this demo. E turns CRT on or off.',
        'Q exits OptiMiyoo from any screen.','',
        'B / Esc here returns to demo selection.',
        'R restarts the full walkthrough.');Detail='No game files or SD cards were changed.';Duration=12000}
    foreach ($scene in $scenes) {
        if ($scene.MenuPage) {
            $profile=$null;if ($scene.Folder) {$profile=$byFolder[$scene.Folder]}
            $model=Get-OptiMenuModel -Page $scene.MenuPage -Profiles $profiles -Profile $profile -DisplayEffect $script:DisplayEffect
            $scene.Menu=@($model.Rows)
            if ($scene.MenuPage -eq 'Main') {$scene.Profiles=$profiles}
        } elseif ($scene.SdProgress) {$scene.Menu=@($scene.Stage,$scene.Detail)}
        if ($scene.Menu -and -not $scene.Duration) {$scene.Duration=10000}
    }
    if ($Section -ne 'Tour') {$scenes=@($scenes | Where-Object {$_.Group -eq $Section})}
    return $scenes
}
function Get-MioPreviewMenuRows([hashtable]$Scene) {
    $rows=@($Scene.Menu)
    if ($Scene.MenuPage -eq 'Main') {
        # E is a real display preference even while all other actions are examples.
        $rows=@((Get-OptiMenuModel -Page Main -Profiles $Scene.Profiles -DisplayEffect $script:DisplayEffect).Rows)
    } elseif ($Scene.SdProgress) {
        $total=[int]$Scene.SdTotal
        $done=[Math]::Min($total,[int][Math]::Floor($total*$script:UiPercent/100.0))
        $width=[Math]::Max(12,$script:UiWidth-28)
        if ($script:UiWidth -lt 72) {$width=[Math]::Max(12,$script:UiWidth-4)}
        $rows=@(Get-OnionProgressRows $Scene.Stage $Scene.Detail $done $total $Scene.SdUnit $width -Compact:($script:UiHeight -lt 35))+
              @('Sample SD data / no card is accessed.')
    }
    if ($Scene.Lesson) {$rows+=@('',$Scene.Lesson)}
    return $rows
}
function Get-MioPreviewMenuPage([string[]]$Rows,[int]$Page=0,[long]$Anchor=-1) {
    $parts=Get-MenuControlParts $Rows
    $Rows=$parts.Rows;$controls=@($parts.ControlRows)
    $first=0;$last=$Rows.Count-1
    while($first -le $last -and [string]::IsNullOrWhiteSpace($Rows[$first])){$first++}
    while($last -ge $first -and [string]::IsNullOrWhiteSpace($Rows[$last])){$last--}
    if($last -ge $first){$Rows=@($Rows[$first..$last])}else{$Rows=@()}
    $width=[Math]::Max(16,[Math]::Min($script:UiWidth,$script:UiColumns-4))
    if ($width -lt 72 -or $script:UiHeight -lt 26) {
        # Small windows retain the normal compact layout and resize prompt.
        return [pscustomobject]@{Rows=@($Rows)+$controls;DefaultRows=@();Index=0;Count=1;Anchor=-1}
    }
    # Reserve the full logo, top margin, borders, controls and spare bottom row.
    # Page the text rather than switching artwork on and off between scenes.
    $footer=@(Get-MenuFooterLayout (Get-MioPreviewControls ([bool]$script:UiDemoPaused)) $controls $parts.ControlDefaults $width)
    $capacity=[Math]::Max(1,$script:UiHeight-13-$footer.Count)
    $allDefaults=$null
    $allWrapped=@(Get-MenuRows $Rows ($width-28) ([ref]$allDefaults))
    $spacing=Get-MenuSpacing $allWrapped $allDefaults $capacity
    if ($spacing.Rows.Count -le $capacity) {return [pscustomobject]@{Rows=@($spacing.Rows)+$controls;DefaultRows=@($spacing.DefaultRows)+@($parts.ControlDefaults);Index=0;Count=1;Anchor=0L}}
    # Keep each paragraph together when it fits. In particular, an option and
    # its following explanation must not land on different demo pages.
    $paragraphs=New-Object 'Collections.Generic.List[object]'
    $paragraph=New-Object 'Collections.Generic.List[string]';$gap=0
    foreach($line in $Rows) {
        if([string]::IsNullOrWhiteSpace($line)) {
            if($paragraph.Count){$paragraphs.Add([pscustomobject]@{Lines=$paragraph.ToArray();Gap=$gap});$paragraph.Clear();$gap=0}
            $gap++
        } else {$paragraph.Add($line)}
    }
    if($paragraph.Count){$paragraphs.Add([pscustomobject]@{Lines=$paragraph.ToArray();Gap=$gap})}
    $chunks=New-Object 'Collections.Generic.List[object]'
    foreach($block in $paragraphs) {
        $blockDefaults=$null;$wrapped=@(Get-MenuRows $block.Lines ($width-28) ([ref]$blockDefaults))
        if($wrapped.Count -le $capacity){$chunks.Add([pscustomobject]@{Rows=$wrapped;DefaultRows=$blockDefaults;Gap=$block.Gap});continue}
        # Oversized paragraphs retain the prior per-source-line wrapping policy.
        $gap=$block.Gap
        foreach($line in $block.Lines) {
            $lineDefaults=$null;$wrapped=@(Get-MenuRows @($line) ($width-28) ([ref]$lineDefaults))
            $chunks.Add([pscustomobject]@{Rows=$wrapped;DefaultRows=$lineDefaults;Gap=$gap});$gap=0
        }
    }
    $pages=[System.Collections.Generic.List[object]]::new()
    $current=[System.Collections.Generic.List[string]]::new()
    $currentDefaults=[System.Collections.Generic.List[bool]]::new()
    $offset=0L; $pageAnchor=0L
    foreach ($chunk in $chunks) {
        $wrapped=$chunk.Rows;$gap=$chunk.Gap
        if ($current.Count -and $current.Count+$gap+[Math]::Min($wrapped.Count,$capacity) -gt $capacity) {
            $pages.Add([pscustomobject]@{Rows=$current.ToArray();DefaultRows=$currentDefaults.ToArray();Anchor=$pageAnchor})
            $current.Clear(); $currentDefaults.Clear(); $pageAnchor=$offset
        }
        if($current.Count){for($i=0;$i -lt $gap;$i++){$current.Add('');$currentDefaults.Add($false)}}
        $wrappedIndex=0
        foreach ($row in $wrapped) {
            if ($current.Count -eq $capacity) {
                $pages.Add([pscustomobject]@{Rows=$current.ToArray();DefaultRows=$currentDefaults.ToArray();Anchor=$pageAnchor})
                $current.Clear(); $currentDefaults.Clear(); $pageAnchor=$offset
            }
            $current.Add($row); $currentDefaults.Add($chunk.DefaultRows[$wrappedIndex]); $wrappedIndex++
            $offset+=($row -replace '\s','').Length
        }
    }
    if ($current.Count -or -not $pages.Count) {$pages.Add([pscustomobject]@{Rows=$current.ToArray();DefaultRows=$currentDefaults.ToArray();Anchor=$pageAnchor})}
    $count=$pages.Count
    if ($Anchor -ge 0) {
        # Wrapping changes row numbers, so preserve the first visible text's
        # position instead. Ignore whitespace removed by word wrapping.
        $Page=0
        for ($i=1;$i -lt $count;$i++) {if ($pages[$i].Anchor -gt $Anchor) {break}; $Page=$i}
    }
    if ($Page -lt 0) {$Page=$count-1}
    $index=[Math]::Max(0,[Math]::Min($count-1,$Page))
    return [pscustomobject]@{Rows=@($pages[$index].Rows)+$controls;DefaultRows=@($pages[$index].DefaultRows)+@($parts.ControlDefaults);Index=$index;Count=$count;Anchor=$pages[$index].Anchor}
}
function Get-MioPreviewControls([bool]$Paused,[bool]$NeedsSpace=$false) {
    $action='Pause';if ($Paused) {$action='Resume'}
    $prefix='PLAYING';if ($Paused) {$prefix='PAUSED'}
    if ($NeedsSpace) {$prefix='RESIZE'}
    $state='On';if ($script:DisplayEffect -eq 'Smooth') {$state='Off'}
    return $prefix+' | [Space] '+$action+' | [P] Previous | [N] Next | [R] Restart | [E] CRT: '+$state+' | [B/Esc] Back | [Q] Quit'
}
function Set-MioPreviewProgress([hashtable]$Scene,[double]$ElapsedMilliseconds,[double]$Duration) {
    # Progress has its own scene clock: low-CPU mode freezes decorative effects,
    # not the demonstration of ongoing work. A stopped scene clock also pauses it.
    $elapsed=[Math]::Max(0.0,$ElapsedMilliseconds)
    $fraction=[Math]::Min(1.0,$elapsed/[Math]::Max(1.0,$Duration-400))
    $script:UiDemoProgressTick=4+[int][Math]::Floor($elapsed/120.0)
    $script:UiDemoProgressStatus=[string]$Scene.Status
    $script:UiPercent=-1
    $script:UiDetail=$Scene.Detail; $script:UiGame=$Scene.Game
    if ($Scene.IdleGesture) {
        $script:UiPoseOverride='idle'
        if (-not $NoAnimation) {$script:UiPoseOverride=Get-MioIdleGesturePose $Scene.IdleGesture ($elapsed-400)}
    }
    $script:Total=4
    if ($Scene.ContainsKey('Total')) {$script:Total=[int]$Scene.Total}
    foreach ($name in 'Ok','Skipped','Failed') {Set-Variable -Scope Script -Name $name -Value ([int]$Scene[$name])}
    if ($Scene.Progress) {$script:UiPercent=100*$fraction}
    if ($Scene.Complete) {$script:UiPercent=100}
    elseif ($Scene.CompleteSet -and $fraction -ge 1) {$script:Ok++}
    $script:Processed=$script:Ok+$script:Skipped+$script:Failed
}
function Show-MioPreview([string]$Section='Tour') {
    $scenes=@(Get-MioPreviewScenes $Section)
    $saved=@{}
    foreach ($name in 'Total','Processed','Ok','Skipped','Failed','Clock','UiSystem','UiGame','UiStage','UiDetail','UiPercent','UiMood','UiSay','UiTick','UiLastStage','UiPoseOverride','UiDemo','UiDemoPaused','UiDemoScene','UiDemoCount','UiDemoPage','UiDemoPageCount','UiDemoProgressTick','UiDemoProgressStatus','UiPreparing','UiPreparationCompleted','UiPreparationTotal','UiPreparationUnit','UiDemoNeedsSpace') {
        $value=Get-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue
        $saved[$name]=$null; if ($value) {$saved[$name]=$value.Value}
    }
    try {
        Clear-DisplayPanel
        $script:UiDemo=$true; $script:UiDemoCount=$scenes.Count
        $script:UiPreparing=$false; $script:UiDemoNeedsSpace=$false
        $animateDemo=$script:UiVT
        $script:Clock=[Diagnostics.Stopwatch]::StartNew()
        $index=0; $paused=$false; $requestedPage=0; $requestedAnchor=-1L
        while ($index -ge 0 -and $index -lt $scenes.Count) {
            $scene=$scenes[$index]; $script:UiDemoScene=$index+1
            $pageIndex=0; if ($scene.Menu) {$pageIndex=$requestedPage}
            $requestedPage=0; $pageCount=1; $pageAnchor=$requestedAnchor; $pendingAnchor=$requestedAnchor; $requestedAnchor=-1L
            $script:UiDemoPage=1; $script:UiDemoPageCount=1
            $script:UiSystem='DEMO / '+$scene.System; $script:UiGame=$scene.Game
            $script:UiStage=$scene.Stage; $script:UiDetail=$scene.Detail
            $script:UiMood=$scene.Mood; $script:UiPoseOverride=$scene.Pose; $script:UiPercent=-1
            if (-not $animateDemo) {
                Write-Host ('  [DEMO {0}/{1}] {2} / {3}' -f ($index+1),$scenes.Count,$scene.System,$scene.Stage)
                if ($scene.Menu) {
                    Set-MioPreviewProgress $scene 0 3500
                    foreach ($row in @(Get-PlainMenuRows @(Get-MioPreviewMenuRows $scene))) {Write-Host ('  '+$row)}
                }
                if ($scene.Detail) {Write-Host ('  '+$scene.Detail)}
                $index++; continue
            }
            $timer=[Diagnostics.Stopwatch]::StartNew(); if ($paused) {$timer.Stop()}
            $duration=3500; if ($scene.Group -eq 'Bunny') {$duration=1800}
            if ($scene.Duration) {$duration=[int]$scene.Duration}
            $next=$index+1; $dirty=$true; $resizePaused=$false; $draw=[Diagnostics.Stopwatch]::StartNew()
            $frameInterval=250; $periodic=$true
            if (($scene.Menu -and -not $scene.SdProgress) -or $scene.IdleGesture) {$periodic=$false}
            elseif ($scene.Status -or $scene.Complete) {$frameInterval=1000}
            while ($true) {
                $resized=Update-DisplaySize -Throttled
                if ($resized) {$dirty=$true}
                if ($scene.IdleGesture -and -not $NoAnimation -and -not $paused -and -not $resizePaused) {
                    $pose=Get-MioIdleGesturePose $scene.IdleGesture ($timer.ElapsedMilliseconds-400)
                    if ($pose -cne $script:UiPoseOverride) {$dirty=$true}
                }
                if ($dirty -or ($periodic -and -not $paused -and -not $resizePaused -and $draw.ElapsedMilliseconds -ge $frameInterval)) {
                    $draw.Restart()
                    $script:UiDemoPaused=($paused -or $resizePaused)
                    $script:UiSay=Get-MioPreviewControls $paused $resizePaused
                    Set-MioPreviewProgress $scene $timer.ElapsedMilliseconds $duration
                    $script:UiDemoNeedsSpace=$false
                    if ($scene.Menu) {
                        $rows=@(Get-MioPreviewMenuRows $scene)
                        $anchor=$pendingAnchor; if ($anchor -lt 0 -and $resized) {$anchor=$pageAnchor}
                        $page=Get-MioPreviewMenuPage $rows $pageIndex $anchor; $pendingAnchor=-1L
                        $pageIndex=$page.Index; $pageCount=$page.Count
                        # Keep the reading position through compact and whole-scene layouts.
                        if ($page.Count -gt 1) {$pageAnchor=$page.Anchor}
                        $script:UiDemoPage=$pageIndex+1; $script:UiDemoPageCount=$pageCount
                        Draw-MenuPanel ('DEMO / '+$scene.Stage) $page.Rows $script:UiSay '' -1 $scene.Mood -DefaultRows $page.DefaultRows
                    } else {Draw-DisplayPanel -Force}
                    $wasResizePaused=$resizePaused
                    $resizePaused=[bool]$script:UiDemoNeedsSpace
                    if ($paused -or $resizePaused) {$timer.Stop();$script:Clock.Stop()}
                    else {$timer.Start();$script:Clock.Start()}
                    $dirty=($wasResizePaused -ne $resizePaused)
                }
                # A key queued for the displayed scene takes precedence over
                # automatic advancement, including on the final scene.
                $keyAvailable=[Console]::KeyAvailable
                if ($keyAvailable) {
                    $key=[Console]::ReadKey($true)
                    if ($key.Key -eq [ConsoleKey]::Q) {return 'Exit'}
                    if ($key.Key -in [ConsoleKey]::B,[ConsoleKey]::Escape) {return}
                    if ($key.Key -eq [ConsoleKey]::Spacebar) {
                        $paused=-not $paused
                        if ($paused -or $resizePaused) {$timer.Stop();$script:Clock.Stop()} else {$timer.Start();$script:Clock.Start()}
                        $script:UiDemoPaused=$paused; $dirty=$true
                    }
                    elseif ($key.Key -in [ConsoleKey]::N,[ConsoleKey]::RightArrow,[ConsoleKey]::Enter) {
                        if ($pageIndex+1 -lt $pageCount) {$next=$index; $requestedPage=$pageIndex+1; $requestedAnchor=(Get-MioPreviewMenuPage $rows $requestedPage).Anchor}
                        break
                    }
                    elseif ($key.Key -in [ConsoleKey]::P,[ConsoleKey]::LeftArrow) {
                        if ($pageIndex -gt 0) {$next=$index; $requestedPage=$pageIndex-1; $requestedAnchor=(Get-MioPreviewMenuPage $rows $requestedPage).Anchor}
                        else {$next=[Math]::Max(0,$index-1); if ($index -gt 0) {$requestedPage=-1}}
                        break
                    }
                    elseif ($key.Key -eq [ConsoleKey]::R) {$next=0; $script:Clock.Restart();if ($paused) {$script:Clock.Stop()};break}
                    elseif ($key.Key -eq [ConsoleKey]::E) {Switch-DisplayEffect; $dirty=$true}
                }
                # Ignored keys and effect toggles must not postpone expiry
                # while a held key keeps the input queue nonempty.
                if (-not $paused -and -not $resizePaused -and $timer.ElapsedMilliseconds -ge $duration) {
                    if ($pageIndex+1 -lt $pageCount) {
                        $next=$index; $requestedPage=$pageIndex+1
                        # A queued effect toggle can change menu text before expiry.
                        $requestedAnchor=(Get-MioPreviewMenuPage @(Get-MioPreviewMenuRows $scene) $requestedPage).Anchor
                    }
                    break
                }
                if (-not $keyAvailable) {Wait-DisplayFrame 30}
            }
            # Carry the next page's text position across the geometry refresh
            # in Clear-DisplayPanel; numeric pages change when rows rewrap.
            Clear-DisplayPanel; $index=$next
        }
    } finally {
        Clear-DisplayPanel
        foreach ($name in $saved.Keys) {Set-Variable -Scope Script -Name $name -Value $saved[$name]}
    }
}

function Show-ClosingPanel([int]$RemovalFailures=0) {
    Complete-PreparationProgress
    $script:UiSystem='PREPARATION COMPLETE'; $script:UiGame='Prepared outputs await final verification'
    $script:UiStage='Preparation finished'; $script:UiDetail='Waiting for final verification and saving to DST.'; $script:UiPercent=100
    $script:UiMood='happy'; $script:UiSay='Files prepared. Waiting for final verification.'
    if ($script:Ok -eq 0) {
        $script:UiGame='No outputs prepared'
        $script:UiDetail=''
    }
    if ($script:Failed -gt 0) {$script:UiMood='oops'; $script:UiSay='Preparation finished with errors. Review the results.'}
    elseif ($RemovalFailures -gt 0) {$script:UiMood='oops'; $script:UiSay='Source cleanup needs attention. Review the warnings.'}
    elseif ($script:ReportProblem) {$script:UiMood='oops'; $script:UiSay='A temporary log or report could not be saved. Check warnings.'}
    elseif ($script:Ok -eq 0) {$script:UiMood='wait'; $script:UiSay='Source files are unchanged.'}
    Draw-DisplayPanel -Force
    # Leave the last panel visible above the summary instead of erasing it.
    $script:UiRows=0
}
