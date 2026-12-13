. (Join-Path $PSScriptRoot 'compile_support.ps1')
# Shared source-retention checks. Windows PowerShell 5.1 compatible.
# A source can be removed only when every job using it has verified output.
function Assert-SourcePolicyPath([string]$Path,[string]$Root) {
    $full=[IO.Path]::GetFullPath($Path)
    $prefix=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {throw 'Source is outside SRC; original kept.'}
    $attributes=[IO.File]::GetAttributes($full)
    if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {throw 'Source is not a regular file; original kept.'}
    Assert-PlainOutputParents $full ([IO.Path]::GetPathRoot($full))
}

function Get-SourcePolicyHash([string]$Path,[scriptblock]$Progress=$null) {
    $stream=$null; $sha=$null
    try {
        $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        if ($Progress) {
            Initialize-SourcePolicyNative
            $callback={param([long]$done,[long]$total) try {& $Progress $done $total | Out-Null} catch {}}.GetNewClosure()
            return [OptiMiyoo.SourceRemovalLeaseV128]::HashStream($stream,[Action[long,long]]$callback)
        }
        $sha=[Security.Cryptography.SHA256]::Create()
        return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','')
    } finally {
        if ($sha) {$sha.Dispose()}
        if ($stream) {$stream.Dispose()}
    }
}

# Poll the host during a large directory read as well as during processing.
# Keep the callback here so a stop or a read failure retains its original type.
function Get-OrderedSourceEntries([string]$Directory,[scriptblock]$CancellationCheck=$null) {
    $reader=$null
    try {
        $reader=[OptiMiyoo.SourceDirectory]::new($Directory)
        while ($reader.ReadPage()) {
            if ($CancellationCheck) {$null=& $CancellationCheck}
        }
        return ,$reader.ByName()
    } finally {if ($reader) {$reader.Dispose()}}
}

function New-WindowsNameMap([switch]$InferredTitle) {
    Initialize-SourcePolicyNative
    $comparer=[OptiMiyoo.MediaTitleComparer]::Literal
    if ($InferredTitle) {$comparer=[OptiMiyoo.MediaTitleComparer]::Inferred}
    return ,([Collections.Generic.SortedDictionary[string,object]]::new($comparer))
}

function Test-WindowsOrdinalName([string]$Left,[string]$Right) {
    if ($Left.Length -ne $Right.Length) {return $false}
    if ([StringComparer]::Ordinal.Equals($Left,$Right)) {return $true}
    Initialize-SourcePolicyNative
    return ([OptiMiyoo.MediaTitleComparer]::Literal.Compare($Left,$Right) -eq 0)
}

