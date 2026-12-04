# OptiMiyoo

Create multi-disc playlists or convert C64 and ZX Spectrum disk images for
**Onion OS on Miyoo Mini Plus**.

**Development version: 0.9.0.**

[**Download development ZIP for Windows**](https://github.com/OptiBunny/OptiMiyoo/archive/refs/heads/main.zip)
· [**User guide**](docs/USAGE.md)

![Animated OptiMiyoo terminal interface](assets/preview.gif)

## Quick start

**Windows 10 (1809+) / 11 · 64-bit (x64) · Windows PowerShell 5.1**

1. Extract the whole development ZIP to a writable folder with a short path on
   a local NTFS drive. Open the extracted folder that contains `OptiMiyoo.bat`,
   `SRC` and `DST`.
2. Copy [one system's games](docs/USAGE.md#prepare-a-batch) into `SRC`.
3. Run **`OptiMiyoo.bat`**. For a [playlist](docs/USAGE.md#create-playlists),
   choose the system number (for example, **5** for PlayStation). To convert
   disk images, choose **C** for [C64](docs/USAGE.md#c64-converter-c) or
   **Z** for [ZX Spectrum](docs/USAGE.md#zx-converter-z).
4. Choose [how to save the files](docs/USAGE.md#choose-how-to-save), then what
   to do with the originals. Originals are kept by default.
5. Copy the contents of `DST`, including `.hidden` when present, into the
   system's [ROM folder](docs/USAGE.md#systems-and-rom-folders) on your SD card.
   For example, a two-disc PlayStation game produces a visible `.m3u` playlist
   and media in `.hidden`. Copy both to `Roms/PS`, then
   [refresh Onion's game list](docs/USAGE.md#copy-to-your-miyoo).
   When you switch systems, [start a separate batch](docs/USAGE.md#prepare-a-batch).

If playlists or other supported file types are missing from Onion's game list,
connect the card to your PC, choose **S** for [SD setup](docs/USAGE.md#sd-setup),
enable the entries you need and choose **Apply**. Onion's default Amstrad CPC
and ZX Spectrum cores cannot play playlists. ZX disk conversion with **Z** is
still available.

Choose **D** for a [demo](docs/USAGE.md#demo) showcasing the menus, animations,
and main features. The demo does not change game or SD files.

## Credits and disclosure

Converter tools are included; ROMs, BIOS files, and Onion cores are not.

AI disclosure: OptiMiyoo is almost entirely vibe-coded. Most of the project’s own code, tests, and documentation were generated and revised by AI. Use it at your own risk.

Bundled third-party tools and data have their own authors and licenses.

[NIBTools](https://github.com/rittwage/nibtools) ·
[HxC Floppy Emulator](https://github.com/jfdelnero/HxCFloppyEmulator) ·
[CAPSIMG](https://github.com/FrodeSolheim/capsimg) ·
[GCC / MinGW-w64 runtimes from MSYS2](https://github.com/msys2/MINGW-packages) ·
[Unicode character data](third_party/unicode/SOURCE.txt)

CAPSIMG's included license restricts commercial use.
See [third-party licenses and source details](third_party/README.md).
