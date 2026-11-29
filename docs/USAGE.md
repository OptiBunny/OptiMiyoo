# OptiMiyoo user guide

## Menu guide

Open **`OptiMiyoo.bat`**. Type a number or letter, then press **Enter**.
Press **Enter** on its own to use the default shown at the prompt.

**Q** quits the app. **B** or **Esc** goes back to the previous screen;
at the main menu, they keep you there. Letters need **Enter** in selection
menus; on results screens, during demo playback, or while processing, these keys
work immediately.

In full-screen selection prompts, **Left/Right** moves the caret and
**Home/End** jumps to the start or end. **Backspace** deletes before the caret;
**Delete** deletes after it. Plain text prompts, including the SD path, accept
typing and **Backspace** at the end.

To create playlists or convert files, [prepare your games](#prepare-a-batch) first.
OptiMiyoo reads `SRC` and `DST` when you start a playlist or conversion batch.
Opening the menu, viewing the demo, and SD setup do not read your game files.

| Choose | Task |
| --- | --- |
| **S** | [Choose file types in Onion's game list](#sd-setup). |
| **C** | [C64 converter](#c64-converter-c). |
| **Z** | [ZX Spectrum converter](#zx-converter-z). |
| **1–9** | [Create playlists](#create-playlists) without converting disk images. |
| **D** | [Demo](#demo). |
| **E** | [Turn the CRT effect on or off](#crt-effect). |
| **Q** | [Exit](#exit). |

## Prepare a batch

Copy one system's games into the app's `SRC` folder, using ZIPs, a folder per game,
or individual files. Each ZIP is treated as one game, so include all its discs or tape sides.
Finished files go into `DST`.

To work in a separate folder, create `SRC` and `DST` inside it, then drag that
folder onto `OptiMiyoo.bat`.

## SD setup

Use **S** to enable or disable playlists, C64 tape files, and Atari Lynx `.lyx`
files in Onion's game list.

Connect the card to your PC, choose **S**, and enter its drive or main folder,
such as `E:\`. OptiMiyoo reads the existing `Emu` config files and shows which
of the listed file types are **On**, **Off**, or **Partly enabled**. A system is
**Unavailable** if its config is missing, unreadable, or invalid.

- Type **1**, then **Enter**, to turn all available systems on, or off if they are
  already all on.
- Type a system's number, then **Enter**, to toggle that system.
- Choose **A / Enter** to **Apply**, **B / Esc** to return to the SD path without
  saving, or **Q** to quit.

**On** adds the listed file types; **Off** removes them from the game list.
Other file types and the game files themselves stay unchanged. Setup does not
check, install, or switch emulator cores. The menu's support notes explain which
cores can use the enabled files.

After Apply, the results show what was enabled or disabled. **Already on/off**
means no change was needed. A partly enabled system stays as it was unless you
toggle it. Use **> / <** to page through long results, including verified backup
paths. **Enter / B / Esc** returns to the main menu; **Q** exits.
[Refresh Onion's game list](#copy-to-your-miyoo) after making changes.

To stop setup after choosing **Apply**, press **B / Esc** to return to the SD path,
or **Q** / **Ctrl+C** to exit. A config update already being saved may finish first.
Completed changes and backups remain; review the current settings before retrying.

Changed configs are backed up on the card before they are replaced, in a dated
folder such as `Backups/OptiMiyoo_2026-10-31-10-30-00/Emu`.

To restore a setting, use a **verified backup** listed in the results: copy its
`config.json` into the matching system folder under the card's `Emu` folder.
PlayStation's config folder is `Emu/PSX`; its games still go in `Roms/PS`.
If automatic restoration fails, the error names the config and verified backup
to restore, and reports how many earlier config updates remain in place.

## Convert disk images

After [preparing a batch](#prepare-a-batch), choose **C** or **Z**, then
[how to save the converted files](#choose-how-to-save).
These options convert files without creating playlists.

### C64 converter: C

Converts NIB/NBZ to G64. Existing G64 images are copied without conversion.

### ZX converter: Z

Converts IPF to DSK. Existing DSK images are copied without conversion.
Some IPF copy-protection details cannot be preserved in DSK.

### Make playlists after conversion

1. Create a [separate batch folder](#prepare-a-batch) with empty `SRC` and `DST` folders.
2. Copy the contents of the first batch's `DST` into the new `SRC`.
3. Drag the new batch folder onto `OptiMiyoo.bat`. Choose **2** for C64.
   For ZX Spectrum, choose **9** only if your installed core supports playlists;
   Onion's default Fuse build does not.

## Create playlists

[Prepare a batch](#prepare-a-batch) for one system and give each disc the same
game title followed by its disc number. For example, the two discs of a
PlayStation game called `Game` would look like this in `SRC`:

```text
Game (Disc 1).chd
Game (Disc 2).chd
```

1. Run `OptiMiyoo.bat` and choose the [system number](#systems-and-rom-folders).
   For the PlayStation example, choose **5**.
2. Choose [how to save single games and playlist media](#choose-how-to-save),
   then [what to do with the originals](#originals-and-existing-files).
3. Check `DST`. The example creates `Game.m3u` and a `.hidden` folder containing
   the two discs. Copy the playlist and the whole `.hidden` folder to `Roms/PS`
   on your SD card, then [refresh Onion's game list](#copy-to-your-miyoo).

A multi-disc or multi-side game gets one visible playlist. A single disc or
tape side stays visible on its own. Numbered system options keep the original
media formats. Use the [C64 or ZX converter](#convert-disk-images) for conversion.

The default Onion cores for **8: Amstrad CPC** (CrocoDS) and **9: ZX Spectrum**
(Fuse) cannot load playlists. Playback needs a compatible core. [SD setup](#sd-setup)
controls which file types appear in Onion's game list. ZX conversion remains
available through **Z**.

### Disc and tape names

Inside a folder named after the game, `Disc 1.chd` and `Disc 2.chd` also work,
as do names such as `(Disc 1).chd` and `(Disc 2).chd`.
For C64 tape sides, use `Game (Side A).tap` and `Game (Side B).tap`.

For bare letter labels, include a space, such as `Disc A.chd` or
`Tape A.tap`, or enclose the label in brackets. Compact numbers such as
`Disc1.chd` and the common `SideA.tap` / `SideB.tap` names also work.
Ordinary titles such as `Disco` and `Taper` stay separate games inside
collection folders. These disc-label rules also apply to conversion. Keep different
editions of the same game in separate batches.

### PlayStation CUE files

Keep CUE files, their tracks, and any matching SBI files together. A CUE file
and its tracks count as one disc.

For PlayStation CUEs, each `FILE` entry must name a file beside the CUE, such as
`FILE "Track.bin" BINARY`. The standard PCSX ReARMed core discards folders in
these entries, so OptiMiyoo refuses entries such as `Tracks/Track.bin`. Put the
CUE and its tracks together and update the entries before retrying. The game
folder itself can still be inside a collection. OptiMiyoo leaves the CUE and
track bytes unchanged.

Use UTF-8 for PlayStation CUEs. A UTF-8 byte-order mark is accepted before a
short blank line or an introductory metadata line such as `REM` or `TITLE`.
When a mark hides a command, save the CUE as UTF-8 without a byte-order mark
and retry. Preparation preserves the original CUE bytes.

Use uppercase `FILE` commands for PlayStation CUEs: PCSX ReARMed ignores
lowercase or mixed-case spellings such as `file` and `FiLe`. If refused, change
only the command to `FILE`, keeping the referenced filename spelling intact.

Indent `FILE` with ordinary spaces and put an ordinary space immediately after
the keyword. Tabs may follow that space before a quoted filename. Non-ASCII
spacing around the command can hide its track from the core; if refused, change
only the command spacing and keep every character inside the filename intact.

PlayStation CUE output names must use the lowercase `.cue` extension. PCSX
ReARMed can keep a `.CUE` or mixed-case descriptor selected as image data even
when it finds the referenced track. Auto preserves loose source spelling, and
extracted ZIP members keep their names. If refused, rename the descriptor's
extension to `.cue` and retry. Explicit rebuilding of loose sources already
produces `.cue` and remains available. Track filenames and CUE contents are
not changed by this check.

### Text encodings

CUE and playlist text must be valid UTF-8, or UTF-16/UTF-32 with a byte-order
mark. [PlayStation CUE files](#playstation-cue-files) specifically require UTF-8.
OptiMiyoo refuses invalid encoding without rewriting the original files.
An existing playlist with a UTF-8 byte-order mark cannot prove which output files
it owns, because some cores read that mark as part of the first filename. Use a
separate DST when such a playlist would need to authorize replacing existing output.
ZIP filenames declared as UTF-8 must also contain valid UTF-8.

### Playlist limits

All generated playlists are limited to 1 MiB of UTF-8 text and 16,383 entries.
For Amiga, Commodore 64 and VIC-20, the supported cores retain at most 20
entries, so OptiMiyoo refuses larger sets. Split oversized sets into smaller
groups; a refused set leaves its existing output unchanged.

PlayStation playlists support at most eight discs with PCSX ReARMed. Split
larger sets into smaller groups; OptiMiyoo refuses the whole oversized set,
keeps its originals and leaves its existing output unchanged.

MSX / MSX2 playlists support at most ten media entries with blueMSX; OptiMiyoo
refuses larger sets and keeps their originals and existing output.

Sega CD / Mega-CD playlists support up to eight discs with PicoDrive, the
default core on Onion 4.4.0 beta. Split larger sets into smaller groups.
OptiMiyoo keeps the originals and existing output when it refuses an oversized set.

### Systems and ROM folders

| # | System | Onion folder |
| --- | --- | --- |
| **1** | Amiga | `Roms/AMIGA` |
| **2** | Commodore 64 | `Roms/COMMODORE` |
| **3** | MS-DOS | `Roms/DOS` |
| **4** | MSX / MSX2 | `Roms/MSX` |
| **5** | PlayStation | `Roms/PS` |
| **6** | Sega CD / Mega-CD | `Roms/SEGACD` |
| **7** | VIC-20 | `Roms/VIC20` |
| **8** | Amstrad CPC | `Roms/CPC` |
| **9** | ZX Spectrum | `Roms/ZXS` |

## Choose how to save

C and Z ask once for the converted files. Numbered systems ask separately for:

1. **Single games:** how to save games with one disc or tape side, which stay visible.
2. **Playlist media:** how to store multi-disc or multi-side game files in `.hidden`.

The storage choices are:

| Choice | How the game files are saved |
| --- | --- |
| **1: Auto** | Keep ZIPs zipped and keep the same folder layout for other files. |
| **2: ZIPs** | One ZIP per game. |
| **3: Folders** | One folder per game. |
| **4: Loose files** | Individual files, without adding a game folder. |

The default depends on the system and the menu:

| Menu | Default |
| --- | --- |
| **Single games** | **4: Loose files** for PlayStation, Sega CD and Amstrad CPC; **2: ZIPs** for the others. |
| **Playlist media** | **2: ZIPs** for Amiga, C64 and VIC-20; **3: Folders** for the others. |
| **C / Z converted files** | **2: ZIPs**. |

For playlist media, **Auto** preserves the input layout inside `.hidden`.
The playlist file itself always stays outside `.hidden`, whichever storage
choice you make.

Playlists can point inside ZIPs with the standard Amiga, C64 and VIC-20 cores.
For the other systems, choose **Folders** or **Loose files** and check that
your core supports playlists. Follow the support notes shown beside ZIP choices.

For multi-disc ZIPs on Amiga, C64 and VIC-20, **Auto** requires the source
archive's extension to be lowercase `.zip`: the standard cores do not recognize
member references using `.ZIP` or `.Zip`. Choose **2: ZIPs** for a matching output
with the lowercase `.zip` extension, or rename the source extension before Auto.
Single-game ZIP names are unaffected.

For C64 and VIC-20 multi-disc ZIPs, selected member paths must use ASCII
characters. VICE replaces non-ASCII ZIP filename bytes with underscores, so the
playlist cannot find those members by their original names. Choose **3: Folders**
or **4: Loose files** to keep Unicode names, or rename the members to ASCII before
choosing ZIP storage. OptiMiyoo refuses the incompatible ZIP plan before writing
output; it does not rename your files.

For Amiga multi-disc ZIP playlists, use ASCII names for the selected discs and
their folders inside the archive. The PUAE core bundled with Onion OS replaces
non-ASCII filename bytes with underscores during extraction, even in UTF-8 ZIPs.
To keep the original names, choose **3: Folders** or **4: Loose files**.
NIB and NBZ members in C64 and VIC-20 multi-disc ZIPs must also be at the ZIP
root. VICE loses the subfolder path when selecting its converted image. Choose
**3: Folders** or **4: Loose files** for nested NIB/NBZ members, or move them to
the ZIP root before choosing ZIP storage. Other supported disk formats keep
their existing subfolder behavior.

C64 and VIC-20 ZIP-member playlists also need the archive folders that VICE
creates while unpacking. Missing or late folder entries can leave discs out of
the playlist. OptiMiyoo checks this before writing output. Choose **3: Folders**
or **4: Loose files**, or rebuild the ZIP with folder entries before their files.

Amiga input ZIPs that use ZIP64 end-directory records also need **3: Folders**
or **4: Loose files**, or rebuilding without ZIP64 before choosing ZIP storage.
The supported PUAE reader cannot open those directory records, even when the
archive is small. This applies to single games as well as multi-disc sets.
OptiMiyoo leaves the original archive unchanged.

For conversion, **Auto** keeps the input layout while converting the files.

After choosing storage, [choose what happens to the originals](#originals-and-existing-files)
to start processing.

## Originals and existing files

Choose **1: Keep originals** (default) to leave the files in `SRC`.
**2: Remove originals** deletes processed files from `SRC` after checking the
finished files in `DST`. Skipped or failed files are kept, as are files still
needed by a playlist that remains in `SRC`.

If a file or folder with the same name already exists in `DST`:

| Key | Action |
| --- | --- |
| **Y** | Overwrite the output shown |
| **N / Enter** | Keep the existing files and skip this output |
| **A** | Overwrite this and all later matches in the batch |
| **S** | Skip this and all later matches in the batch |

Overwriting a folder replaces all of its contents.
Use **> / <** to see more of the file list. **B / Esc** stops the batch and returns
to its output settings; **Q** stops the batch and quits. Neither choice overwrites
the displayed files.

### Results and stopping a batch

When processing finishes, review the saved, skipped, and failed outputs, along
with the counts of originals removed or kept. The CSV report and log are saved
beside `SRC` and `DST`; their paths appear in the results. **Enter / B / Esc**
returns to the main menu and **Q** exits. Long results use **> / <** to page
through the complete details and report paths. Filename spaces are retained
when result lines wrap. The final results replace the
preparation progress screen, including when no files were published.

If the results report incomplete cleanup of a previous output backup, the new
output was saved. Inspect the retained path before removing anything there: it
may contain files that OptiMiyoo could not safely delete, and it may no longer
contain the complete old output.

Cleanup warnings for temporary publication folders also include their locations
in the output details and saved reports, even if a job failed or was cancelled.
Review those locations before removing leftover files.

While preparing or processing a batch, **B / Esc** stops and returns to settings;
**Q** stops and quits. **Ctrl+C** also requests a stop and closes the app. An update
already being saved may finish first. Stopping does not undo completed work: saved
outputs stay saved, and originals already removed are not restored.

### Privacy and sharing reports

Reports and logs can include game filenames, local folder paths, and error details.
They stay in the batch folder; OptiMiyoo does not upload them for you. Before
sharing a report, log, or screenshot, review it for personal information and share
only the relevant details. Work from a copy when redacting a saved report.

Temporary processing files live under the app's `data/temp` folder. Warnings about
retained archive-helper files can appear when you close OptiMiyoo. If cleanup reports
retained files, keep them until you have checked the results and any
recovery instructions. SD config backups stay on the selected card in `Backups`.
These files can also contain private data; they are not part of a bug report by default.

## Copy to your Miyoo

Copy the contents of `DST`, including `.hidden` when present, to the system's
[ROM folder](#systems-and-rom-folders) on your SD card. For playlists, use
[SD setup](#sd-setup) if you have not already enabled the supported file types.

On the Miyoo, open **Games**, press **SELECT**, and choose
[**Refresh all roms**](https://onionui.github.io/docs/faq#i-have-added-new-roms-to-my-sd-card-why-are-the-games-not-showing-up).

### Swap discs

With a core that supports playlists, launch the playlist. When the game asks for
another disc, open
**RetroArch → Quick Menu → [Disc Control](https://docs.libretro.com/guides/disc-swapping/)**.
Eject the current disc, select the next image, and insert it.
C64 tapes may also need keyboard/load commands. DOSBox Pure also provides
[image selection in its start menu](https://docs.libretro.com/library/dosbox_pure/#mount-disc-images-from-inside-zip-files).

## Demo

Choose **D**, then **1** for a walkthrough of the menus, animations, and main
features. To see one topic, choose **2** for C64, **3** for ZX, **4** for playlists,
**5** for results and overwrite choices, **6** for the bunny animations, or
**7** for core support and SD setup. All progress and results are examples;
the demo does not change game or SD files.

During playback, keys work without Enter:

- **Space:** pause/resume.
- **Left / P:** previous screen. **Right / N / Enter:** next screen.
- **R:** restart the selected demo section.
- **E:** turn the CRT effect on or off.
- **B / Esc:** return to demo selection.
- **Q:** quit the app.

## CRT effect

At the main menu, choose **E** to turn the CRT effect on or off.

To turn off decorative animations as well, start the app from a terminal in its
folder with `.\OptiMiyoo.bat -NoAnimation`.

## Exit

In selection menus, press **Q**, then **Enter**, to quit. On results screens,
during a demo, or while processing files, press **Q** on its own. The app may
finish a file operation already in progress before closing.
