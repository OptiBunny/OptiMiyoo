# OptiMiyoo security model

Last reviewed: 2026-11-01.

This model covers the Windows desktop application: playlist creation, C64 and
ZX Spectrum conversion, Onion SD setup, and their shared runtime. It describes
existing controls, the properties security reviews should preserve, and known
limits. It is not a security certification or a list of confirmed vulnerabilities.
Update it when a change alters inputs, execution privileges, or file authority.

## Assets and security goals

| Asset | Required protection |
| --- | --- |
| Original games in `SRC`, including CUE tracks and playlist dependencies | Preserve bytes unless the user selects Remove and the parent verifies the affected source set and its published outputs. |
| Existing `DST` games, playlists, and unrelated files | Replace only planned, owned output with appropriate overwrite authority; preserve unrelated content and references. |
| Host files, credentials, and application installation | Untrusted data and confined workers must not acquire arbitrary host read, write, delete, or command execution authority. |
| SD-card configs, games, and backups | Apply only selected file-type settings; preserve other settings and game files; verify backups before replacing configs. |
| User decisions and result reports | Take consequential choices in the trusted parent; do not treat worker text or claimed success as authorization or verified results. |
| Host availability | Bound hostile parsing, subprocesses, IPC, and resource use; fail safely when limits or filesystem checks fail. |

## Attacker model and assumptions

An attacker can supply a game ZIP, disk image, CUE/playlist descriptor, filename,
directory layout, or SD-card config that a user chooses to process. Selecting a
file does not make its contents trustworthy. Existing destination files and
references also require validation. Consider changes to these filesystem trees
between inspection and use, including links, renames, and replacement files.

Assume a parser exploit can give an attacker control of a confined application,
archive, or native-converter worker. Such a worker can forge requests, diagnostics,
completion claims, and proposed outputs. The parent must independently establish
the authority and evidence needed for every host-side effect.

The installed application, system profiles, bundled executables and DLLs, and
Windows/PowerShell/.NET are trusted distribution and platform inputs. Parent
planning helpers, validators, native interop, and prompt code are all part of
the trusted computing base, even when the same helper is also used in a worker.
The parent runs with the launching account's authority. The application and its
scratch area require ordinary folders on a writable local NTFS drive.

This model does not claim protection against a compromised parent or installation,
an administrator/kernel attacker, or an account already able to replace trusted
code. Filesystem race defenses still matter within the supported workflow;
these exclusions do not excuse a path escape caused by malicious input data.
Emulator execution on the Miyoo and manual copying of output are outside the
application's isolation boundary. There is no hosted service or remote-user
authentication boundary in this application.

## Data flow and trust boundaries

1. **Launch and staging.** The trusted launcher starts the parent coordinator.
   Its local command environment enables the required CMD extensions and clears
   any inherited `ERRORLEVEL` variable, so exit status comes from the child process.
   These changes end with the batch launcher and do not change the caller's settings.
   The parent stages a fixed list of installed scripts and literal compiled
   helpers, including the fixed Unicode text-editing helper. The staged helper
   compilation entry point refuses additional source; parent-owned prompts may
   initialize that helper through the existing installed-code compiler path.
   Compiled work-directory literals escape Unicode line separators and control
   characters without changing the path or its confinement scope. Application
   scratch lives under `data/temp`; process-local temporary environment changes
   are restored when the scope closes. The entry caller receives cleanup ownership
   before redirection starts, so an interrupted return cannot strand process
   TEMP/TMP or the temporary-directory lease.
2. **Application worker.** Menus and processing scripts run in a fresh,
   zero-capability Windows AppContainer. Staged code/control files are read-only
   to the worker; its disposable work area is writable. Original `SRC`/`DST`
   authority remains with the parent. The child communicates through bounded RPC.
3. **Archive and converter workers.** The parent brokers fixed archive operations
   and native tools into separate sandboxes. Workers process staged bytes and
   return data. They do not select arbitrary host commands or publication paths.
4. **Output publication.** After application-worker shutdown, the parent checks
   proposed outputs against its plan, source snapshots, ownership checks, and
   receipts. Accepted bytes pass through private publication staging into `DST`.
   Only then can eligible originals be removed under the selected policy.
5. **SD setup.** The parent captures selected config files and the user's
   Keep/On/Off intentions, computes the permitted changes, and verifies the
   isolated updater's results before writing the card and its backups.
6. **Display and reports.** Worker display is untrusted. The parent owns policy
   prompts, final result records, and the CSV/log files beside `SRC` and `DST`.

## Controls and review invariants

### Isolation and broker authority

The application process starts suspended, enters a constrained Windows Job
Object, and has its AppContainer token verified before execution resumes.
It receives a rebuilt environment, restricted pipe handles, and child-process
restrictions. Failure to establish isolation must stop the operation, without
an unconstrained fallback. Application sessions, native jobs, and archive helper
scratch roots retain an exclusive native creation claim through staging and use.
Cleanup releases the claim, then verifies its recorded identity before deletion;
it must not adopt a replacement directory after startup failure or cancellation. Defaults include 1 GiB of memory and 1,800 CPU seconds;
the latter is not a wall-clock timeout.