# The deletion handle is also the verification handle. No pathname delete fallback.
# API references: learn.microsoft.com/windows/win32/api/fileapi/nf-fileapi-createfilew
# and nf-fileapi-setfileinformationbyhandle; FileDispositionInfo is available since Vista.
function Initialize-SourcePolicyNative {
    if ('OptiMiyoo.SourceRemovalLeaseV128' -as [type]) {return}
    Add-OptiMiyooType -TypeDefinition @'
using System;
using System.IO;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Threading;
using Microsoft.Win32.SafeHandles;
namespace OptiMiyoo {
    public sealed class SourceDirectory : IDisposable {
        private readonly IEnumerator<FileSystemInfo> reader;
        private readonly List<FileSystemInfo> items = new List<FileSystemInfo>();

        public SourceDirectory(string path) {
            reader = new DirectoryInfo(path).EnumerateFileSystemInfos().GetEnumerator();
        }

        public bool ReadPage() {
            for (int i = 0; i < 128; i++) {
                if (!reader.MoveNext()) return false;
                items.Add(reader.Current);
            }
            return true;
        }

        public FileSystemInfo[] ByName() {
            var entries = items.ToArray();
            if (entries.Length < 2) return entries;
            // Match Sort-Object Name for presentation. Keep each literal path intact.
            var comparer = StringComparer.CurrentCultureIgnoreCase;
            Array.Sort(entries, delegate(FileSystemInfo a, FileSystemInfo b) {
                return comparer.Compare(a.Name, b.Name);
            });
            return entries;
        }

        public void Dispose() { reader.Dispose(); }
    }

    public static class PlaylistRetirementPath {
        public static bool IsPresent(string path) {
            // Only confirmed absence makes a retirement candidate inactive.
            try { File.GetAttributes(path); return true; }
            catch (FileNotFoundException) { return false; }
            catch (DirectoryNotFoundException) { return false; }
        }
    }

    // The host and worker can run different .NET versions on the same Windows
    // system. Use one OS comparison table when identifying game titles.
    public sealed class MediaTitleComparer : IComparer<string> {
        public static readonly MediaTitleComparer Inferred = new MediaTitleComparer(false);
        public static readonly MediaTitleComparer Literal = new MediaTitleComparer(true);
        private const uint IgnoreCase = 1;
        private const int Equal = 2;
        private readonly bool ordinal;

        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        private static extern int CompareStringOrdinal(string left, int leftLength, string right,
            int rightLength, [MarshalAs(UnmanagedType.Bool)] bool ignoreCase);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        private static extern int CompareStringEx(string locale, uint flags, string left,
            int leftLength, string right, int rightLength, IntPtr version, IntPtr reserved, IntPtr parameter);

        private MediaTitleComparer(bool ordinal) { this.ordinal = ordinal; }

        public int Compare(string left, string right) {
            if (String.Equals(left, right, StringComparison.Ordinal)) return 0;
            if (String.IsNullOrEmpty(left) || String.IsNullOrEmpty(right)) return StringComparer.Ordinal.Compare(left, right);
            int result = ordinal
                ? CompareStringOrdinal(left, left.Length, right, right.Length, true)
                : CompareStringEx("", IgnoreCase, left, left.Length, right, right.Length,
                    IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            if (result == 0) throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not compare Windows media titles.");
            return result - Equal;
        }
    }

    public static class ConversionDiskLabels {
        private static readonly Regex DigitRuns = new Regex(@"\d+");

        private static string Normalize(Match match) {
            string value = match.Value;
            StringBuilder normalized = null;
            for (int i = 0; i < value.Length; i++) {
                char digit = value[i];
                if (digit >= '0' && digit <= '9') continue;
                if (normalized == null) normalized = new StringBuilder(value);
                normalized[i] = (char)('0' + CharUnicodeInfo.GetDecimalDigitValue(digit));
            }
            if (normalized != null) value = normalized.ToString();
            value = value.TrimStart('0');
            return value.Length == 0 ? "0" : value;
        }

        public static string Label(string name) {
            return DigitRuns.Replace(name.ToLowerInvariant(), Normalize);
        }
    }

    public sealed class SourceRemovalLeaseV128 : IDisposable {
        [StructLayout(LayoutKind.Sequential)]
        private struct FileInformation {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime, AccessTime, WriteTime;
            public uint VolumeSerial, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct FileDisposition { public byte DeleteFile; }
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        private static extern bool CreateDirectoryW(string path, IntPtr security);
        [StructLayout(LayoutKind.Sequential)] private struct UnicodeString { public ushort Length, MaximumLength; public IntPtr Buffer; }
        [StructLayout(LayoutKind.Sequential)] private struct ObjectAttributes {
            public uint Length; public IntPtr RootDirectory, ObjectName; public uint Attributes;
            public IntPtr SecurityDescriptor, SecurityQualityOfService;
        }
        [StructLayout(LayoutKind.Sequential)] private struct IoStatusBlock { public IntPtr Status; public UIntPtr Information; }
        [DllImport("ntdll.dll")] private static extern int NtCreateFile(out SafeFileHandle handle, uint access,
            ref ObjectAttributes attributes, out IoStatusBlock status, IntPtr allocation, uint fileAttributes,
            uint share, uint disposition, uint options, IntPtr eaBuffer, uint eaLength);
        [DllImport("ntdll.dll")] private static extern uint RtlNtStatusToDosError(int status);
        [DllImport("ntdll.dll")] private static extern int NtQueryInformationFile(SafeFileHandle handle,
            out IoStatusBlock status, IntPtr information, uint length, int informationClass);
        [DllImport("ntdll.dll")] private static extern int NtSetInformationFile(SafeFileHandle handle,
            out IoStatusBlock status, IntPtr information, uint length, int informationClass);
        [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] private struct FileRename {
            public byte ReplaceIfExists; public IntPtr RootDirectory; public uint FileNameLength; public char FileName;
        }
        [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        private static extern bool ConvertStringSecurityDescriptorToSecurityDescriptorW(string sddl, uint revision, out IntPtr descriptor, out uint size);
        [DllImport("kernel32.dll")] private static extern IntPtr LocalFree(IntPtr pointer);
        [DllImport("kernel32.dll", SetLastError=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInformation information);
        [DllImport("kernel32.dll", SetLastError=true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool SetFileInformationByHandle(SafeFileHandle handle, int informationClass, ref FileDisposition information, uint size);
        private readonly List<SafeFileHandle> parents = new List<SafeFileHandle>();
        private SafeFileHandle directoryGuard;
        private FileStream stream;
        private bool verified;
        private bool canDelete;
        public FileStream Stream { get { return stream; } }
        public string DirectoryIdentity { get; private set; }
        private bool disposed;
        private SourceRemovalLeaseV128() {}
        private static void ValidateAncestorIdentity(string full) {
            // Framework can preserve a whitespace suffix in the middle of a
            // path but trim it when that ancestor is reopened on its own.
            // Inspect lexical prefixes before DirectoryInfo normalizes them.
            string root = Path.GetPathRoot(full);
            string current = full.TrimEnd('\\', '/');
            while (current.Length > root.Length) {
                char last = current[current.Length - 1];
                if ((Char.IsWhiteSpace(last) || last == '.') &&
                    !String.Equals(Path.GetFullPath(current), current, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("Windows cannot preserve an ancestor path exactly; files kept.");
                int separator = current.LastIndexOf(Path.DirectorySeparatorChar);
                current = separator < root.Length ? root : current.Substring(0, separator);
            }
        }
        private static string NativePath(string path) {
            // Keep canonical ordinary paths for all boundary comparisons. Only
            // the Win32 call receives extended syntax, after normalization.
            string full = Path.GetFullPath(path);
            ValidateAncestorIdentity(full);
            if (full.StartsWith(@"\\?\", StringComparison.Ordinal) || full.StartsWith(@"\\.\", StringComparison.Ordinal))
                throw new IOException("Device paths are not supported.");
            return full.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + full.Substring(2) : @"\\?\" + full;
        }
        private static FileInformation Inspect(SafeFileHandle handle) {
            FileInformation information;
            if (!GetFileInformationByHandle(handle, out information)) throw new Win32Exception(Marshal.GetLastWin32Error());
            return information;
        }
        private static SafeFileHandle OpenHandle(string path, bool directory, bool removal, uint share = 1) {
            // Share-read only: deny competing writes and delete/rename handles.
            // Attribute-only opens are exempt from share checks: LIST_DIRECTORY
            // is required for an ancestor handle to participate in sharing.
            uint access = directory ? (removal ? 0x10081U : 0x81U) : (removal ? 0x80010000U : 0x80000000U); // LIST_DIRECTORY | READ_ATTRIBUTES, or file read (+ DELETE)
            uint flags = 0x00200000U | (directory ? 0x02000000U : 0U); // OPEN_REPARSE_POINT | BACKUP_SEMANTICS
            SafeFileHandle handle = CreateFileW(NativePath(path), access, share, IntPtr.Zero, 3, flags, IntPtr.Zero);
            if (handle.IsInvalid) {
                int error = Marshal.GetLastWin32Error(); handle.Dispose();
                throw new Win32Exception(error, "File could not be locked safely: " + path + " (" + error + ": " + new Win32Exception(error).Message + ")");
            }
            try {
                FileInformation information = Inspect(handle);
                if ((information.Attributes & 0x400U) != 0 || ((information.Attributes & 0x10U) != 0) != directory)
                    throw new IOException("Path is linked or has the wrong file type; keeping it: " + path);
                if (!directory && removal && (information.Attributes & 1U) != 0)
                    throw new IOException("File is read-only; keeping it: " + path);
                return handle;
            } catch { handle.Dispose(); throw; }
        }
        public static string MoveForPublication(string source, string destination, bool directory) {
            RequireWindows(); ValidateAncestorIdentity(source); ValidateAncestorIdentity(destination);
            string full = Path.GetFullPath(source), target = Path.GetFullPath(destination);
            string parent = Path.GetDirectoryName(full), leaf = Path.GetFileName(target);
            if (String.IsNullOrEmpty(leaf) || leaf.EndsWith(".", StringComparison.Ordinal) || leaf.EndsWith(" ", StringComparison.Ordinal) ||
                leaf.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
                !String.Equals(parent, Path.GetDirectoryName(target), StringComparison.OrdinalIgnoreCase))
                throw new IOException("A publication backup must be a literal sibling path.");
            using (SourceRemovalLeaseV128 parentLease = OpenDirectory(parent))
            using (SafeFileHandle handle = CreateFileW(NativePath(full), 0x10081U, 1, IntPtr.Zero, 3,
                directory ? 0x02200000U : 0x00200000U, IntPtr.Zero)) {
                if (handle.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "Publication output could not be captured.");
                FileInformation information = Inspect(handle);
                if ((information.Attributes & 0x400U) != 0 || ((information.Attributes & 0x10U) != 0) != directory)
                    throw new IOException("Publication output is linked or has the wrong type.");
                if (!directory && (information.Attributes & 1U) != 0)
                    throw new IOException("Publication output is read-only; keeping it.");
                // Query the real DOS name while this same rename handle denies
                // competing writes/renames. A pathname query followed by reopen
                // could capture an alias belonging to a different directory entry.
                string alternate = null; IntPtr buffer = Marshal.AllocHGlobal(1024);
                try {
                    IoStatusBlock io; int status = NtQueryInformationFile(handle, out io, buffer, 1024, 21);
                    if (status != unchecked((int)0xc0000034)) { // STATUS_OBJECT_NAME_NOT_FOUND: no DOS alias
                        if (status != 0) throw new Win32Exception((int)RtlNtStatusToDosError(status), "Publication alternate name could not be captured.");
                        int length = Marshal.ReadInt32(buffer);
                        if (length < 0 || length > 510 || (length & 1) != 0 || io.Information.ToUInt64() < (ulong)(4 + length))
                            throw new IOException("Publication alternate name is invalid.");
                        string name = Marshal.PtrToStringUni(IntPtr.Add(buffer, 4), length / 2);
                        if (!String.IsNullOrEmpty(name)) {
                            if (name == "." || name == ".." || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name.EndsWith(".", StringComparison.Ordinal) || name.EndsWith(" ", StringComparison.Ordinal))
                                throw new IOException("Publication alternate name is not a literal filename.");
                            // Do not normalize this path while the original exists:
                            // GetFullPath would expand away the alias being retained.
                            alternate = Path.Combine(parent, name);
                        }
                    }
                } finally { Marshal.FreeHGlobal(buffer); }
                byte[] bytes = System.Text.Encoding.Unicode.GetBytes(leaf);
                int nameOffset = (int)Marshal.OffsetOf(typeof(FileRename), "FileName");
                int rootOffset = (int)Marshal.OffsetOf(typeof(FileRename), "RootDirectory");
                int lengthOffset = (int)Marshal.OffsetOf(typeof(FileRename), "FileNameLength");
                buffer = Marshal.AllocHGlobal(nameOffset + bytes.Length + 2);
                try {
                    for (int i = 0; i < nameOffset + bytes.Length + 2; i++) Marshal.WriteByte(buffer, i, 0);
                    Marshal.WriteIntPtr(buffer, rootOffset, parentLease.parents[parentLease.parents.Count - 1].DangerousGetHandle());
                    Marshal.WriteInt32(buffer, lengthOffset, bytes.Length);
                    Marshal.Copy(bytes, 0, IntPtr.Add(buffer, nameOffset), bytes.Length);
                    IoStatusBlock io; int status = NtSetInformationFile(handle, out io, buffer, (uint)(nameOffset + bytes.Length), 10);
                    if (status != 0) throw new Win32Exception((int)RtlNtStatusToDosError(status), "Publication backup rename failed.");
                } finally { Marshal.FreeHGlobal(buffer); }
                return alternate;
            }
        }
        public static SourceRemovalLeaseV128 Open(string path, string root) { return OpenCore(path, root, true); }
        public static SourceRemovalLeaseV128 OpenRead(string path) { return OpenCore(path, Path.GetPathRoot(Path.GetFullPath(path)), false); }
        public static SourceRemovalLeaseV128 OpenReadForPublication(string path) {
            // Hold the descriptor before relaxing its ancestor share modes.
            // Its locked directory entry keeps each ancestor nonempty, so none
            // can become a junction; no-delete sharing pins the ancestry while
            // write sharing allows unrelated sibling outputs to be published.
            SourceRemovalLeaseV128 lease = OpenRead(path);
            List<SafeFileHandle> relaxed = new List<SafeFileHandle>();
            try {
                foreach (string ancestor in Ancestors(Path.GetFullPath(path))) relaxed.Add(OpenHandle(ancestor, true, false, 3));
                for (int i = lease.parents.Count - 1; i >= 0; i--) lease.parents[i].Dispose();
                lease.parents.Clear(); lease.parents.AddRange(relaxed); relaxed.Clear();
                return lease;
            } catch { foreach (SafeFileHandle handle in relaxed) handle.Dispose(); lease.Dispose(); throw; }
        }
        public static SourceRemovalLeaseV128 OpenDirectoryRead(string path) {
            RequireWindows();
            SourceRemovalLeaseV128 lease = new SourceRemovalLeaseV128();
            try {
                string full = Path.GetFullPath(path);
                List<string> chain = Ancestors(full); chain.Add(full);
                // Enumeration needs strict read sharing only. Unlike a transaction
                // directory lease, it must not create a watched marker file.
                foreach (string ancestor in chain) lease.parents.Add(OpenHandle(ancestor, true, false));
                lease.DirectoryIdentity = Identity(Inspect(lease.parents[lease.parents.Count - 1]));
                return lease;
            } catch { lease.Dispose(); throw; }
        }
        public static SourceRemovalLeaseV128 OpenDirectory(string path) {
            RequireWindows();
            SourceRemovalLeaseV128 lease = new SourceRemovalLeaseV128();
            List<SafeFileHandle> strict = new List<SafeFileHandle>();
            try {
                string full = Path.GetFullPath(path);
                List<string> chain = Ancestors(full); chain.Add(full);
                foreach (string ancestor in chain) strict.Add(OpenHandle(ancestor, true, false));
                // A write-sharing directory lease permits child moves, but alone
                // permits turning an empty directory into a junction in place.
                // Create a locked delete-on-close guard before relaxing sharing.
                // Ancestors remain nonempty because their child directory is pinned.
                string guard = Path.Combine(full, ".optimiyoo-" + Guid.NewGuid().ToString("N") + ".lease");
                lease.directoryGuard = CreateFileW(NativePath(guard), 0x80010000U, 1, IntPtr.Zero, 1, 0x04000102U, IntPtr.Zero);
                if (lease.directoryGuard.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not protect transaction directory.");
                foreach (string ancestor in chain) lease.parents.Add(OpenHandle(ancestor, true, false, 3));
                lease.DirectoryIdentity = Identity(Inspect(lease.parents[lease.parents.Count - 1]));
                return lease;
            } catch { lease.Dispose(); throw; }
            finally { for (int i = strict.Count - 1; i >= 0; i--) strict[i].Dispose(); }
        }
        private static void RequireWindows() {
            if (Environment.OSVersion.Platform != PlatformID.Win32NT)
                throw new PlatformNotSupportedException("Verified file removal requires Windows; files kept on this platform.");
        }
        private static List<string> Ancestors(string full) {
            ValidateAncestorIdentity(full);
            List<string> ancestors = new List<string>();
            string parent = Path.GetDirectoryName(full);
            while (!String.IsNullOrEmpty(parent)) {
                ancestors.Add(parent);
                DirectoryInfo next = Directory.GetParent(parent);
                parent = next == null ? null : next.FullName;
            }
            ancestors.Reverse();
            return ancestors;
        }
        // Observe the long verification window without scanning or hashing the
        // collection before each removal. This is a change detector, not an
        // atomic lock against every possible last-instant namespace mutation.
        public sealed class InventoryGuard : IDisposable {
            [StructLayout(LayoutKind.Sequential)]
            private struct Overlapped {
                public IntPtr Internal, InternalHigh;
                public uint Offset, OffsetHigh;
                public IntPtr Event;
            }
            [DllImport("kernel32.dll", SetLastError=true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            private static extern bool ReadDirectoryChangesW(SafeFileHandle directory, IntPtr buffer, uint length,
                [MarshalAs(UnmanagedType.Bool)] bool subtree, uint filter, IntPtr bytes, IntPtr overlapped, IntPtr completion);
            [DllImport("kernel32.dll", SetLastError=true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            private static extern bool GetOverlappedResult(SafeFileHandle directory, IntPtr overlapped, out uint bytes,
                [MarshalAs(UnmanagedType.Bool)] bool wait);
            [DllImport("kernel32.dll", SetLastError=true)]
            [return: MarshalAs(UnmanagedType.Bool)]
            private static extern bool CancelIoEx(SafeFileHandle directory, IntPtr overlapped);
            private const int BufferSize = 65536;
            private readonly List<SafeFileHandle> parents = new List<SafeFileHandle>();
            private SafeFileHandle directory;
            private ManualResetEvent ready;
            private IntPtr buffer, overlapped;
            private bool pending, disposed;
            private string failure;
            internal static InventoryGuard Open(string path) {
                RequireWindows();
                string full = Path.GetFullPath(path);
                if (full.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(Path.GetPathRoot(full)).DriveType == DriveType.Network)
                    throw new IOException("Source inventory notifications require a local drive; originals kept.");
                InventoryGuard guard = new InventoryGuard();
                try {
                    foreach (string parent in Ancestors(full)) guard.parents.Add(OpenHandle(parent, true, false));
                    // Share-read pins the source directory while allowing normal
                    // child creation/removal, whose names the notification tracks.
                    guard.directory = CreateFileW(NativePath(full), 0x81, 1, IntPtr.Zero, 3, 0x42200000, IntPtr.Zero);
                    if (guard.directory.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not monitor the source inventory; originals kept.");
                    if ((Inspect(guard.directory).Attributes & 0x410U) != 0x10U)
                        throw new IOException("Source inventory root is linked or is not a directory; originals kept.");
                    guard.ready = new ManualResetEvent(false);
                    guard.buffer = Marshal.AllocHGlobal(BufferSize);
                    guard.overlapped = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(Overlapped)));
                    guard.Arm();
                    return guard;
                } catch { guard.Dispose(); throw; }
            }
            private void Arm() {
                ready.Reset();
                Marshal.StructureToPtr(new Overlapped { Event = ready.SafeWaitHandle.DangerousGetHandle() }, overlapped, false);
                // FILE_NAME | DIR_NAME for the whole subtree. Descriptor bytes
                // are held through verified leases, not delayed write notices.
                if (!ReadDirectoryChangesW(directory, buffer, BufferSize, true, 0x3, IntPtr.Zero, overlapped, IntPtr.Zero))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Source inventory notifications are unavailable; originals kept.");
                pending = true;
            }
            public void AssertUnchanged() {
                if (disposed) throw new ObjectDisposedException("Source inventory guard");
                if (failure != null) throw new IOException(failure);
                try {
                    // Drain only completed kernel operations, never delayed
                    // PowerShell/.NET callbacks. Bound a continuously busy tree.
                    for (int batch = 0; batch < 8; batch++) {
                        uint bytes;
                        if (!GetOverlappedResult(directory, overlapped, out bytes, false)) {
                            int error = Marshal.GetLastWin32Error();
                            if (error == 996) return; // ERROR_IO_INCOMPLETE: no names changed.
                            pending = false;
                            throw new Win32Exception(error, "Source inventory monitoring failed; originals kept.");
                        }
                        pending = false;
                        if (bytes == 0 || bytes > BufferSize)
                            throw new IOException("Source inventory notifications overflowed; originals kept.");
                        int offset = 0;
                        while (true) {
                            if (offset < 0 || offset > (int)bytes - 12) throw new IOException("Invalid source inventory notification; originals kept.");
                            uint next = unchecked((uint)Marshal.ReadInt32(buffer, offset));
                            uint action = unchecked((uint)Marshal.ReadInt32(buffer, offset + 4));
                            uint nameBytes = unchecked((uint)Marshal.ReadInt32(buffer, offset + 8));
                            if (nameBytes == 0 || (nameBytes & 1) != 0 || nameBytes > bytes - (uint)offset - 12)
                                throw new IOException("Invalid source inventory notification; originals kept.");
                            // Deletions and parent metadata updates are expected.
                            // A directory named Collection.cue is not a descriptor;
                            // all actual descriptor contents are pinned separately.
                            if (action != 2 && action != 3)
                                throw new IOException("Source files or directories were added or renamed during verification; originals kept.");
                            if (next == 0) break;
                            if ((next & 3) != 0 || next < 12 + nameBytes || next > bytes - (uint)offset - 12)
                                throw new IOException("Invalid source inventory notification; originals kept.");
                            offset += (int)next;
                        }
                        // Windows retains changes between reads in this handle's
                        // kernel buffer; a zero-byte/failed read is never accepted.
                        Arm();
                    }
                    throw new IOException("Source inventory kept changing during verification; originals kept.");
                } catch (Exception error) { failure = error.Message; throw; }
            }
            public void Dispose() {
                if (disposed) return;
                disposed = true;
                if (pending && directory != null && !directory.IsInvalid) {
                    CancelIoEx(directory, overlapped);
                    uint ignored;
                    // Native memory must remain alive until cancellation completes.
                    GetOverlappedResult(directory, overlapped, out ignored, true);
                    pending = false;
                }
                if (directory != null) directory.Dispose();
                if (ready != null) ready.Dispose();
                if (overlapped != IntPtr.Zero) Marshal.FreeHGlobal(overlapped);
                if (buffer != IntPtr.Zero) Marshal.FreeHGlobal(buffer);
                for (int i = parents.Count - 1; i >= 0; i--) parents[i].Dispose();
                parents.Clear();
            }
        }
        public static InventoryGuard WatchInventory(string root) { return InventoryGuard.Open(root); }
        private sealed class OwnedEntry : IDisposable {
            internal string Path;
            internal bool Directory;
            internal SafeFileHandle Handle;
            public void Dispose() { if (Handle != null) { Handle.Dispose(); Handle = null; } }
        }
        public static void CreateOwnedDirectory(string path) {
            RequireWindows();
            // Unlike Directory.CreateDirectory, this never adopts an existing
            // directory. Callers may claim cleanup ownership only after success.
            string full = Path.GetFullPath(path);
            ValidateAncestorIdentity(full);
            using (SourceRemovalLeaseV128 parent = OpenDirectory(Path.GetDirectoryName(full))) {
                if (!CreateDirectoryW(NativePath(full), IntPtr.Zero))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not create a new private scratch directory.");
            }
        }
        public static SourceRemovalLeaseV128 CreatePrivateDirectory(string path) {
            RequireWindows();
            // Check the original spelling before Framework normalization can
            // discard a suffix from the leaf or an ancestor component.
            if (String.IsNullOrEmpty(path)) throw new IOException("Private publication directory path is missing.");
            ValidateAncestorIdentity(path);
            string full = Path.GetFullPath(path); ValidateAncestorIdentity(full);
            string leaf = Path.GetFileName(full);
            if (String.IsNullOrEmpty(leaf) || leaf.Length > 32766 || leaf.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || leaf.EndsWith(".", StringComparison.Ordinal) || leaf.EndsWith(" ", StringComparison.Ordinal))
                throw new IOException("Invalid private publication directory name.");
            // FILE_CREATE returns the exact new directory and its handle together.
            // A competing creator is refused; no pathname reopen can claim a
            // replacement between creation and the transaction lease handoff.
            using (SourceRemovalLeaseV128 parent = OpenDirectory(Path.GetDirectoryName(full))) {
                SafeFileHandle created = null; IntPtr descriptor = IntPtr.Zero, name = IntPtr.Zero, unicode = IntPtr.Zero;
                bool parentHeld = false; SafeFileHandle parentHandle = parent.parents[parent.parents.Count - 1];
                try {
                    string sid; uint size;
                    using (System.Security.Principal.WindowsIdentity identity = System.Security.Principal.WindowsIdentity.GetCurrent()) { sid = identity.User.Value; }
                    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW("D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;" + sid + ")", 1, out descriptor, out size))
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                    name = Marshal.StringToHGlobalUni(leaf);
                    UnicodeString value = new UnicodeString { Length = (ushort)(leaf.Length * 2), MaximumLength = (ushort)(leaf.Length * 2 + 2), Buffer = name };
                    unicode = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(UnicodeString))); Marshal.StructureToPtr(value, unicode, false);
                    parentHandle.DangerousAddRef(ref parentHeld);
                    ObjectAttributes attributes = new ObjectAttributes { Length = (uint)Marshal.SizeOf(typeof(ObjectAttributes)), RootDirectory = parentHandle.DangerousGetHandle(), ObjectName = unicode, Attributes = 0x40, SecurityDescriptor = descriptor };
                    IoStatusBlock status;
                    int result = NtCreateFile(out created, 0x100081, ref attributes, out status, IntPtr.Zero, 0x80, 1, 2, 0x200021, IntPtr.Zero, 0);
                    if (result != 0) throw new Win32Exception(unchecked((int)RtlNtStatusToDosError(result)), "Could not exclusively create private publication staging.");
                    if (created == null || created.IsInvalid || status.Status != IntPtr.Zero || status.Information.ToUInt64() != 2)
                        throw new IOException("Private publication directory creation was not confirmed; files retained.");
                    FileInformation information = Inspect(created);
                    if ((information.Attributes & 0x410) != 0x10) throw new IOException("Private publication staging is not an ordinary directory.");
                    // OpenDirectory installs its nonempty guard and relaxes write
                    // sharing for child moves while this exact create handle still
                    // denies rename/reparse changes. The returned lease owns that
                    // continuous protection through publication and rollback.
                    SourceRemovalLeaseV128 lease = OpenDirectory(full);
                    if (!String.Equals(lease.DirectoryIdentity, Identity(information), StringComparison.Ordinal)) {
                        lease.Dispose(); throw new IOException("Private publication directory identity changed; files retained.");
                    }
                    return lease;
                } finally {
                    if (created != null) created.Dispose();
                    if (parentHeld) parentHandle.DangerousRelease();
                    if (unicode != IntPtr.Zero) Marshal.FreeHGlobal(unicode);
                    if (name != IntPtr.Zero) Marshal.FreeHGlobal(name);
                    if (descriptor != IntPtr.Zero) LocalFree(descriptor);
                }
            }
        }
        private static string Identity(FileInformation information) {
            return information.VolumeSerial.ToString("X8") + ":" + information.IndexHigh.ToString("X8") + information.IndexLow.ToString("X8");
        }
        public static void DeleteOwned(string path, string root) { DeleteOwnedCore(path, root, null, 0); }
        public static void DeleteOwnedVerified(string path, string root, string identity, int maximumEntries) {
            if (String.IsNullOrEmpty(identity)) throw new IOException("Scratch ownership was not captured; files retained.");
            if (maximumEntries < 1) throw new ArgumentOutOfRangeException("maximumEntries");
            DeleteOwnedCore(path, root, identity, maximumEntries);
        }
        private static void DeleteOwnedCore(string path, string root, string identity, int maximumEntries) {
            RequireWindows();
            string full = Path.GetFullPath(path).TrimEnd('\\', '/');
            string prefix = Path.GetFullPath(root).TrimEnd('\\', '/') + Path.DirectorySeparatorChar;
            if (!full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) || full.Substring(prefix.Length).IndexOf(':') >= 0)
                throw new IOException("Cleanup path is outside its owned directory; files kept.");
            List<SafeFileHandle> ancestors = new List<SafeFileHandle>();
            List<OwnedEntry> entries = new List<OwnedEntry>();
            try {
                foreach (string ancestor in Ancestors(full)) ancestors.Add(OpenHandle(ancestor, true, false));
                Queue<string> pending = new Queue<string>(); pending.Enqueue(full);
                while (pending.Count > 0) {
                    string current = pending.Dequeue();
                    FileAttributes attributes = File.GetAttributes(current);
                    if ((attributes & FileAttributes.ReparsePoint) != 0)
                        throw new IOException("Cleanup contains a link; files kept: " + current);
                    bool directory = (attributes & FileAttributes.Directory) != 0;
                    // The handle rechecks type and links after the pathname inspection.
                    // Keep every handle until preflight completes: a failed scan removes nothing.
                    OwnedEntry entry = new OwnedEntry { Path = current, Directory = directory, Handle = OpenHandle(current, directory, true) };
                    entries.Add(entry);
                    if (entries.Count == 1 && identity != null && !String.Equals(identity, Identity(Inspect(entry.Handle)), StringComparison.Ordinal))
                        throw new IOException("Scratch directory was replaced; all files retained.");
                    if (directory) foreach (string child in System.IO.Directory.EnumerateFileSystemEntries(current)) {
                        if (maximumEntries > 0 && entries.Count + pending.Count >= maximumEntries)
                            throw new IOException("Scratch cleanup entry limit exceeded; all files retained.");
                        pending.Enqueue(child);
                    }
                }
                // Children precede parents. A concurrently created untracked child makes
                // its parent deletion fail; no pathname traversal/delete fallback is used.
                for (int i = entries.Count - 1; i >= 0; i--) {
                    MarkForDeletion(entries[i].Handle);
                    entries[i].Dispose();
                }
            } finally {
                for (int i = entries.Count - 1; i >= 0; i--) entries[i].Dispose();
                for (int i = ancestors.Count - 1; i >= 0; i--) ancestors[i].Dispose();
            }
        }
        private static void MarkForDeletion(SafeFileHandle handle) {
            FileDisposition disposition = new FileDisposition(); disposition.DeleteFile = 1;
            if (!SetFileInformationByHandle(handle, 4, ref disposition, 1)) {
                int error = Marshal.GetLastWin32Error();
                throw new Win32Exception(error, "File could not be removed safely. (" + error + ": " + new Win32Exception(error).Message + ")");
            }
        }
        private static SourceRemovalLeaseV128 OpenCore(string path, string root, bool removal) {
            if (Environment.OSVersion.Platform != PlatformID.Win32NT)
                throw new PlatformNotSupportedException("Verified original removal requires Windows; original kept on this platform.");
            string full = Path.GetFullPath(path);
            string prefix = Path.GetFullPath(root).TrimEnd('\\', '/') + Path.DirectorySeparatorChar;
            if (!full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) throw new IOException("Source is outside SRC; original kept.");
            if (full.Substring(prefix.Length).IndexOf(':') >= 0) throw new IOException("Alternate source streams are not removable; original kept.");
            SourceRemovalLeaseV128 lease = new SourceRemovalLeaseV128();
            lease.canDelete = removal;
            try {
                // Pin and inspect each ancestor from the filesystem root down. This
                // prevents a parent being renamed/replaced with a junction after checking.
                foreach (string ancestor in Ancestors(full)) lease.parents.Add(OpenHandle(ancestor, true, false));
                SafeFileHandle file = OpenHandle(full, false, removal);
                try {
                    if (removal && Inspect(file).Links > 1)
                        throw new IOException("Original has multiple hardlinks; keeping it and its complete source set.");
                    // Keep the stream buffer small for descriptor and metadata reads.
                    // HashStream still reads large ordinary media in 1 MiB chunks.
                    lease.stream = new FileStream(file, FileAccess.Read, 4096, false);
                }
                catch { file.Dispose(); throw; }
                return lease;
            } catch { lease.Dispose(); throw; }
        }
        public static string HashStream(Stream input, Action<long,long> progress) {
            long length = input.Length, total = 0;
            int capacity = (int)Math.Max(1L, Math.Min(1048576L, length));
            byte[] buffer = new byte[capacity];
            Stopwatch clock = progress == null ? null : Stopwatch.StartNew();
            if (progress != null) progress(0, length);
            using (SHA256 sha = SHA256.Create()) {
                int read;
                while ((read = input.Read(buffer, 0, buffer.Length)) > 0) {
                    sha.TransformBlock(buffer, 0, read, buffer, 0); total += read;
                    if (progress != null && clock.ElapsedMilliseconds >= 150) { progress(total, length); clock.Restart(); }
                }
                sha.TransformFinalBlock(new byte[0], 0, 0);
                if (total != length) throw new IOException("Original verification read was incomplete; original kept.");
                if (progress != null) progress(total, length);
                return BitConverter.ToString(sha.Hash).Replace("-", "");
            }
        }
        public void Verify(string expected, Action<long,long> progress) {
            if (disposed) throw new ObjectDisposedException("SourceRemovalLease");
            verified = false;
            if (String.IsNullOrEmpty(expected)) throw new IOException("Expected source hash is missing; original kept.");
            stream.Position = 0;
            if (!String.Equals(HashStream(stream, progress), expected, StringComparison.OrdinalIgnoreCase))
                throw new IOException("Original changed during processing; keeping its complete source set.");
            verified = true;
        }
        public void Delete() {
            if (disposed || !verified || !canDelete) throw new IOException("Source was not verified through its deletion handle; original kept.");
            FileDisposition disposition = new FileDisposition(); disposition.DeleteFile = 1;
            // The structure contains a Windows BOOLEAN (one byte), not a BOOL.
            if (!SetFileInformationByHandle(stream.SafeFileHandle, 4, ref disposition, 1)) {
                int error = Marshal.GetLastWin32Error();
                throw new Win32Exception(error, "Original could not be removed; keeping it. (" + error + ": " + new Win32Exception(error).Message + ")");
            }
            Dispose();
        }
        public void Dispose() {
            if (disposed) return;
            disposed = true;
            try {
                if (stream != null) { stream.Dispose(); stream = null; }
                if (directoryGuard != null) { directoryGuard.Dispose(); directoryGuard = null; }
            }
            finally {
                for (int i = parents.Count - 1; i >= 0; i--) parents[i].Dispose();
                parents.Clear();
            }
        }
    }
}
'@
}

function Move-SourcePolicyPublicationPath([string]$Source,[string]$Destination,[bool]$Folder) {
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::MoveForPublication($Source,$Destination,$Folder)
}

function Get-SourcePolicyPublicationTargets([object[]]$Targets) {
    foreach($target in $Targets) {
        $target
        if($target.PSObject.Properties['AlternatePath'] -and $target.AlternatePath -and
           -not $target.Destination.Equals($target.AlternatePath,[StringComparison]::OrdinalIgnoreCase)) {
            [pscustomobject]@{Destination=[string]$target.AlternatePath;Folder=[bool]$target.Folder}
        }
    }
}

function Get-SourcePolicyProgressAction([scriptblock]$Progress,[string]$Stage,[string]$Detail,[scriptblock]$CancellationCheck=$null,[Management.Automation.PSCmdlet]$Caller=$null) {
    if (-not $Progress -and -not $CancellationCheck -and -not $Caller) {return $null}
    $callback={param([long]$done,[long]$total)
        # Engine Stop is unconditional, even without an application callback.
        if($Caller -and $Caller.Stopping){throw [Management.Automation.PipelineStoppedException]::new()}
        # Keep trusted cancellation outside the best-effort renderer. Leave
        # the completed hash for verification, including any genuine mismatch.
        if($CancellationCheck -and ($done -eq 0 -or $done -lt $total)){& $CancellationCheck}
        if($Progress){try {& $Progress $Stage $Detail $done $total | Out-Null} catch {}}
    }.GetNewClosure()
    return [Action[long,long]]$callback
}

function Open-SourcePolicyRemovalLease([string]$Path,[string]$Root) {
    # Deliberate test boundary. Production never falls back to pathname deletion.
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::Open($Path,$Root)
}

function Open-SourcePolicyInventoryGuard([string]$Root) {
    # Explicit test boundary, like the source/output lease factories. Production
    # refuses removal if the real source tree cannot be monitored safely.
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::WatchInventory($Root)
}

function Assert-SourcePolicyInventoryGuard($Plan,$Guard) {
    try {
        if (-not $Guard) {throw 'Source inventory guard is unavailable.'}
        $Guard.AssertUnchanged()
    } catch {
        $Plan.BlockReason='Source inventory changed or could not be monitored during final verification; remaining originals kept. '+$_.Exception.Message
        throw $Plan.BlockReason
    }
}

function Open-SourcePolicyDirectoryLease([string]$Path) {
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::OpenDirectory($Path)
}

function Open-SourcePolicyReadDirectoryLease([string]$Path) {
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::OpenDirectoryRead($Path)
}

function Remove-SourcePolicyOwnedPath([string]$Path,[string]$Root,[string]$Identity,[int]$MaximumEntries=0) {
    # Only callers that created/own a staging or backup entry may use this API.
    # The strict root boundary is mandatory; never use it for source originals.
    Initialize-SourcePolicyNative
    if($PSBoundParameters.ContainsKey('Identity')) {
        [OptiMiyoo.SourceRemovalLeaseV128]::DeleteOwnedVerified($Path,$Root,$Identity,$MaximumEntries)
    } else {[OptiMiyoo.SourceRemovalLeaseV128]::DeleteOwned($Path,$Root)}
}

function New-SourcePolicyOwnedDirectory([string]$Path) {
    Initialize-SourcePolicyNative
    [OptiMiyoo.SourceRemovalLeaseV128]::CreateOwnedDirectory($Path)
}

function Open-SourcePolicyPrivateDirectory([string]$Path) {
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::CreatePrivateDirectory($Path)
}

function Open-SourcePolicyReadLease([string]$Path,[string]$Root) {
    Assert-SourcePolicyPath $Path $Root
    Initialize-SourcePolicyNative
    return [OptiMiyoo.SourceRemovalLeaseV128]::OpenRead($Path)
}

function Open-VerifiedSourcePolicyFile {
    [CmdletBinding()]
    param([string]$Path,[string]$ExpectedHash,[string]$Root,[scriptblock]$Progress=$null,[switch]$ReadOnly,[scriptblock]$CancellationCheck=$null)
    if($CancellationCheck){& $CancellationCheck}
    Assert-SourcePolicyPath $Path $Root
    $lease=$null;$transferred=$false
    try {
        if ($ReadOnly) {$lease=Open-SourcePolicyReadLease $Path $Root}
        else {$lease=Open-SourcePolicyRemovalLease $Path $Root}
        $verifyAction=Get-SourcePolicyProgressAction $Progress 'Checking originals' $Path -CancellationCheck $CancellationCheck -Caller $PSCmdlet
        $lease.Verify($ExpectedHash,$verifyAction)
        $transferred=$true
        return $lease
    } finally {if (-not $transferred -and $lease) {$lease.Dispose()}}
}

function Remove-SourcePolicyFile([string]$Path,$Lease) {
    if (-not $Lease) {throw 'Verified deletion handle is missing; original kept.'}
    $Lease.Delete()
    if (Test-Path -LiteralPath $Path) {throw 'An original is still present at this path; it was not deleted by pathname.'}
}

function Open-SourcePolicyOutputs {
    [CmdletBinding()]
    param([object[]]$Outputs,[scriptblock]$Progress=$null,[switch]$ForPublication,[Collections.Generic.List[IDisposable]]$PublicationLocks=$null,$OutputLocks=$null,[scriptblock]$CancellationCheck=$null)
    if($ForPublication -and $CancellationCheck){throw 'Publication cannot be interrupted during installation.'}
    if($null -ne $OutputLocks -and ($ForPublication -or $OutputLocks -isnot [Collections.Generic.List[IDisposable]] -or $OutputLocks.Count -ne 0)){throw 'Output verification requires an empty caller-owned output lease collection outside publication mode.'}
    $locks=$OutputLocks
    if($null -eq $locks){$locks=New-Object 'System.Collections.Generic.List[System.IDisposable]'}
    if($ForPublication){
        if($null -eq $PublicationLocks){throw 'Publication requires a caller-owned output lease collection.'}
        $locks=$PublicationLocks
    }elseif($null -ne $PublicationLocks){throw 'Publication leases require publication verification mode.'}
    $firstLock=$locks.Count
    $transferred=$false
    try {
        foreach ($output in $Outputs) {
            $files=New-Object 'System.Collections.Generic.List[object]'
            Assert-PlainOutputParents $output.Destination ([IO.Path]::GetPathRoot($output.Destination))
            $item=Get-Item -LiteralPath $output.Destination -Force -ErrorAction Stop
            if ([bool]$item.PSIsContainer -ne [bool]$output.Folder -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Verified output was replaced or linked; original kept.'}
            if ($output.Folder) {
                if ($null -eq $output.Manifest -or $output.Manifest.get_Count() -eq 0) {throw 'Output manifest is missing; original kept.'}
                $prefix=[IO.Path]::GetFullPath($output.Destination).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
                $seen=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($name in $output.Manifest.get_Keys()) {
                    if ([string]::IsNullOrWhiteSpace($name) -or [IO.Path]::IsPathRooted($name)) {throw 'Output manifest has an unsafe path; originals kept.'}
                    foreach ($part in ($name -split '[\\/]')) {
                        if ($part -in '', '.', '..' -or $part -match '[<>:"|?*\x00-\x1f]' -or $part.EndsWith('.',[StringComparison]::Ordinal) -or $part.EndsWith(' ',[StringComparison]::Ordinal) -or $part -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') {throw 'Output manifest has an unsafe path; originals kept.'}
                    }
                    $path=[IO.Path]::GetFullPath((Join-Path $output.Destination $name))
                    if (-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or $seen.ContainsKey($path)) {throw 'Output manifest escapes its folder or repeats a file; originals kept.'}
                    $seen[$path]=$true
                    $expectedLength=$null;if($ForPublication){$expectedLength=$output.Manifest[$name].Length}
                    $files.Add(@{Path=$path; Hash=$output.Manifest[$name].Hash; Length=$expectedLength})
                }
            } else {
                $expectedLength=$null;if($ForPublication){$expectedLength=$output.Length}
                $files.Add(@{Path=$output.Destination; Hash=$output.Hash; Length=$expectedLength})
            }
            foreach ($file in $files) {
                if (-not $file.Hash) {throw 'Expected output hash is missing; original kept.'}
                if ($ForPublication -and ($null -eq $file.Length -or [long]$file.Length -lt 0)) {throw 'Expected publication output length is missing or invalid.'}
                Initialize-SourcePolicyNative
                if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
                    # Retain each verified member and its ancestor identities.
                    # Publication still needs to move sibling playlists and remove
                    # old backups, so its ancestor handles permit those writes.
                    if ($ForPublication) {$lock=[OptiMiyoo.SourceRemovalLeaseV128]::OpenReadForPublication($file.Path)}
                    else {$lock=[OptiMiyoo.SourceRemovalLeaseV128]::OpenRead($file.Path)}
                    $stream=$lock.Stream
                } else {
                    $lock=[IO.File]::Open($file.Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read); $stream=$lock
                }
                $locks.Add($lock)
                if ($ForPublication -and $stream.Length -ne [long]$file.Length) {throw ('Installed output length does not match the verified publication: '+$file.Path)}
                $hashCallback=Get-SourcePolicyProgressAction $Progress 'Checking installed outputs' $file.Path -CancellationCheck $CancellationCheck -Caller $PSCmdlet
                $hash=[OptiMiyoo.SourceRemovalLeaseV128]::HashStream($stream,$hashCallback)
                if ($hash -ne $file.Hash) {throw ('Output changed after verification; original kept: '+$file.Path)}
            }
            if ($output.Folder) {
                # Verify names after file/ancestor leases are held. A rename
                # before acquisition must not pass through a matching 8.3 alias.
                $actualNames=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
                $pending=New-Object 'System.Collections.Generic.Stack[string]'
                $pending.Push($output.Destination); $count=0
                while ($pending.Count -gt 0) {
                    foreach ($entry in @(Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop)) {
                        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Output contains a link; original kept.'}
                        if ($entry.PSIsContainer) {$pending.Push($entry.FullName)} else {
                            $count++;$full=[IO.Path]::GetFullPath($entry.FullName)
                            if(-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or -not $actualNames.Add($full.Substring($prefix.Length).Replace('\','/'))){throw 'Output file names changed; original kept.'}
                        }
                    }
                }
                if ($count -ne $output.Manifest.get_Count()) {throw 'Output file count changed; original kept.'}
                foreach($name in $output.Manifest.get_Keys()){
                    if(-not $actualNames.Contains($name.Replace('\','/'))){throw 'Output file names changed; original kept.'}
                }
            }
        }
        $transferred=$true
        # Publication and explicit non-publication sinks retain caller ownership
        # even if engine Stop interrupts this return before assignment completes.
        if($ForPublication){return}
        return ,$locks
    } finally {
        if (-not $transferred) {for($index=$firstLock;$index -lt $locks.Count;$index++){$locks[$index].Dispose()}}
    }
}

function Get-SourcePolicyDescriptorPaths([string]$Root,[scriptblock]$CancellationCheck=$null) {
    # One bounded inventory per planning/final-protection boundary, never per
    # candidate. Inspect directories as directories, regardless of their suffix.
    if($CancellationCheck){& $CancellationCheck | Out-Null}
    $rootLease=Open-SourcePolicyReadDirectoryLease $Root
    $pending=New-Object 'System.Collections.Generic.Queue[string]'
    $paths=New-Object 'System.Collections.Generic.List[string]'
    $pending.Enqueue([IO.Path]::GetFullPath($Root));$entries=0
    try {
        while($pending.Count) {
            if($CancellationCheck){& $CancellationCheck | Out-Null}
            $directory=$pending.Dequeue();$lease=Open-SourcePolicyReadDirectoryLease $directory
            try {
                foreach($path in [IO.Directory]::EnumerateFileSystemEntries($directory)) {
                    if(++$entries -gt 100000){throw 'Source descriptor inventory exceeds the 100,000-entry limit. Split the collection and retry; originals kept.'}
                    if($CancellationCheck -and ($entries -band 63) -eq 0){& $CancellationCheck | Out-Null}
                    $attributes=[IO.File]::GetAttributes($path)
                    if($attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Source descriptor inventory contains a link; originals kept.'}
                    if($attributes -band [IO.FileAttributes]::Directory){$pending.Enqueue($path)}
                    elseif([IO.Path]::GetExtension($path) -in @('.cue','.m3u','.m3u8')) {
                        if($paths.Count -ge 1024){throw 'Source descriptor inventory exceeds the 1,024-descriptor limit. Split the collection and retry; originals kept.'}
                        $paths.Add($path)
                    }
                }
            } finally {$lease.Dispose()}
        }
        if($CancellationCheck){& $CancellationCheck | Out-Null}
        return ,$paths.ToArray()
    } finally {$rootLease.Dispose()}
}

function Assert-SourcePolicyDescriptorBudget([string]$Root,[hashtable]$Snapshot) {
    if($Snapshot.Count -gt 1024){throw 'Source descriptor inventory exceeds the 1,024-descriptor limit. Split the collection and retry; originals kept.'}
    $prefix=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $bytes=0L;$ancestors=0L
    foreach($path in $Snapshot.Keys) {
        $full=[IO.Path]::GetFullPath($path);$record=$Snapshot[$path]
        if(-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetExtension($full) -notin @('.cue','.m3u','.m3u8')){throw 'Invalid source descriptor snapshot path; originals kept.'}
        if($record.Length -lt 0 -or $record.Length -gt 1048576 -or [string]$record.Hash -cnotmatch '^[0-9A-Fa-f]{64}$'){throw 'Source descriptor snapshot is invalid or exceeds the 1 MiB descriptor limit; originals kept.'}
        $bytes+=[long]$record.Length
        if($bytes -gt 67108864){throw 'Source descriptors exceed the 64 MiB combined limit. Split the collection and retry; originals kept.'}
        $parent=[IO.Path]::GetDirectoryName($full)
        while($parent) {
            if(++$ancestors -gt 16384){throw 'Source descriptors exceed the 16,384 ancestor-handle limit. Shorten the folders or split the collection; originals kept.'}
            $next=[IO.Directory]::GetParent($parent);$parent=$null;if($next){$parent=$next.FullName}
        }
    }
}

function Get-SourcePolicyDescriptorSnapshot([string]$Root) {
    # Deliberate filesystem boundary for planning-only tests. Direct callers must
    # freeze untracked descriptors too; an unknown descriptor at cleanup is unsafe.
    $snapshot=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase);$totalBytes=0L
    foreach($path in (Get-SourcePolicyDescriptorPaths $Root)) {
        $lease=Open-SourcePolicyReadLease $path $Root
        try {
            if($lease.Stream.Length -gt 1048576){throw 'Source descriptor exceeds the supported 1 MiB text limit; originals kept.'}
            $totalBytes+=$lease.Stream.Length
            if($totalBytes -gt 67108864){throw 'Source descriptors exceed the 64 MiB combined limit. Split the collection and retry; originals kept.'}
            $hash=[OptiMiyoo.SourceRemovalLeaseV128]::HashStream($lease.Stream,$null)
            $snapshot[$path]=[pscustomobject]@{Hash=$hash;Length=$lease.Stream.Length}
        } finally {$lease.Dispose()}
    }
    Assert-SourcePolicyDescriptorBudget $Root $snapshot
    return $snapshot
}

function New-SourcePolicyPlan([string]$Root,[string]$Policy,[hashtable]$DescriptorSnapshot=$null) {
    # Every source spelling keeps its own ownership and reporting state. Job
    # identifiers retain their existing comparison contract.
    $plan=[pscustomobject]@{Root=$Root; Policy=$Policy; Files=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)); Jobs=@{}; References=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)); ReferenceHashes=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)); DescriptorSnapshot=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)); BlockReason=''}
    if($Policy -eq 'Remove') {
        try {
            if($null -eq $DescriptorSnapshot){$DescriptorSnapshot=Get-SourcePolicyDescriptorSnapshot $Root}
            Assert-SourcePolicyDescriptorBudget $Root $DescriptorSnapshot
            foreach($path in $DescriptorSnapshot.Keys){$record=$DescriptorSnapshot[$path];$plan.DescriptorSnapshot[$path]=[pscustomobject]@{Hash=[string]$record.Hash;Length=[long]$record.Length}}
        } catch {$plan.BlockReason='Source descriptors could not be frozen safely; originals kept. '+$_.Exception.Message}
    }
    return $plan
}

function Add-SourcePolicyJob($Plan,[string]$Id,[string[]]$Paths,[string]$BlockReason='') {
    $unique=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase); $declared=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in $Paths) {
        $full=[IO.Path]::GetFullPath($path)
        if ($declared.ContainsKey($full)) {continue}
        $declared[$full]=$true
        # Preserve ownership even when a track is currently missing. If it appears
        # before a later job is planned, the earlier failed/skipped owner still protects it.
        if (-not $Plan.References.ContainsKey($full)) {$Plan.References[$full]=New-Object 'System.Collections.Generic.List[string]'}
        $Plan.References[$full].Add($Id)
        # A regular file on a short ASCII drive path needs no provider call.
        # Keep provider semantics for Unicode components, missing paths and
        # metadata errors. Probe again for each owner as files can change.
        $knownLeaf=$full.Length -lt 260 -and [regex]::IsMatch($full,'\A[A-Za-z]:\\[\x20-\x7E]+\z') -and
            $full.IndexOf(':',2) -lt 0 -and [IO.File]::Exists($full)
        if (-not $knownLeaf -and -not (Test-Path -LiteralPath $full -PathType Leaf)) {continue}
        $unique[$full]=$true
        if (-not $Plan.Files.ContainsKey($full)) {
            $Plan.Files[$full]=[pscustomobject]@{Path=$full; Owners=$Plan.References[$full]; State='Kept'; Reason='Not processed successfully.'}
        }
    }
    $Plan.Jobs[$Id]=[pscustomobject]@{Paths=@($unique.Keys); Hashes=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)); Outputs=@(); Succeeded=$false; BlockReason=$BlockReason}
    if ($Plan.Policy -ne 'Remove') {return}
    foreach ($full in @($unique.Keys | Where-Object {[IO.Path]::GetExtension($_) -ieq '.cue'})) {
        $snapshot=$null; $sha=$null
        try {
            Assert-SourcePolicyPath $full $Plan.Root
            $snapshot=[IO.File]::Open($full,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
            if ($snapshot.Length -gt 1048576) {throw 'CUE exceeds the supported 1 MiB text limit.'}
            # Re-read while held: the reference list must describe the same CUE
            # whose starting hash will guard the ownership graph during cleanup.
            if (Get-Command Get-CueFiles -ErrorAction SilentlyContinue) {
                foreach ($name in @(Get-CueFiles $full)) {
                    $reference=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetDirectoryName($full)) $name))
                    if (-not $declared.ContainsKey($reference)) {throw 'CUE references changed during planning.'}
                }
            }
            $sha=[Security.Cryptography.SHA256]::Create()
            $hash=[BitConverter]::ToString($sha.ComputeHash($snapshot)).Replace('-','')
            if ($Plan.ReferenceHashes.ContainsKey($full) -and $Plan.ReferenceHashes[$full] -ne $hash) {throw 'A shared CUE changed during planning.'}
            if ($Plan.DescriptorSnapshot.ContainsKey($full)) {
                if($Plan.DescriptorSnapshot[$full].Hash -cne $hash -or $Plan.DescriptorSnapshot[$full].Length -ne $snapshot.Length){throw 'A source CUE changed from the frozen descriptor baseline.'}
            } else {
                $Plan.DescriptorSnapshot[$full]=[pscustomobject]@{Hash=$hash;Length=$snapshot.Length}
                Assert-SourcePolicyDescriptorBudget $Plan.Root $Plan.DescriptorSnapshot
            }
            $Plan.ReferenceHashes[$full]=$hash
        } catch {$Plan.BlockReason='Source references could not be frozen safely; originals kept for this batch. '+$_.Exception.Message}
        finally {if ($sha) {$sha.Dispose()}; if ($snapshot) {$snapshot.Dispose()}}
    }
}

function Complete-SourcePolicyJob($Plan,[string]$Id,[hashtable]$Hashes,[object[]]$Outputs) {
    $job=$Plan.Jobs[$Id]
    $job.Hashes=$Hashes; $job.Outputs=$Outputs; $job.Succeeded=$true
}

function Set-SourcePolicyCleanupEligibility($Plan) {
    $invalidJobs=@{}
    foreach ($id in $Plan.Jobs.Keys) {
        $job=$Plan.Jobs[$id]
        if (-not $job.Succeeded -or $job.BlockReason) {continue}
        if ($null -eq $job.Outputs -or @($job.Outputs).Count -eq 0) {$invalidJobs[$id]='Verified outputs are missing; complete source set kept.'; continue}
        foreach ($path in $job.Paths) {
            if ($null -eq $job.Hashes -or -not $job.Hashes.ContainsKey($path) -or -not $job.Hashes[$path]) {$invalidJobs[$id]='Source verification is incomplete; complete source set kept.'; break}
        }
    }
    foreach ($file in $Plan.Files.Values) {
        $expected=$null; $eligible=$true
        foreach ($id in $file.Owners) {
            $job=$Plan.Jobs[$id]
            if ($invalidJobs.ContainsKey($id)) {$eligible=$false; $file.State='Failed'; $file.Reason=$invalidJobs[$id]; break}
            if (-not $job.Succeeded -or $job.BlockReason) {
                $eligible=$false; $file.Reason='A dependent output was skipped or failed.'
                if ($job.BlockReason) {$file.Reason=$job.BlockReason}
                break
            }
            if (-not $job.Hashes.ContainsKey($file.Path) -or -not $job.Hashes[$file.Path]) {
                $eligible=$false; $file.Reason='Source copy was not verified.'; break
            }
            if ($expected -and $expected -ne $job.Hashes[$file.Path]) {
                $eligible=$false; $file.State='Failed'; $file.Reason='Source changed between dependent jobs.'; break
            }
            $expected=$job.Hashes[$file.Path]
        }
        if ($eligible) {$file.State='Ready'}
    }
}

function New-OptiPlaylistReferenceBudget {
    return @{Count=0L;Characters=0L}
}

function Get-OptiPlaylistReferenceCandidates([string]$Reference,[hashtable]$Budget) {
    if($null -eq $Budget -or -not $Budget.ContainsKey('Count') -or -not $Budget.ContainsKey('Characters') -or
       ($Budget['Count'] -isnot [long] -and $Budget['Count'] -isnot [int]) -or ($Budget['Characters'] -isnot [long] -and $Budget['Characters'] -isnot [int]) -or
       $Budget['Count'] -lt 0 -or $Budget['Count'] -gt 65536 -or $Budget['Characters'] -lt 0 -or $Budget['Characters'] -gt 16777216){throw 'Invalid playlist reference expansion budget.'}
    if([string]::IsNullOrEmpty($Reference)){return}
    # Consumers differ: some preserve whitespace, some trim its right side,
    # and some trim both sides. Protect every distinct literal path they can use.
    $trimmed=$Reference.Trim();$spellings=New-Object 'Collections.Generic.List[string]'
    $asciiWhitespace=[char[]]@(9,10,11,12,13,32)
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($spelling in @($Reference,$Reference.TrimEnd(),$trimmed,$Reference.TrimEnd($asciiWhitespace),$Reference.Trim($asciiWhitespace))){
        if(-not $spelling -or -not $seen.Add($spelling)){continue}
        if(-not [StringComparer]::Ordinal.Equals($spelling,$Reference) -and $spelling.StartsWith('#',[StringComparison]::Ordinal)){continue}
        if(-not [StringComparer]::Ordinal.Equals($spelling,$trimmed)){
            # Indentation tabs and a padded drive/URI cannot be literal Windows
            # names. Let their trimmed interpretation reach the existing URI,
            # device and stream checks. Legal spaces/NBSP remain significant.
            $literal=$spelling -notmatch '[<>"|?*\x00-\x1f]'
            $colon=$spelling.IndexOf(':')
            if($colon -ge 0 -and ($colon -ne 1 -or $spelling[0] -notmatch '[A-Za-z]' -or $spelling.IndexOf(':',2) -ge 0)){$literal=$false}
            foreach($part in $spelling.Replace('/','\').Split('\')){
                if($part -notin '.','..' -and ($part.EndsWith(' ',[StringComparison]::Ordinal) -or $part.EndsWith('.',[StringComparison]::Ordinal))){$literal=$false;break}
            }
            if(-not $literal){continue}
        }
        # Keep the original trimmed spelling even when unsafe: callers must
        # still refuse it, rather than silently treating it as no reference.
        $spellings.Add($spelling)
    }
    # Count every whitespace and archive-member interpretation before emitting
    # candidates or allocating prefixes. All spellings share one line budget.
    $count=0L;$characters=0L
    foreach($spelling in $spellings){
        $count++;$characters+=$spelling.Length
        if($count -gt 128){throw 'Playlist reference expansion exceeds its 128-candidate line budget.'}
        if($count -gt 65536-$Budget['Count'] -or $characters -gt 16777216-$Budget['Characters']){throw 'Playlist reference expansion exceeds its descriptor budget.'}
        for($separator=$spelling.IndexOf('#');$separator -ge 0;$separator=$spelling.IndexOf('#',$separator+1)){
            if($separator -eq 0){continue}
            $count++;$characters+=$separator
            if($count -gt 128){throw 'Playlist reference expansion exceeds its 128-candidate line budget.'}
            if($count -gt 65536-$Budget['Count'] -or $characters -gt 16777216-$Budget['Characters']){throw 'Playlist reference expansion exceeds its descriptor budget.'}
        }
    }
    $Budget['Count']+=$count;$Budget['Characters']+=$characters
    foreach($spelling in $spellings){
        $spelling
        for($separator=$spelling.IndexOf('#');$separator -ge 0;$separator=$spelling.IndexOf('#',$separator+1)){
            if($separator -gt 0){$spelling.Substring(0,$separator)}
        }
    }
}

function Get-OptiPlaylistGuardCandidates([string]$Reference,[hashtable]$Budget,[switch]$Utf8Preamble,[string]$EmptyLabelError) {
    if($Utf8Preamble -and $Reference.Length -ge 8192){throw 'Playlist literal preamble interpretation exceeds its 8,192-character line limit.'}
    # Each interpretation names media before the VICE display-label separator.
    $separator=$Reference.IndexOf('|',[StringComparison]::Ordinal)
    if($separator -ge 0){
        $Reference=$Reference.Substring(0,$separator)
        if($EmptyLabelError -and [string]::IsNullOrWhiteSpace($Reference)){throw $EmptyLabelError}
    }
    if(-not $Utf8Preamble){
        if([string]::IsNullOrWhiteSpace($Reference) -or $Reference.StartsWith('#',[StringComparison]::Ordinal)){return}
        Get-OptiPlaylistReferenceCandidates $Reference $Budget
        return
    }
    # Some cores read EF BB BF as a literal first filename character. Protect
    # both interpretations, including a marker before an empty/comment record.
    # These candidates can deny a write/removal; they never establish ownership.
    $literal=([string][char]0xFEFF)+$Reference
    $null=Get-OptiPlaylistReferenceCandidates '' $Budget
    $working=@{Count=[long]$Budget['Count'];Characters=[long]$Budget['Characters']}
    $initialCount=$working['Count'];$values=New-Object 'Collections.Generic.List[string]'
    $spellings=@($Reference,$literal)
    for($interpretation=0;$interpretation -lt $spellings.Count;$interpretation++){
        $spelling=$spellings[$interpretation]
        if([string]::IsNullOrWhiteSpace($spelling) -or $spelling.StartsWith('#',[StringComparison]::Ordinal)){continue}
        $candidates=@(Get-OptiPlaylistReferenceCandidates $spelling $working)
        if($working['Count']-$initialCount -gt 128){throw 'Playlist reference expansion exceeds its 128-candidate line budget.'}
        foreach($candidate in $candidates){
            if($interpretation -eq 1){
                # The derived literal must be representable on Windows. Its
                # leading marker cannot form a drive prefix; do not turn a
                # decoded absolute path or indentation tab into a false refusal.
                if($candidate -match '[<>:"|?*\x00-\x1f]'){continue}
                $representable=$true
                foreach($part in $candidate.Replace('/','\').Split('\')){
                    if($part -notin '.','..' -and ($part.EndsWith(' ',[StringComparison]::Ordinal) -or $part.EndsWith('.',[StringComparison]::Ordinal))){$representable=$false;break}
                }
                if(-not $representable){continue}
            }
            $values.Add($candidate)
        }
    }
    # Commit the shared budget and emit only after both interpretations fit.
    $Budget['Count']=$working['Count'];$Budget['Characters']=$working['Characters']
    $values.ToArray()
}

function Add-SourcePolicyPlaylistProtection($Plan,$Context,[string]$Path,[IO.Stream]$Stream,[scriptblock]$CancellationCheck=$null) {
    # Read only the already verified, held source descriptor. Never follow a
    # playlist to another filesystem root or change its bytes or job ownership.
    try {
        if($CancellationCheck){& $CancellationCheck | Out-Null}
        $length=$Stream.Length
        if($length -gt 1048576){throw 'Source playlist exceeds the 1 MiB descriptor limit; originals kept.'}
        $Stream.Position=0
        $bytes=[byte[]]::new([int]$length)
        $readOffset=0
        while($readOffset -lt $bytes.Length){
            if($CancellationCheck){& $CancellationCheck | Out-Null}
            $count=$Stream.Read($bytes,$readOffset,[Math]::Min(65536,$bytes.Length-$readOffset))
            if($count -le 0){throw 'Source playlist changed while reading; originals kept.'}
            $readOffset+=$count
        }
        if($Stream.Length -ne $length -or $Stream.ReadByte() -ne -1){throw 'Source playlist changed while reading; originals kept.'}
        $offset=0;$encoding=New-Object Text.UTF8Encoding($false,$true)
        if($bytes.Length -ge 4 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254 -and $bytes[2] -eq 0 -and $bytes[3] -eq 0){$encoding=New-Object Text.UTF32Encoding($false,$true,$true);$offset=4}
        elseif($bytes.Length -ge 4 -and $bytes[0] -eq 0 -and $bytes[1] -eq 0 -and $bytes[2] -eq 254 -and $bytes[3] -eq 255){$encoding=New-Object Text.UTF32Encoding($true,$true,$true);$offset=4}
        elseif($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191){$offset=3}
        elseif($bytes.Length -ge 2 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254){$encoding=New-Object Text.UnicodeEncoding($false,$true,$true);$offset=2}
        elseif($bytes.Length -ge 2 -and $bytes[0] -eq 254 -and $bytes[1] -eq 255){$encoding=New-Object Text.UnicodeEncoding($true,$true,$true);$offset=2}
        $text=$encoding.GetString($bytes,$offset,$bytes.Length-$offset)
        if($text.IndexOf([char]0) -ge 0){throw 'Source playlist contains invalid text; originals kept.'}
        $lines=$text -split '\r\n|\n|\r',16385
        if($lines.Count -gt 16384){throw 'Source playlist exceeds the 16,384-line limit. Split the playlist and retry; originals kept.'}
        $parent=[IO.Path]::GetDirectoryName($Path)
        $prefix=[IO.Path]::GetFullPath($Plan.Root).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
        $referenceBudget=New-OptiPlaylistReferenceBudget;$lineNumber=0
        foreach($line in $lines) {
            if($CancellationCheck -and ($lineNumber -band 31) -eq 0){& $CancellationCheck | Out-Null}
            $lineNumber++
            if($line.Length -gt 8192){throw 'Source playlist exceeds the 8,192-character line limit; originals kept.'}
            foreach($name in (Get-OptiPlaylistGuardCandidates -Reference $line -Budget $referenceBudget -Utf8Preamble:($offset -eq 3 -and $lineNumber -eq 1) -EmptyLabelError 'Source playlist has a label without a filename; originals kept.')) {
                if($name.StartsWith('file://',[StringComparison]::OrdinalIgnoreCase)){throw 'Source playlist has an unsupported local file URI; originals kept.'}
                if($name -match '^[A-Za-z][A-Za-z0-9+.-]+://'){continue}
                $relative=$name.Replace('/',[IO.Path]::DirectorySeparatorChar).Replace('\',[IO.Path]::DirectorySeparatorChar)
                if($relative.StartsWith('\\?\',[StringComparison]::Ordinal) -or $relative.StartsWith('\\.\',[StringComparison]::Ordinal)){throw 'Source playlist has an unsupported device path; originals kept.'}
                if($relative -match '^[A-Za-z]:(?:$|[^\\/])'){throw 'Source playlist has an ambiguous drive-relative path; originals kept.'}
                $colon=$relative.IndexOf(':');if($colon -ge 0 -and ($colon -ne 1 -or $relative.IndexOf(':',2) -ge 0)){throw 'Source playlist has an unsupported stream or path syntax; originals kept.'}
                if($relative.StartsWith('\',[StringComparison]::Ordinal) -and -not $relative.StartsWith('\\',[StringComparison]::Ordinal)){$full=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetPathRoot($parent),$relative.TrimStart('\')))}
                elseif([IO.Path]::IsPathRooted($relative)){$full=[IO.Path]::GetFullPath($relative)}
                else{$full=[IO.Path]::GetFullPath([IO.Path]::Combine($parent,$relative))}
                if(-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
                    if([IO.Path]::GetExtension($full) -in @('.cue','.m3u','.m3u8')){throw 'A retained source playlist references a descriptor outside SRC. Use a separate source collection or include its dependencies; originals kept.'}
                    continue
                }
                if($Plan.Files.ContainsKey($full)){[void]$Context.ProtectedPaths.Add($full)}
            }
        }
        if($CancellationCheck){& $CancellationCheck | Out-Null}
    } finally {$Stream.Position=0}
}

function Open-SourcePolicyCleanupContext($Plan,[scriptblock]$Progress=$null,$InventoryGuard=$null,$ContextOwner=$null,[scriptblock]$CancellationCheck=$null) {
    if($null -ne $ContextOwner -and ($ContextOwner -isnot [Management.Automation.PSReference] -or $null -ne $ContextOwner.Value)){throw 'Source cleanup requires an empty caller-owned context reference.'}
    if($Plan.Policy -ne 'Remove'){throw 'A cleanup context requires Remove policy.'}
    if($Plan.BlockReason){throw $Plan.BlockReason}
    $context=[pscustomobject]@{Plan=$Plan;InventoryGuard=$InventoryGuard;OwnsInventoryGuard=($null -eq $InventoryGuard);ReferenceLeases=([Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase));ProtectedPaths=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase));Disposed=$false}
    $context | Add-Member ScriptMethod Dispose {
        if($this.Disposed){return};$this.Disposed=$true;$failure=$null
        foreach($lease in $this.ReferenceLeases.Values){try{$lease.Dispose()}catch{if(-not $failure){$failure=$_}}}
        $this.ReferenceLeases.Clear()
        $this.ProtectedPaths.Clear()
        if($this.OwnsInventoryGuard -and $this.InventoryGuard){try{$this.InventoryGuard.Dispose()}catch{if(-not $failure){$failure=$_}}}
        if($failure){throw $failure}
    }
    $transferred=$false
    try {
        # Establish caller cleanup authority before acquiring native resources.
        # Engine Stop can interrupt return after the helper marks a transfer.
        if($ContextOwner){$ContextOwner.Value=$context}
        if($CancellationCheck){& $CancellationCheck | Out-Null}
        if(-not $context.InventoryGuard){$context.InventoryGuard=Open-SourcePolicyInventoryGuard $Plan.Root}
        Set-SourcePolicyCleanupEligibility $Plan
        if($CancellationCheck){& $CancellationCheck | Out-Null}
        Assert-SourcePolicyDescriptorBudget $Plan.Root $Plan.DescriptorSnapshot
        $actual=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach($path in (Get-SourcePolicyDescriptorPaths $Plan.Root -CancellationCheck $CancellationCheck)){[void]$actual.Add($path)}
        if($actual.Count -ne $Plan.DescriptorSnapshot.Count){throw 'Source descriptor inventory changed since planning; retry with the updated source collection. Originals kept.'}
        foreach($path in @($Plan.DescriptorSnapshot.Keys | Sort-Object)) {
            if($CancellationCheck){& $CancellationCheck | Out-Null}
            if(-not $actual.Contains($path)){throw 'Source descriptor inventory changed since planning; retry with the updated source collection. Originals kept.'}
            $record=$Plan.DescriptorSnapshot[$path]
            $removable=$Plan.Files.ContainsKey($path) -and $Plan.Files[$path].State -eq 'Ready'
            $lease=Open-VerifiedSourcePolicyFile $path $record.Hash $Plan.Root $Progress -ReadOnly:(-not $removable) -CancellationCheck $CancellationCheck
            $context.ReferenceLeases[$path]=$lease
            if($lease.Stream.Length -ne $record.Length){throw 'Source descriptor length differs from its frozen baseline; originals kept.'}
        }
        # A retained or untracked descriptor is not automatically represented in
        # job ownership. Reject any overlooked dependency while its bytes are held.
        foreach($path in $context.ReferenceLeases.Keys) {
            if($CancellationCheck){& $CancellationCheck | Out-Null}
            if($Plan.Files.ContainsKey($path) -and $Plan.Files[$path].State -eq 'Ready'){continue}
            if([IO.Path]::GetExtension($path) -in @('.m3u','.m3u8')){
                Add-SourcePolicyPlaylistProtection $Plan $context $path $context.ReferenceLeases[$path].Stream -CancellationCheck $CancellationCheck
                continue
            }
            if(-not (Get-Command Get-CueFiles -ErrorAction SilentlyContinue)){throw 'CUE reference validation is unavailable; originals kept.'}
            $referenceNumber=0
            foreach($name in @(Get-CueFiles $path)) {
                if($CancellationCheck -and ($referenceNumber -band 31) -eq 0){& $CancellationCheck | Out-Null}
                $referenceNumber++
                $reference=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetDirectoryName($path)) $name))
                if($Plan.Files.ContainsKey($reference) -and $Plan.Files[$reference].State -eq 'Ready'){throw 'A retained or untracked CUE still references an original selected for removal; include its complete source set before retrying. Originals kept.'}
            }
        }
        Assert-SourcePolicyInventoryGuard $Plan $context.InventoryGuard
        if($CancellationCheck){& $CancellationCheck | Out-Null}
        $transferred=$true
        return $context
    } finally {
        # Engine Stop bypasses catch before the caller receives this context.
        # Dispose releases its descriptors while preserving a borrowed guard.
        if(-not $transferred){$context.Dispose()}
    }
}

function Invoke-SourcePolicyCleanup($Plan,[scriptblock]$Report,[scriptblock]$Progress=$null,$InventoryGuard=$null,$CleanupContext=$null,[scriptblock]$CancellationCheck=$null) {
    if ($Plan.Policy -ne 'Remove') {return}
    if ($Plan.BlockReason) {
        foreach ($file in $Plan.Files.Values) {
            $file.Reason=$Plan.BlockReason
            if (@($file.Owners | Where-Object {$Plan.Jobs[$_].Succeeded}).Count -gt 0) {$file.State='Failed'}
        }
        & $Report 'WARNING' $Plan.BlockReason
        return
    }
    if(-not $CleanupContext){Set-SourcePolicyCleanupEligibility $Plan}
    elseif($CleanupContext.Disposed -or -not [object]::ReferenceEquals($Plan,$CleanupContext.Plan)){throw 'Source cleanup context is closed or belongs to another plan.'}
    if (@($Plan.Files.Values | Where-Object {$_.State -eq 'Ready'}).Count -eq 0) {
        foreach ($file in @($Plan.Files.Values | Sort-Object Path)) {
            $kind='KEPT'; if ($file.State -eq 'Failed') {$kind='WARNING'}
            & $Report $kind ($file.Path+' | '+$file.Reason)
        }
        return
    }
    $referenceLeases=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase); $ownsCleanupContext=$false; $cleanupCancelled=$false; $contextCancellation=$null
    # Both direct callers and the broker can cancel read-only verification.
    # Do not pass this callback into the connected deletion transaction.
    $contextCheck=$null
    if($CancellationCheck){
        $contextCancellation=[pscustomobject]@{Requested=$false}
        $cleanupCallback=$CancellationCheck
        $contextCheck={
            if(& $cleanupCallback){$contextCancellation.Requested=$true;throw [OperationCanceledException]::new('Source cleanup cancelled; originals kept.')}
        }.GetNewClosure()
    }
    try {
        try {
            # The host holds the complete context across its final snapshot.
            # Direct callers capture and own the same protection here.
            if(-not $CleanupContext){
                $ownsCleanupContext=$true
                $CleanupContext=Open-SourcePolicyCleanupContext $Plan $Progress -InventoryGuard $InventoryGuard -ContextOwner ([ref]$CleanupContext) -CancellationCheck $contextCheck
            }
            $InventoryGuard=$CleanupContext.InventoryGuard;$referenceLeases=$CleanupContext.ReferenceLeases
            Assert-SourcePolicyInventoryGuard $Plan $InventoryGuard
        } catch {
            $cancelledError=$false;$cause=$_.Exception
            while($cause){if($cause -is [OperationCanceledException]){$cancelledError=$true;break};$cause=$cause.InnerException}
            if($contextCancellation -and $contextCancellation.Requested -and $cancelledError){$cleanupCancelled=$true}
            elseif(-not $Plan.BlockReason){$Plan.BlockReason='Source inventory or CUE descriptors could not be protected; remaining originals kept. '+$_.Exception.Message}
        }
        if (-not $Plan.BlockReason -and -not $cleanupCancelled) {
            # Validate connected ownership components together. A changed source
            # must not leave a retained CUE without its unchanged tracks. Independent
            # games use bounded sets of source/output handles, not whole-batch locks.
            $visited=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase); $expandedJobs=@{}
            foreach ($start in @($Plan.Files.Keys | Sort-Object)) {
                if ($Plan.BlockReason) {break}
                if ($visited.ContainsKey($start)) {continue}
                if ($CancellationCheck -and (& $CancellationCheck)) {$cleanupCancelled=$true;break}
                $pending=New-Object 'System.Collections.Generic.Queue[string]'
                $component=New-Object 'System.Collections.Generic.List[object]'
                $pending.Enqueue($start); $visited[$start]=$true
                while ($pending.Count -gt 0) {
                    $file=$Plan.Files[$pending.Dequeue()]; $component.Add($file)
                    foreach ($id in $file.Owners) {
                        # Each job connects its whole source set. Expanding that
                        # same set for every track makes a large job quadratic.
                        if ($expandedJobs.ContainsKey($id)) {continue}
                        $expandedJobs[$id]=$true
                        foreach ($path in $Plan.Jobs[$id].Paths) {
                            if ($Plan.Files.ContainsKey($path) -and -not $visited.ContainsKey($path)) {$visited[$path]=$true; $pending.Enqueue($path)}
                        }
                    }
                }
                $candidates=@($component | Where-Object {$_.State -eq 'Ready'})
                if ($candidates.Count -eq 0) {continue}
                if(@($component | Where-Object {$CleanupContext.ProtectedPaths.Contains($_.Path)}).Count -gt 0){
                    foreach($file in $candidates){$file.State='Kept';$file.Reason='A retained source playlist references this source set; originals kept.'}
                    continue
                }
                # A snapshot mismatch already discovered between dependent jobs
                # protects the complete connected set, just like a final hash mismatch.
                if (@($component | Where-Object {$_.State -eq 'Failed'}).Count -gt 0) {
                    foreach ($file in $candidates) {$file.State='Kept'; $file.Reason='A dependent original changed; complete source set kept.'}
                    continue
                }
                $owners=@{}; $outputs=New-Object 'System.Collections.Generic.List[object]'; $locks=New-Object 'Collections.Generic.List[IDisposable]'; $leases=[Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase); $bad=$false
                foreach ($file in $candidates) {foreach ($id in $file.Owners) {$owners[$id]=$true}}
                foreach ($id in $owners.Keys) {foreach ($output in $Plan.Jobs[$id].Outputs) {$outputs.Add($output)}}
                try {
                    if ($outputs.Count -eq 0) {throw 'Verified outputs are missing; originals kept.'}
                    $null=Open-SourcePolicyOutputs $outputs $Progress -OutputLocks $locks -CancellationCheck $contextCheck
                    Assert-SourcePolicyInventoryGuard $Plan $inventoryGuard
                    foreach ($file in $candidates) {
                        try {
                            $expected=$Plan.Jobs[$file.Owners[0]].Hashes[$file.Path]
                            if ($referenceLeases.ContainsKey($file.Path)) {
                                $lease=$referenceLeases[$file.Path]
                                # The copied CUE must also match the frozen planning snapshot.
                                $lease.Verify($expected,(Get-SourcePolicyProgressAction $Progress 'Checking originals' $file.Path -CancellationCheck $contextCheck))
                            } else {$lease=Open-VerifiedSourcePolicyFile $file.Path $expected $Plan.Root $Progress -CancellationCheck $contextCheck}
                            $leases[$file.Path]=$lease
                        } catch {
                            if($contextCancellation -and $contextCancellation.Requested){throw}
                            $file.State='Failed'; $file.Reason=$_.Exception.Message; $bad=$true
                        }
                    }
                    if ($bad) {
                        foreach ($file in $candidates) {if ($file.State -eq 'Ready') {$file.State='Kept'; $file.Reason='A dependent original changed or could not be verified; complete source set kept.'}}
                        continue
                    }
                    Assert-SourcePolicyInventoryGuard $Plan $inventoryGuard
                    # Cancellation retains the whole verified component. Once
                    # deletion starts, finish its CUE-first dependency ordering.
                    if ($CancellationCheck -and (& $CancellationCheck)) {$cleanupCancelled=$true;break}
                    $descriptorFailed=$false
                    # Remove CUE descriptors first. If one must remain, retain all
                    # its tracks even when deletion (not verification) is denied.
                    foreach ($file in @($candidates | Sort-Object @{Expression={if ([IO.Path]::GetExtension($_.Path) -ieq '.cue') {0} else {1}}},Path)) {
                        if ($descriptorFailed) {$file.State='Kept'; $file.Reason='A CUE could not be removed; its remaining source set was kept.'; continue}
                        try {
                            if ($Progress) {try {& $Progress 'Removing verified originals' $file.Path 0 0 | Out-Null} catch {}}
                            Assert-SourcePolicyInventoryGuard $Plan $inventoryGuard
                            Remove-SourcePolicyFile $file.Path $leases[$file.Path]
                            $file.State='Removed'; $file.Reason='All dependent outputs verified; original removed.'
                        } catch {
                            $file.State='Failed'; $file.Reason=$_.Exception.Message
                            if ($Plan.BlockReason) {break}
                            if ([IO.Path]::GetExtension($file.Path) -ieq '.cue') {$descriptorFailed=$true}
                        }
                    }
                } catch {
                    # A native hash can wrap OperationCanceledException. Only
                    # acknowledge a stop actually requested by our callback.
                    if($contextCancellation -and $contextCancellation.Requested){
                        $cause=$_.Exception
                        while($cause -and $cause -isnot [OperationCanceledException]){$cause=$cause.InnerException}
                        if($cause){$cleanupCancelled=$true;break}
                    }
                    foreach ($file in $candidates) {if ($file.State -ne 'Removed') {$file.State='Failed'; $file.Reason=$_.Exception.Message}}
                }
                finally {
                    foreach ($path in $leases.Keys) {if (-not $referenceLeases.ContainsKey($path)) {$leases[$path].Dispose()}}
                    if ($locks) {foreach ($lock in $locks) {$lock.Dispose()}}
                }
            }
        }
        if ($cleanupCancelled) {
            foreach ($file in $Plan.Files.Values) {if ($file.State -eq 'Ready') {$file.State='Kept'; $file.Reason='Cancelled before source removal; original kept.'}}
        }
        if ($Plan.BlockReason) {
            foreach ($file in $Plan.Files.Values) {if ($file.State -eq 'Ready') {$file.State='Failed'; $file.Reason=$Plan.BlockReason}}
        }
    } finally {
        if ($ownsCleanupContext -and $CleanupContext) {$CleanupContext.Dispose()}
    }
    foreach ($file in @($Plan.Files.Values | Sort-Object Path)) {
        $kind='KEPT'; if ($file.State -eq 'Removed') {$kind='REMOVED'} elseif ($file.State -eq 'Failed') {$kind='WARNING'}
        & $Report $kind ($file.Path+' | '+$file.Reason)
    }
}

function Get-SourcePolicySummary($Plan,[string]$Id='') {
    # Count the existing collection directly. A shared file appears in each
    # owning job, but only once in the batch.
    if ($Id) {$entries=$Plan.Jobs[$Id].Paths}
    else {$entries=$Plan.Files.Values}
    $removed=0; $failed=0
    foreach ($entry in $entries) {
        $file=$entry
        if ($Id) {$file=$Plan.Files[$entry]}
        if ($file.State -eq 'Removed') {$removed++}
        elseif ($file.State -eq 'Failed') {$failed++}
    }
    $kept=$entries.Count-$removed
    $label='Kept in SRC'
    if ($removed -gt 0) {
        $label='Removed from SRC'
        if ($kept -gt 0) {$label='Partly removed; some files kept in SRC'}
    }
    return [pscustomobject]@{Removed=$removed; Kept=$kept; Failed=$failed; Label=$label}
}
