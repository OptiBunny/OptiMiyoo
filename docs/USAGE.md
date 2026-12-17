# OptiMiyoo user guide

## Menu guide

Open `OptiMiyoo.bat`, type a number or letter and press **Enter**. Press
**Enter** on its own to accept the default shown at the prompt.

| Task | Main menu |
| --- | --- |
| [Make a playlist and copy it to the Miyoo](#create-playlists) | **1–9** for the system. The walkthrough uses **5** for PlayStation. |
| [Convert C64 NIB or NBZ disks to G64](#c64-converter-c) | **C** |
| [Convert ZX Spectrum IPF disks to DSK](#zx-converter-z) | **Z** |
| [Show supported file types in Onion's game list](#sd-setup) | **S** |
| [Try the demo](#demo) | **D** |
| [Toggle the CRT effect](#crt-effect) | **E** |
| [Exit the app](#exit) | **Q** |

OptiMiyoo reads `SRC` and `DST` when you start a playlist or conversion batch.
You can open the menu, view the demo or set up the SD card before adding games.

**B** or **Esc** takes you back. At the main menu these keys keep you there.
In selection menus, type a letter and press **Enter**. During processing, demo
playback or results, control keys work immediately.

In full-screen selection prompts, **Left/Right** moves the caret, **Home/End**
jumps to either end, **Backspace** deletes before the caret and **Delete**
deletes after it. Plain text prompts, including the SD path, accept typing and
**Backspace** at the end.

## Prepare a batch

Copy one system's games into the app's `SRC` folder, using ZIPs, a folder per game,
or individual files. Each ZIP is treated as one game, so include all its discs or tape sides.
Finished files go into `DST`. Check the file extension if a disk is missing
from the batch. An invisible character in an extension can make it look like
a supported one. Check the actual format before renaming a copy.
OptiMiyoo rejects names that end in a space or a dot. A soft hyphen after
a dot counts as the last character, even if Windows hides it.

Double-click `OptiMiyoo.bat` to use the `SRC` and `DST` folders beside it.
If the launcher cannot select the install path, leave the original folder
intact. Extract the ZIP into a new empty folder with no square brackets
anywhere in its path. This warning concerns the location of the app.
A separate batch folder can still have brackets in its name.

When you switch systems, create a new batch folder with its own `SRC` and empty
`DST`. Put that system's games in its `SRC`, then drag the batch folder onto
`OptiMiyoo.bat` and choose the matching menu option. You can keep earlier batches
where they are.

## Create playlists

[Prepare a batch](#prepare-a-batch) for one system and give each disc the same
game title followed by its disc number. For example, the two discs of a
PlayStation game called `Game` would look like this in `SRC`. Start this
example with `DST` empty.

```text
Game (Disc 1).chd
Game (Disc 2).chd
```

1. [Open your batch](#prepare-a-batch) and choose the [system number](#systems-and-rom-folders).
   For the PlayStation example, choose **5**.
2. For this fresh PlayStation batch, press **Enter** at each of the next three
   prompts. This selects **Loose files** for single games, **Folders** for
   playlist media, and **Keep originals**. The single-game question appears
   even when both files are discs of the same game. See [storage choices](#choose-how-to-save)
   or [originals and existing files](#originals-and-existing-files) for other options.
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

If a set does not group or play as expected, check the [disc and tape names](#disc-and-tape-names),
[PlayStation CUE rules](#playstation-cue-files) and [playlist limits](#playlist-limits).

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

## Convert disk images

Choose the converter for your source format. To group the converted files for
disc swapping later, see [Make playlists after conversion](#make-playlists-after-conversion).

If a CUE in a ZIP points to a disk whose extension would change, conversion
stops to avoid leaving a broken reference. Keep the original ZIP. Prepare a
copy without the affected CUE and update the CUE to match the converted file
before using it. Preserve spaces in filenames, including nonbreaking spaces.

When a loose disk in `SRC` has only a label such as `(Disc 1).nib`, give it
a game title before choosing **ZIPs**, **Folders** or **Loose files**. Rename it
to `Game (Disc 1).nib` or put it in `SRC\Game\(Disc 1).nib`. Use the same
title for the other disks in that game. **Auto** keeps the original layout.

### C64 converter: C

1. [Prepare a batch](#prepare-a-batch) with C64 NIB or NBZ images in `SRC`,
   then open that batch and choose **C**.
2. For the default output, press **Enter** for **ZIPs**, then **Enter** for
   **Keep originals**. The converter saves one ZIP per game in `DST`, containing
   G64 images. Existing G64 images are copied.
3. To play on your Miyoo, copy the contents of `DST` to `Roms/COMMODORE` and
   [refresh Onion's game list](#copy-to-your-miyoo). For a multi-disc playlist,
   [start a second batch](#make-playlists-after-conversion).

### ZX converter: Z

1. [Prepare a batch](#prepare-a-batch) with ZX Spectrum IPF images in `SRC`,
   then open that batch and choose **Z**. Some IPF copy-protection details
   cannot be preserved in DSK.
2. For the default output, press **Enter** for **ZIPs**, then **Enter** for
   **Keep originals**. The converter saves one ZIP per game in `DST`, containing
   DSK images. Existing DSK images are copied.
3. Copy the contents of `DST` to `Roms/ZXS` and
   [refresh Onion's game list](#copy-to-your-miyoo). If your installed core
   supports playlists, you can also [make a playlist](#make-playlists-after-conversion)
   from these files. Onion's default Fuse core cannot load playlists.

### Make playlists after conversion

1. Create a [separate batch folder](#prepare-a-batch) with empty `SRC` and `DST` folders.
2. Copy the contents of the first batch's `DST` into the new `SRC`.
3. Drag the new batch folder onto `OptiMiyoo.bat`. Choose **2** for C64.
   For ZX Spectrum, choose **9** only if your installed core supports playlists;
   Onion's default Fuse build does not.

## Choose how to save

**C** and **Z** ask once how to save converted games. For a numbered system,
choose storage twice. The first prompt is for single games, which stay visible
in `DST`. The second is for multi-disc or multi-side games. Their media goes
in `.hidden` and their playlist stays visible above it.

| Storage choice | What goes in `DST` |
| --- | --- |
| **1** (Auto) | Preserve the input layout, including ZIPs. For conversions, save the converted files in that layout. |
| **2** (ZIPs) | One ZIP per game. |
| **3** (Folders) | One folder per game. |
| **4** (Loose files) | Individual files without an extra game folder. |

**Enter** accepts the default at each prompt.

| Prompt | Default |
| --- | --- |
| Single games | **Loose files** for PlayStation, Sega CD and Amstrad CPC. **ZIPs** for the other systems. |
| Playlist media | **ZIPs** for Amiga, C64 and VIC-20. **Folders** for the other systems. |
| Converted files (**C** or **Z**) | **ZIPs**. |

The standard Amiga, C64 and VIC-20 cores can load playlist media inside ZIPs.
For other systems, choose **Folders** or **Loose files** and check that your
core supports playlists. Read the support notes beside ZIP choices or see the
[ZIP rules for Amiga, C64 and VIC-20](#zip-compatibility).

Next, [choose whether to keep the originals](#originals-and-existing-files) to
start the batch.

## Originals and existing files

Choose **1: Keep originals** (default) to leave the files in `SRC`.
**2: Remove originals** deletes processed files from `SRC` after checking the
finished files in `DST`. Skipped or failed files are kept, as are files still
needed by a playlist that remains in `SRC`.

If a file or folder already exists in `DST`, OptiMiyoo checks whether it can
prepare that output before asking about replacement. For example, if the
destination folder differs only in capitalization, check the reported folder
name and correct the spelling before retrying.

Use these keys when OptiMiyoo asks about an existing output.

| Key | Action |
| --- | --- |
| **Y** | Overwrite the output shown |
| **N / Enter** | Keep the existing files and skip this output |
| **A** | Overwrite this and all later matches in the batch |
| **S** | Skip this and all later matches in the batch |

An approved folder overwrite replaces all of its contents. Even after **Y** or
**A**, OptiMiyoo checks for unrelated files and other playlists or CUE files
that use the same media. If it refuses the overwrite, leave the existing output
in place and run that game in a [separate batch](#prepare-a-batch) with an
empty `DST`.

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

If a ZIP and a loose disk set share a name, look for **ZIP input** or
**Loose media** in the result details, log, or CSV **Detail** column.
For example, `Game.zip` and `Game.zip.adf` can both appear as `Game.zip`.

If **Another CUE uses this output** appears after an overwrite fails, the
results, log and CSV name the CUE relative to `DST` when OptiMiyoo can verify
the reference. Keep the CUE and its tracks together. Choose a separate
destination for the new copy. A general failure message means the cause
could not be confirmed.

If the results say **Could not restore previous output from**, keep the backup
at the path in the warning. Check the report for the affected output and copy
the retained files to a separate recovery folder before trying again.

If the results report incomplete cleanup of a previous output backup, the new
output was saved. Inspect the retained path before removing anything there: it
may contain files that OptiMiyoo could not safely delete, and it may no longer
contain the complete old output.

Cleanup warnings for temporary publication folders also include their locations
in the output details and saved reports, even if a job failed or was cancelled.
Review those locations before removing leftover files.

To stop a batch and return to its settings, press **B / Esc**. To stop and
quit, press **Q** or **Ctrl+C**. A file already being saved may finish first.
OptiMiyoo checks for a stop request while reading ZIPs and verifying files.
If removal of a group of related originals has started, that group can finish
before the batch stops. Saved outputs stay in `DST`. Stopping cannot restore
originals already removed.

If the results screen appears, check the saved files and the counts of
originals removed or kept. Use **> / <** to find the report and log paths.
Press **Enter** to continue to the destination shown at the bottom. If you
asked to quit or the batch failed, this closes the app.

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

Wait for **Batch results** and check the published count. A successful playlist
batch shows the system's ROM folder after verification. If nothing was published,
there is nothing new to copy. If any games were skipped or failed, check the
report before copying files. Older outputs may still be in `DST`.

Copy this batch's `DST` contents, including `.hidden` when present, to that system's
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

## SD setup

Use **S** to enable or disable playlists, C64 tape files, and Atari Lynx `.lyx`
files in Onion's game list.

Connect the card to your PC, choose **S**, and enter its drive or main folder,
such as `E:\`. OptiMiyoo reads the existing `Emu` config files and shows which
of the listed file types are **On**, **Off**, or **Partly enabled**. A system is
**Unavailable** if its config is missing, invalid, or locked by another app
when OptiMiyoo tries to open it. An **Unfiltered** config already allows all
file types and is left as it is.

If a config opens but reading it fails, setup stops before showing the list.
No settings have changed. Close any apps using the card, check the connection
and try **S** again.

- Type **1**, then **Enter**, to request **On** for all available systems. If
  all are already on or selected to turn on, it requests **Off** instead.
- Type a system's number, then **Enter**, to toggle that system.
- Choose **A / Enter** to **Apply**, **B / Esc** to return to the SD path without
  saving, or **Q** to quit.

**On** adds the listed file types. **Off** removes them from the game list.
The checklist keeps the original setting if **On** would make the config
larger than 1 MiB or **Off** would leave the filter empty. If a system must stay
on and every box is still checked, **1** can turn off the other systems.
Check the boxes again before you apply the changes.

Other file types and the game files themselves stay unchanged. Setup does not
check, install, or switch emulator cores. The menu's support notes explain which
cores can use the enabled files.

After **Apply**, check each system in the results. **Already on/off** means
no change was needed. If a line says **Retry setup**, the requested change
didn't take effect. Reopen setup, check the current setting and select the
change again for that system. A partly enabled system stays as it was unless
you toggle it.

Use **> / <** to page through long results, including verified backup paths.
**Enter / B / Esc** returns to the main menu. **Q** exits.
[Refresh Onion's game list](#copy-to-your-miyoo) after making changes.

To stop setup after choosing **Apply**, press **B / Esc** to return to the SD
path or **Q** / **Ctrl+C** to exit. An update already being saved may finish
first. Completed changes and backups remain on the card.

If you stop setup after a change, backup or failed save, review the results.
Use **> / <** to find the backup paths. The bottom of the screen shows where
**Enter** takes you. After **B / Esc**, you can return to the SD path if no
save failed. If you asked to quit or a save failed during the interrupted run,
**Enter** closes the app. Check the current settings before retrying.

If the menu shows **SD setup failed**, use **> / <** to read the full error
and note the backup paths before closing the app. If input stops working during
a save, check how many updates finished before you retry. A failed backup can leave
an incomplete file. Restore only from a copy listed as verified.

### Restore an SD configuration

Changed configs are backed up on the card before they are replaced, in a dated
folder such as `Backups/OptiMiyoo_2026-10-31-10-30-00/Emu`.

To restore a setting, use a **verified backup** listed in the results: copy its
`config.json` into the matching system folder under the card's `Emu` folder.
PlayStation's config folder is `Emu/PSX`; its games still go in `Roms/PS`.
If automatic restoration fails, the error names the config and verified backup
to restore, and reports how many earlier config updates remain in place.

## File and core reference

### Disc and tape names

Inside a folder named after the game, `Disc 1.chd` and `Disc 2.chd` also work,
as do names such as `(Disc 1).chd` and `(Disc 2).chd`.
For C64 tape sides, use `Game (Side A).tap` and `Game (Side B).tap`.
Inside a game folder or ZIP, you can also pair `Tape 1 (Side A).tap`
with `(Tape 1) Side B.tap`. For lettered tapes, `(TapeA) Side A.tap` and
`(TapeA) Side B.tap` form a pair too. Keep each tape and side combination
unique.

If a game title ends in a nonbreaking space (U+00A0) or a next-line
character (U+0085), Windows PowerShell can drop that character from
the folder name. OptiMiyoo keeps the originals for that game and skips
playlist generation or conversion to folders. Rename the game to retry.
For conversion, you can also choose ZIP storage.

If conversion puts `Game (Disc 1).g64` and `Disc 2.g64` at the top level
of `Game.zip`, keep the ZIP name so the playlist can match both discs.
Match the spacing in the game title exactly, including repeated spaces.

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

PCSX ReARMed reads up to 255 bytes at a time. A long line can split a track
name or make part of a comment look like a new command. If OptiMiyoo reports
a record boundary, shorten the line in a copy of the CUE. Remove unnecessary
spaces or shorten the track filename and update the matching `FILE` entry.
One character can take several bytes in UTF-8.

Save PlayStation CUEs with Windows (CRLF) or Unix (LF) line endings. Old Mac
(CR) endings can hide a track from the core. If your CUE uses `PREGAP`, use
uppercase and ordinary spaces, for example `PREGAP 00:02:00`.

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

OptiMiyoo limits generated playlists to 1 MiB of UTF-8 text and 16,383 entries.
Some Onion cores have lower limits.

| System | Maximum discs or media entries per playlist |
| --- | --- |
| Amiga, Commodore 64, VIC-20 | 20 |
| PlayStation with PCSX ReARMed | 8 |
| MSX / MSX2 with blueMSX | 10 |
| Sega CD / Mega-CD with PicoDrive (default in Onion 4.4.0 beta) | 8 |

Split a set that exceeds a limit into smaller playlists. OptiMiyoo refuses the
oversized set and preserves its originals and existing output.

### ZIP compatibility

For **Amiga, C64 and VIC-20** multi-disc ZIPs, **Auto** needs a lowercase
`.zip` extension. The standard cores cannot open playlist references to
members of `.ZIP` or `.Zip` archives. Rename the source extension or choose
**2** (ZIPs) to produce the lowercase extension. This rule applies only to
multi-disc ZIPs.

**Amiga (PUAE)**

- Use ASCII filenames for selected discs and their folders inside a multi-disc
  ZIP. PUAE replaces non-ASCII filename bytes with underscores during extraction,
  including in UTF-8 ZIPs. Choose **Folders** or **Loose files** to keep the names.
- For single games or multi-disc sets in a ZIP with ZIP64 end-directory records,
  choose **Folders** or **Loose files**, or rebuild the archive without ZIP64.
  PUAE cannot read those records even in a small archive. The source stays intact.

**C64 and VIC-20 (VICE)**

- Use ASCII for selected member paths in multi-disc ZIPs. VICE replaces non-ASCII
  filename bytes with underscores, so a playlist can lose track of the disc.
  OptiMiyoo refuses the incompatible plan before writing output. Choose **Folders**
  or **Loose files** to keep the names, or rename the members before choosing ZIP
  storage.
- Put NIB and NBZ members at the root of a multi-disc ZIP. VICE loses the
  subfolder path when selecting the converted image. For nested NIB/NBZ files,
  move them to the archive root or choose **Folders** or **Loose files**.
  Other supported disk formats can keep their subfolders.
- Include each folder entry before its files in the ZIP. VICE needs these
  entries to create folders during extraction. Missing or late folder entries
  can leave discs out of a playlist. OptiMiyoo checks before writing output.
  Rebuild the ZIP with those entries or choose **Folders** or **Loose files**.

## Demo

Choose **D** at the main menu. Press **Enter** for the full walkthrough
or choose a section by number. The demo uses sample games and SD settings
and leaves your files alone.

| Choice | What you'll see |
| --- | --- |
| **1** | The full walkthrough, from the main menu to the animation gallery. |
| **2** | Converting C64 NIB/NBZ disks to G64 and choosing what to do with the originals. |
| **3** | Converting ZX Spectrum IPF disks to DSK and keeping existing DSK files. |
| **4** | Single games, playlist storage, disc order and how mixed tape labels sort side A before side B. |
| **5** | A three-game batch with a skip and a missing track, a successful retry, and a separate overwrite blocked by another CUE. |
| **6** | The bunny animation gallery. |
| **7** | Core support, SD settings that can't change, verified backups and stopping during a save. |

The **Total** bar tracks your place in the walkthrough. The queue counts
and time estimates in **5** belong to the example batch. A skipped or failed
set counts as finished. Check **Published** to see how many outputs reached
`DST`.

During playback, use these keys without pressing Enter.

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