ACL construction releases temporary Windows identity handles after capturing
the current user's SID. Preparation and completion cancellation callbacks capture
only their session and check function, avoiding closure chains that retain earlier
job, receipt, and result metadata across batches.

Broker startup transfers cleanup to the parent before returning the registered
snapshot. If startup fails before that handoff, the startup path cleans up its
partial registration.

Menu-only sessions have no collection broker or native-job broker. They can ask
for a parent-owned policy choice, hand off that matching selection, choose SD
setup, or change the display preference. An accepted processing handoff stops
the menu worker before the parent creates a fresh session and snapshots `SRC`
and `DST`. Collection staging never runs alongside that menu worker. The new
processing worker receives the independently planned batch; the original root
and source policy remain parent-owned. Opening menus or using SD setup does not
require readable game collections. During approved batch preparation, the parent
polls cancellation through both collection inventories, path checks, and file-copy
chunks. Cancellation stops preparation before any processing worker starts or
output is published; the session retains uncertain files if safe cleanup fails.
Snapshot copy cleanup releases hashing and original read leases even if closing
the staged output fails. Borrowed source leases retain caller ownership and are
rewound after use.

RPC has an operation allowlist, bounded frames and JSON depth, request sequencing,
and time limits for incomplete messages. Batch policy grants must match the
approved operation, system, and storage selection. Job, conflict, task, and batch
identifiers must refer to live parent-owned state. A worker must not manufacture
overwrite consent, select host deletion targets, or supply executable code.

Native jobs use fixed installed executables, runtime files, and argument patterns.
The parent binds allowed tools to the batch operation. NIBTools and HxC x64 use
Low Privilege AppContainer (LPAC); HxC x86 uses regular AppContainer. All use
zero capability SIDs, process/resource limits, and independent wall timers.
Keep these distinct isolation modes explicit when reviewing fallback paths.

Converter runtime budgets exclude input validation, hashing and sandbox staging.
The broker starts its elapsed watchdog after native startup and retains the
native timer's expiry result when the child exits. A completed child is not
reclassified as timed out merely because a broker or NIB caller polls it late;
running-child deadlines, diagnostic limits and output checks still apply.

The parent retains at most 200,000 successful native conversion receipts per
session. This allows retry headroom above the 100,000 planned output-member
limit, including members inside ZIPs. A full receipt store refuses another
conversion before startup and refuses output acceptance before hashing or export.
Polling a completed task does not add another receipt. Informational native
requests do not produce conversion receipts.

Regular AppContainer is not LPAC, and neither is a hermetic virtual machine.
Resources accessible under Windows policy may remain accessible; do not infer
that only OptiMiyoo's staged paths can ever be read. Workers receive no network
capabilities, but the parent itself is not sandboxed by these worker controls.

### Hostile media, archives, and descriptors

ZIP metadata is inspected and bounded before creating the full entry collection.
Separate media/floppy budgets bound entry counts, metadata, individual files,
and expanded totals. Decompression also checks actual lengths and CRCs. A high
compression ratio alone is not rejected because valid disk images can compress
well. Review both declared sizes and actual expansion against
[the archive limits](app/shared/archive_limits.ps1).

Archive payload workers write numbered temporary files, not paths taken from
member names. The parent validates reports and rehashes payloads before import.
Member validation rejects traversal, rooted/stream syntax, reserved names,
case-insensitive collisions, and file/directory overlaps, including empty-directory
paths. Central-directory member names marked as UTF-8 are strictly checked before
entry materialization; malformed bytes cannot become replacement characters in
member identity. Legacy names without that flag retain their existing decoding.
Derived game paths and CUE/playlist references must remain within their
permitted roots and agree with the planned media and output layout.

Before accepting an archive helper result, the parent checks the native job's
recorded wall-time flag. An observed timeout remains a failure even when the
process returned zero. This preserves the separate broker request-age limit and
does not replace report, payload, or ownership validation.
Game and collection components are treated as hidden only when their first
character is the literal ASCII period. Unicode prefixes remain filename data;
earlier relative-path and component-name validation remains required.

Archive payload import releases its destination-parent directory lease even
when an output write and the subsequent stream close both fail. This cleanup
does not turn an incomplete import into a successful result.

Archive manifests, broker collection inventories and output member maps, parent
source-ownership records, destination directory indexes, and conversion/playlist
descriptor caches use ordinal, case-insensitive identity. Playlist Auto member
maps, preserved playlist destination maps, copied loose-file manifests and worker
source hashes use the same identity. Conversion archive-member maps and ZIP/folder
staging manifests also keep distinct ordinal names. Conversion ZIP entry cleanup
closes the converted input stream even if finalizing compressed output fails.
CUE `FILE` command matching uses ASCII letter case independently of the host
culture. This recognition preserves the literal captured filenames.
Unquoted CUE filename fields use ASCII separators; non-ASCII whitespace remains
part of the literal filename.
PlayStation media discovery refuses CUE FILE references containing directories:
the standard PCSX ReARMed reader strips those directories and can select another
file beside the CUE. This applies to loose and archived source CUEs before a
successful output plan. It preserves basename references in nested game folders
and leaves generic CUE dependency/ownership parsing unchanged. Descriptors and
track names are never rewritten or flattened to pass this check.
PlayStation preparation requires UTF-8. A UTF-8 BOM is safe on a complete
initial blank or recognized metadata line that fits in the core's 255-byte
read. The core ignores that physical line, so subsequent commands retain their
original boundaries. A BOM on a command can hide a track reference. The guard
refuses other marked layouts and avoids relying on a same-stem image fallback.
For longer lines the reader checks UTF-8 byte boundaries for split filenames,
split track commands and continuations that could introduce a new command,
including inside a comment. That check uses byte offsets without rewriting names.
The PS reader checks the original prefix in
one owned read-only file stream or bounded sandbox-returned ZIP byte stream,
then rewinds that same stream for strict decoding. It does not infer encoding
from the generic decoded ZIP cache. Other-system CUE parsing and generic
foreign-reference/ownership readers retain UTF-8 and BOM UTF-16/UTF-32 support.
After strict decoding, the PS-only reader also refuses recognized ASCII FILE
command tokens whose spelling is not exactly `FILE`. The core ignores other
letter cases, which can leave the CUE selected as image data. Both PS discovery
routes apply this guard before accepting media; generic command matching and
other systems stay unchanged. The check preserves text and filename spelling
and does not claim complete CUE grammar validation.
The PS reader also checks recognized FILE command spacing against the core's
literal-space token boundary: indentation and the first separator after FILE
must use ordinary spaces. Before an opening filename quote, only ASCII
whitespace is accepted. This conservatively avoids byte-parser mismatches while
retaining ordinary-space-plus-tab separators, literal Unicode filename bytes,
and whitespace after a closing quote. Generic dependency/ownership parsing
and other systems keep their existing whitespace rules. No descriptor is
rewritten, and the earlier BOM and command-case refusals retain precedence.
PlayStation output planning requires selected CUE filenames to end in literal
lowercase `.cue`. The pinned core's DATA-handle replacement checks that spelling
case-sensitively even when descriptor lookup succeeds. The guard checks physical
source filenames for Auto loose preservation and selected media names for other
layouts, retaining the existing lowercase extension produced when loose inputs
are explicitly rebuilt. It checks selected descriptors rather than unrelated
content names, refuses the complete plan before writes, and does not rename or
rewrite source files. Other systems and the separate descriptor-text guards are
unchanged. Core gameplay and filesystem compatibility are not established by
this admission rule.
Exact CUE component spelling
uses ordinal case-sensitive comparison. Linguistic
equality must not merge distinct Windows filenames, including composed and
decomposed Unicode spellings. Newly
discovered CUE/playlist files require their own reference check; a cache entry for
another spelling cannot authorize replacement of files they reference. These
ownership checks also prevent an existing playlist's reference to one Unicode
spelling from authorizing replacement or retirement of another. These identity
checks do not override conservative media-group ambiguity checks;
ambiguous loose titles can still be refused while unrelated jobs proceed. Auto
conversion preserves distinct ordinal input paths and uses ordinal output-conflict
indexes; it does not infer groups from loose titles. Refused groups also retain
every distinct ordinal source path in ownership and kept-original accounting.
Archive playlist ordering keeps natural disk-number sorting and uses an ordinal
final tie-breaker for linguistically equal filenames, so the parent and its
PowerShell 5.1 worker produce the same playlist bytes for those names.

Disc/disk/side label tokens use culture-invariant case matching in playlist
and conversion planning. Bare-label recognition does not depend on the host
language; ordinary-title guards and original source path spelling are preserved.

Playlist dependency checks consider representable literal, right-trimmed, and
fully trimmed spellings under both ASCII and Unicode whitespace rules. Removing
ASCII padding must not erase an adjacent literal non-ASCII space from a filename.
A space before `#` can belong to a filename; it does not make the original line a
comment. Whitespace and archive-member interpretations share the same bounded
candidate budget. Generated
playlist text is checked before plan acceptance or destination writes against the
numbered-playlist reader's 1 MiB byte limit and 16,384 split-line limit, including
its final newline. Oversized sets cannot create output that this reader cannot
reopen.
For profiles with supported ZIP-member playlists, multi-disc Auto planning also
requires a preserved archive name ending in ordinal lowercase `.zip`. The
standard core readers recognize that exact archive-member marker. An incompatible
name is refused before a write plan succeeds; explicit ZIP storage supplies its
existing lowercase output name without changing Auto's filename-preservation
contract. Single-game ZIPs and retained ownership candidates are unchanged.
The parent and worker also refuse more than twenty media entries in
Amiga, C64 and VIC-20 playlist plans: their supported PUAE/VICE disk-control
storage cannot retain later entries. This whole-set refusal happens before
plan acceptance or publication; it does not truncate the playlist or change
the generic descriptor-reader limits.
Multi-disc ZIP plans for COMMODORE and VIC20 require ASCII selected member
paths. VICE replaces non-ASCII bytes while extracting ZIP entries but retains
the original explicit member selectors. The planner refuses that mismatch before
accepting writes; it does not normalize names or change archive bytes. Folder
and loose-file plans preserve Unicode names. This family-specific restriction
does not change generic ZIP decoding or single-game plans.
PlayStation plans likewise refuse more than eight media entries, matching
the supported PCSX ReARMed disk-control capacity. The check follows the
generic text budget and refuses the whole set before plan acceptance.
For AMIGA multi-disc input ZIPs kept zipped, media admission also compares each
selected decoded member's ASCII name with the central-directory bytes. The Onion
OS PUAE core rewrites non-ASCII filename bytes to underscores during extraction.
The output planner applies the same ASCII limit to selected disc names when
creating a new ZIP playlist. Unselected side files and extraction layouts retain
their existing decoding.
The same multi-disc VICE ZIP boundary refuses selected nested NIB/NBZ members,
including mixed-case extensions. VICE writes the converted G64 in the member
subfolder but resolves only its basename afterward. This check precedes accepted
writes and preserves archive bytes; root-level NIB/NBZ, other disk formats,
folder and loose-file plans retain their existing behavior.
MSX plans refuse more than ten media entries to match blueMSX's disk-control
capacity, after the generic text budget and before plan acceptance.
For existing multi-disc VICE ZIPs in Auto/ZIP storage, metadata validation also
checks literal directory creation in central-directory order. The first selected
member needs its parent when visited; later selected members need their parents
by the end of that first extraction pass. Recursive directory records establish
ancestors, and later M3U lines may retry extraction. Incompatible name diagnostics
retain precedence. The guard does not extract, rewrite or reorder the archive;
other profiles, extracted layouts and single-game plans remain unchanged.
AMIGA input ZIPs kept zipped also require classic end-directory records: the
supported PUAE reader does not interpret ZIP64 end records or their locator.
Media admission refuses those structures for both single and multi-disc games,
including redundant ZIP64 end records whose ordinary fields fit in 32 bits.
Generic ZIP64 validation and extraction layouts retain their existing behavior.
This consumer check does not change per-entry ZIP64 extra-field handling or
certify other ZIP64 combinations, generated archives or different core builds.

The [Sega CD launcher](https://github.com/OnionUI/Onion/blob/07505ea58c7bba698d6b9220ff43946a43cac76b/static/packages/Emu/Sega%20-%20CD%20(PicoDrive)/Emu/SEGACD/launch.sh) in Onion 4.4.0-beta-20260120 uses PicoDrive.
Its [playlist reader](https://github.com/libretro/picodrive/blob/688c90d5bd017d21b9bcee99a4aa83c5224711a0/platform/libretro/libretro.c#L1330) stops after filling its [eight slots](https://github.com/libretro/picodrive/blob/688c90d5bd017d21b9bcee99a4aa83c5224711a0/platform/libretro/libretro.c#L1030).
Sega CD planning refuses the entire set above eight entries before publication.

Bounded descriptor readers decode UTF-8 or BOM-marked UTF-16/UTF-32 strictly.
Malformed bytes cannot become replacement characters that identify another file;
valid replacement characters and original descriptor bytes remain unchanged.
Supplied conversion playlists check the media path before a `|` display label
against renamed inputs. A label cannot conceal a reference whose extension will
change; the descriptor and input archive remain unchanged when refused.

A leading UTF-8 byte-order mark is also a possible literal filename character
for byte-oriented playlist consumers. Dependency guards retain both first-record
interpretations, even before an empty or comment record, within the same line and
descriptor candidate budgets. Cached descriptor text retains this provenance.
Comment and rooted-path prefix checks, and derived filename suffix checks, use
ordinal comparison so literal marker characters do not disappear during path
classification. Relative M3U references use literal path combination before
full-path normalization. This expansion only protects dependencies; it cannot
grant ownership. A playlist with a UTF-8 preamble cannot establish ownership for
replacement or retirement of existing output. Generic decoding and original
descriptor bytes stay unchanged; UTF-16/UTF-32 preambles and later literal markers
are not expanded this way.

NIB/NBZ decoding validates bounded input and expanded sizes, track tables, and
supported track numbers before native conversion. The trusted parent independently
validates the bytes from its held input stream. Declared track 85 is refused
because the bundled converter does not process it; the whole input is retained
instead of silently dropping that track. These checks do not prove faithful
conversion. ZX preflight copies the selected image from the prepared group
into a bounded scratch file. A ZIP member comes from the group's isolated
extraction. IPF validation streams
record lengths and CRCs, including DATA payload bounds and supplied checksums,
from a held input stream before HxC inspection or conversion. The trusted native
broker independently applies the same checks, so a worker cannot skip input
integrity validation. Every IMGE/TRCK descriptor must have a nonzero identifier
with a matching DATA record, in either order. Before that identifier has any
DATA, another descriptor cannot replace its pending track with a different
cylinder or head. Sequential identifier reuse after DATA and same-coordinate
descriptor updates retain their existing handling. Missing or ambiguous pending
references stop the whole input before a converter can silently drop a track.
At most 65,536 distinct nonzero identifiers are retained in an ordered map with worst-case logarithmic
lookup, avoiding attacker-chosen hash-collision chains. This is a bookkeeping
limit, not a maximum numeric identifier. When INFO is present, its final cylinder
and head bounds must include every recorded IMGE/TRCK coordinate; otherwise the
bundled converter can omit a complete track. INFO must contain its used 40-byte
prefix. INFO, IMGE, TRCK and DATA metadata must fit the native reader's 84-byte
modifier buffer; oversized known modifiers are skipped by that reader rather
than loaded as the intended fields. This bound applies to metadata, not the
separately bounded DATA payload. Inputs outside these conversion limits are
refused; missing INFO and sparse in-range track layouts
retain their previous handling.

Reads and cancellation polling are bounded, including the final reference check,
and validation restores the borrowed stream position. Paired zero-length DATA
for empty/noise tracks, unknown extension records, extended IMGE/TRCK/DATA
metadata tails within the supported 84-byte modifier limit, and absent optional
DATA checksums retain their existing handling.
These checks do not establish complete track semantics or faithful conversion.

G64 validation requires the exact, case-sensitive `GCR-1541` file signature.
A nonzero track offset must describe at least one stored byte; offset-zero absent
tracks retain their separate handling.
G64/DSK structure checks and parent-owned receipts bind accepted converted bytes
to the batch, converter, input hash, output hash, and length. Passthrough files
must match captured source bytes. A worker's successful exit or claimed checksum is insufficient evidence.
The trusted host still parses metadata, names, descriptors, and selected media
structures: those parsers remain attack surfaces.

Headers declaring more than 168 half-track entries are refused before table
parsing, matching the VICE reader limit. This structural bound does not establish
playable track content or compatibility with a selected core.

### Publication, overwrite, and removal

Keep originals is the default. Source-policy and overwrite choices come from the
parent's trusted prompts or explicit supported caller policy, not worker output.
Overwrite approval does not waive checks for foreign references or unrelated
contents. The parent derives conflicts and allowed output names independently.
Jobs rejected during planning receive no overwrite identifier. The worker
checks the rejection before asking about replacements. The parent still
rejects completion of a blocked job regardless of the worker's response.
Destination playlist reference checks separate a VICE `DISK_FILE|DISK_LABEL`
entry at its first literal ASCII pipe before expanding filename candidates.
Both indexed and uncached checks protect the filename candidates and their CUE
dependencies. Label metadata is excluded from path and stream-syntax checks.
A label without a filename is refused, and full descriptor and line limits remain.

The final source inventory before cleanup also polls cancellation between file
reads. Cancellation retains remaining originals without falsely reporting that
they changed; genuine I/O failures still block removal.

Before publication, the parent polls cancellation while copying and hashing
private output bytes, enumerating folder members, and at archive verification
checkpoints. The batch caller owns the private-container claims and ancestor
leases before sealing starts, so its cleanup does not depend on receiving the
sealing function's return value. Cancellation releases unpublished staging and
keeps the affected originals and prior output. During trusted ZIP planning and
sealing, the parent checks for cancellation before launch and between timed
waits even when there is no progress output. It also checks during report
processing and inspected payload hashes. A blocking I/O call can still delay
the response. Workers cannot supply the host cancellation callback.
Installation and rollback retain their uninterrupted transaction boundaries,
and ordinary I/O failures remain failures even when cancellation is also requested.

Before moving an existing output to its transaction backup, publication captures
its Windows alternate filename through the same handle used for the rename.
Foreign CUE/playlist checks retain that alias while the original name is absent;
captured folder aliases also protect descendants. Failure to establish this
identity stops replacement.

Folder verification compares actual enumerated relative filenames with the
planned member names, as well as file counts and hashes. This check applies to
private publication copies, installed folders, and outputs used to authorize
source removal. Publication verifies installed members through retained file and
ancestor leases, checking length and hash through the same open stream and then
checking the enumerated names. The caller owns these leases before verification
starts and keeps them through old-output backup removal and commit recording;
cleanup can release them even if engine Stop interrupts a function return.
The leases prevent changes to verified members during that interval. They do not
freeze every possible new directory entry or protect files after publication ends.
The final removal check independently enumerates names while its verified file
and ancestor leases are held. A path resolving through a Windows alternate
filename does not prove that the planned directory layout was preserved.

If safe removal of a captured previous output backup fails after installation,
the parent records its exact retained path in the successful job's result details.
Those details reach the final screen, CSV and log without changing publication
or source-removal authority. Cleanup may already have removed verified obsolete
members; a retained backup is not necessarily a complete copy of the old output.

The parent also appends paths from publication-staging cleanup warnings to the
affected job's result detail, including rows produced after cancellation. This
keeps the cleanup record in the result screen, CSV and log without changing job
status or cleanup authority.

Path handling must preserve containment and object identity throughout reads,
staging, replacement, rollback, and cleanup. Existing controls include pinned
ancestor/file handles, reparse-point rejection, hard-link checks where identity
matters, exact manifests, inventory checks, and hash verification. Path strings
alone are not durable authority. Failure to verify a path must not lead to broad
recursive deletion or an unchecked pathname fallback.

Private publication containers are created exclusively with a protected access
list and a native handle returned by the creation operation. A directory lease
protects that identity through installation and rollback. After releasing the
lease, bounded native cleanup checks the captured identity again; a substituted
container or failed verification must be retained, not adopted or recursively
removed by pathname.

Selected roots are checked in their original and provider-resolved spelling before
lossy normalization. Ordinary path components ending in a dot or ASCII space are
refused; Unicode whitespace must retain its identity on the active runtime. Native
file leases check lexical ancestor prefixes before directory APIs can normalize
them into different folders. An unrepresentable ancestor must stop the operation,
not cause a different directory to be checked or pinned.

Original removal requires successful publication and verification of all affected
owning jobs and dependencies. Recheck installed output bytes, source bytes, and
retained CUE/playlist references before deleting through held source handles.
Retained playlists separate a `path|label` entry at its first literal `|` before
interpreting the path; display labels cannot hide or introduce source references.
The path keeps the existing literal, whitespace and archive-member interpretations;
a label without a filename is refused. Descriptor bounds and bytes are unchanged.
Skipped, failed, changed, or still-referenced sources must not be removed just
because another job succeeded. Ambiguous ownership must preserve the affected
files. Preserve recovery data when rollback or safe cleanup cannot complete.
The final descriptor context has a caller-owned cleanup reference before it
acquires resources. Interrupted return cannot strand its native leases; disposing
a context does not release a borrowed inventory guard. Installed cleanup and
conversion callers also own their output-verification lease lists before calling
the helper. Conversion batch cleanup holds that ownership across its save return;
a standalone save releases its local list on failure before ownership transfer.
Final source protection also polls cancellation while hashing installed outputs
and originals, inventorying descriptors and parsing retained references. Cancellation releases that context
and keeps remaining originals; ordinary I/O failures remain failures. These
checkpoints are outside publication and connected source-removal transactions.

### SD-card settings

SD setup edits known file-list extensions in fixed profile config paths. It does
not check, install, or switch emulator cores. Core compatibility information is
not authority to change other SD files or execute a card's `launch.sh`. SD path
prompts preserve literal characters inside quotes, including when an invalid path
is shown again for correction. Retrying must not select a normalized sibling.

Optional explicit-SD core assessment is read-only. It parses launcher text as
data, using ASCII shell blanks and literal `exec`/`-L` tokens; Unicode lookalikes
do not establish a selected core. A known `progdir` requires a real ASCII
`NAME=` assignment with no quoting or ordinary escapes in its name or equals sign,
and an actual recognized `dirname "$0"` command substitution. Quoting the RHS and
ordinary line continuations remain supported. Literal substitution-looking text
does not establish directory provenance; a leading `progdir` assignment on any
command clears an earlier dirname assumption. Shell `command` and `builtin`
dispatch wrappers remain unverified, including harmless query forms; they can
hide termination or changes to known directory variables. Shell `set` commands
also remain unverified because execution modes can suppress later commands or
change failure handling; harmless query and positional forms are refused too.
Unquoted shell redirections remain unverified:
their filename operands must not be mistaken for core-selection arguments.
Quoted and escaped redirection characters remain literal data. Core selection
recognizes only exact `-L` and separate `-v`/`--verbose`/`-f`/`--fullscreen`
options before content. Other option forms, including `--` and value-taking
options, remain unverified rather than treating their operands as core flags.
Content before core selection and options after content are also unverified;
the assessment does not assume a particular option-permutation behavior.
Existing CRLF text handling remains supported, while quoted values retain their
exact characters. Executable words, core paths, and recognized dirname assignments
must match complete token values; a quoted final newline cannot establish a
known core or directory. The config root must be one
JSON object, with only JSON whitespace before it; singleton or nested arrays
cannot establish support through property enumeration. The `launch` property
must be a string naming `launch.sh`, allowing ordinary Windows filename case variants.
The helpers never execute that launcher or prove its runtime success or gameplay.
Current menus use default profiles, and this assessment grants no SD-edit authority.

The host owns a cleanup slot before snapshot startup. Startup retains cleanup
authority until the registered snapshot reaches that slot and removes incomplete
registration on failure or interruption. Host cleanup does not depend on receiving
the function return value. Snapshot startup also releases the original read lease
if flushing or closing a staged config fails before registration.

Selections begin with Keep. The parent validates fixed profile IDs and On/Off
intentions and computes the exact permitted config bytes from captured originals.
The worker parses its own staged copy once to prepare the edit. The parent
uses its own copy for verification and checks the original again before writing.
Checklist IDs and Keep/On/Off tokens use exact ordinal identity. Explicit caller
IDs use ordinal case-insensitive matching, including for duplicate/conflict
checks; malformed aliases are refused before selection finalization.
Only the intended top-level `extlist` value may change; unrelated settings and
bytes must be preserved. Config parsing rejects malformed UTF-8/JSON, ambiguous
or duplicate properties, excessive nesting, invalid extension tokens, and files
over the configured size limit. Extra files created by the updater are not imported.

Existing configs with an unrestricted extension filter stay untouched. Turning
a file type off must keep at least one extension in the filter. Setup refuses a
proposed addition that would take a config over the size limit.

Before publication, validate every selected proposed config, reacquire write
authority for the original, and compare it with the captured bytes. Reject linked
or multiply hard-linked write targets. Create a new backup set and retain the
native handle returned by exclusive creation, so a competing directory cannot
be adopted between creation and use. Verify the original bytes in that backup
before overwriting, verify the replacement, and attempt
restoration if the write fails. Current backups use
`Backups/OptiMiyoo_<timestamp>/Emu/<system>/config.json`. Recovery advice must
distinguish verified backups from partial or unverified files. If restoration fails,
the diagnostic identifies the affected config, its verified backup, and the count
of earlier updates kept. A later stream-close error must not replace that advice;
cleanup still attempts to release every held lease. When a backup write and its
buffered close both fail, the diagnostic retains the write cause and reports
completed updates and incomplete backup paths without labelling them verified.
If the input relay fails between saves or during the final stop check, the
error includes completed updates and the verification status of each backup.
Recovery paths retain their native characters until the host visibly escapes
controls, so advice never silently drops characters from a recovery destination.
Interactive menu failures allow paging through the diagnostic before exit.
A display error must preserve the original diagnostic for the primary screen.

### Terminal output and diagnostics

Windows PowerShell can expand square brackets in an install path when it
loads a script. Before invoking the entry point, the BAT checks installation
paths containing `[`. A malformed pattern or a matching path stops startup.
This includes matching folders that do not contain another app. The check
does not expand a collection argument or apply to direct script invocation.

The Windows Terminal handoff escapes install, entry-point, and storage paths
as PowerShell string literals, including paths with typographic apostrophes.

The terminal relay filters worker control sequences. Trusted prompts pause/drain
worker output and take keyboard ownership so a child cannot answer its own policy
question. Host prompt paths, startup errors, retained-file cleanup warnings and
result/log lines escape selected control and bidirectional characters; filesystem operations retain the original
path identity. Startup errors use visible codepoint escapes even if shared output
helpers could not load. Queued native diagnostic records keep UTF-16 pairs intact
within the existing chunk and queue limits. If the capture limit cuts a pair, the
queued half is omitted while the limit failure remains; response encoding must
not fail on a character split introduced by the capture helper.

Full-screen selection input, including parent-owned policy choices, uses the same
limited text boundaries for Left/Right movement, caret-relative Backspace/Delete,
viewport selection, fitting and highlighting. Home/End selects the start/end; plain
text prompts retain end-only editing. Required legacy Unicode helper
initialization failures produce the fixed diagnostic instead of fallback
boundaries. These input-field rules do not change general text wrapping or
establish terminal-cell widths, glyph shaping or complete Unicode conformance.

General display fitting and wrapping count U+231A-U+231B, U+23E9-U+23EC,
U+23F0, U+23F3, U+25FD-U+25FE, U+2B1B-U+2B1C, U+2B50 and U+2B55 as two
console cells. Bare U+2600 and U+2764 count as one cell; elements containing
variation selectors retain their existing classifications. These BMP symbol
classifications preserve the requested row budget for padding, clipping and
wrapping. They do not establish font-specific glyph appearance or complete
Unicode grapheme conformance.

Archive-service cleanup warnings are collected before the background runspace
is disposed, including warnings raised while stopping it. A parent-owned buffer
persists across batches within one host invocation and holds at most 64 escaped
messages of 8,192 UTF-16 units each, with explicit truncation and omission notices.
Raw-message clipping bounds the temporary escaping step as well. These diagnostics
do not enter worker RPC or verification receipts. The host displays them on exit
after relay and screen cleanup attempts, without promoting them to processing failures.

During batch cleanup, the host attempts each independent service owner's close
before rethrowing the first service-close error. A caller's terminating warning
policy remains effective. Existing enclosing cleanup still attempts application
session and console disposal; an attempted close does not guarantee that every
underlying resource was released.

CSV export protects formula-like string fields, including prefixed whitespace
and full-width operator forms. CSV quoting alone is insufficient. Verified
reports use parent results and new, unique filenames. The interactive final-results
screen replaces worker progress only after the relay has stopped, and uses
parent-verified results and report-save status. The result reader retains one
prepared report layout for its current viewport, rebuilds it when that viewport
changes, and clears its local layout on exit. Result content stays literal through
layout and rendering, so filenames resembling menu legends cannot remove outcome
rows. Literal result wrapping also preserves leading and boundary whitespace,
including nonempty whitespace continuation rows; ordinary menus retain word
wrapping and their control detection. The shared renderer
keeps its existing single-entry cache, keyed separately for literal result rows.
Logs and reports can contain
local paths, filenames, and processing details; they are not anonymized. Ordinary
hostile text can still mislead a reader outside the trusted prompts.

## Threat scenarios to consider in reviews

| Attacker action | Security property to check |
| --- | --- |
| Supply ZIP traversal names, conflicting case, ambiguous ZIP64 metadata, or an expansion bomb | Bound parsing and resource use; no extraction/publication outside the permitted namespace. |
| Trigger an IPF/NIB/NBZ decoder exploit | Keep converter authority confined; no unsandboxed retry or arbitrary command through the broker. |
| Forge RPC completion, reuse a stale ID, or substitute staged output | Require active parent-owned authority, matching receipts/manifests, and output verification after worker shutdown. |
| Use a CUE/playlist reference or output-name collision to target another game | Preserve unrelated output and dependencies; resolve references within permitted roots. |
| Swap a file, directory, junction, or hard link between planning and cleanup | Verify held object identity and inventories; preserve files when checks cannot establish safety. |
| Forge an SD patch, corrupt config JSON, or redirect a backup directory | Publish only the exact selected patch to verified config paths after a verified backup. |
| Put terminal controls, bidi text, or spreadsheet formulas in names or diagnostics | Keep display/export data separate from trusted prompts and filesystem authority. |
| Cause cancellation, resource exhaustion, device removal, or a failed rollback | Report partial outcomes accurately; retain recoverable originals/backups and avoid unsafe cleanup. |

## Residual risks and scope limits

- Hashes, CRCs, and receipts establish consistency or provenance of observed bytes.
  They do not authenticate a game, prove faithful conversion, guarantee playability,
  or make output safe for another emulator to parse.
- Publication is per output job; SD changes are per config. An entire batch/card
  update is not atomic. Cancellation leaves completed work in place, and originals
  already removed are not restored. Power loss, forced termination, failing media,
  and failed restoration can still require recovery.
- File leases and inventory monitoring reduce races. The inventory guard is a
  change detector, not an atomic lock against every namespace mutation by a local
  process. Detected changes and unavailable verification must fail closed.
- Resource limits reduce denial-of-service risk but do not guarantee disk space
  or bound every aggregate batch cost. There is no general scratch-disk quota;
  interrupted operations or safe-cleanup failures can leave temporary data behind.
- Bundled-tool provenance and source/build details are recorded in
  [third-party documentation](third_party/README.md). Those records and fixed
  staging lists do not authenticate an already-modified installation or eliminate
  dependency vulnerabilities. New dependencies, executables, downloads, or launch
  paths need a fresh review of the trust boundary.

## Code map and review use

| Area | Primary implementation |
| --- | --- |
| Startup, worker confinement, RPC, trusted decisions | [Host](app/runtime/application_host.ps1), [session](app/runtime/application_session.ps1), [prompts](app/runtime/application_prompts.ps1) |
| Staged code and local scratch | [Staging](app/runtime/application_staging.ps1), [portable storage](app/shared/portable_storage.ps1) |
| Output authority and original removal | [Broker](app/runtime/application_broker.ps1), [source policy](app/shared/source_policy.ps1), [conversion layout](app/shared/conversion_layout.ps1), [playlists](app/playlists/make_playlists.ps1) |
| Native jobs and output receipts | [Job broker](app/runtime/application_jobs.ps1), [native sandbox](app/shared/native_sandbox.ps1), [native capture](app/shared/native_process.ps1) |
| ZIP/media processing | [Archive broker](app/runtime/application_archive.ps1), [archive sandbox](app/shared/archive_sandbox.ps1), [ZIP integrity](app/shared/zip_integrity.ps1), [media validation](app/shared/media_validation.ps1) |
| SD selection, patching, backups | [SD session](app/runtime/application_sd.ps1), [config handling](app/onion/core_support.ps1), [SD updater and leases](app/onion/prepare_onion.ps1) |
| Display and export handling | [Output safety](app/shared/output_safety.ps1), [display](app/ui/display.ps1) |

For each finding, identify the attacker-controlled input, reachable code path,
violated boundary or invariant, and concrete impact. Distinguish malicious-input
attacks from cases that already require replacing trusted installed code. Expected
input refusals and explicitly authorized overwrites are not vulnerabilities by
themselves. Changes to the controls above should be checked with relevant hostile
inputs and failure cases; this document is not evidence that those checks passed.
