using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

// All operations are confined to direct package directories in AirSub\runtime.
// The launcher and the standby process can be different builds of the same app.
internal static class RuntimeCache
{
    private const string Stamp = ".airsub-runtime";
    private const string Header = "AirSub runtime v1 ";
    private static readonly string[] Required = {
        "airsub.exe", "airsub_tray.exe", "airsub_tray.dll", "flutter_windows.dll",
        @"data\app.so", @"data\icudtl.dat", @"data\flutter_assets\AssetManifest.bin"
    };

    internal static void EnsureDirectory(string path)
    {
        if ((Directory.CreateDirectory(path).Attributes & FileAttributes.ReparsePoint) != 0)
            throw new IOException("运行目录不能是链接。");
    }

    // Keep the same per-package lock used by earlier launchers.
    internal static Mutex PackageMutex(string id)
    {
        return new Mutex(false, @"Local\AirSub-Package-" + id);
    }

    internal static bool Enter(Mutex gate, int milliseconds)
    {
        try { return gate.WaitOne(milliseconds); }
        catch (AbandonedMutexException) { return true; }
    }

    // Record the original package inventory, never extra files found on disk.
    // Use it only for comparison. No deletion path comes from a manifest.
    private static string Receipt(string id, SortedDictionary<string, string> files)
    {
        var lines = new StringBuilder(Header).Append(id).Append('\n');
        foreach (var file in files)
            lines.Append(file.Value).Append(' ').Append(file.Key).Append('\n');
        return lines.ToString();
    }

    private static bool IsPackage(DirectoryInfo dir)
    {
        if (dir.Name.Length != 24 || dir.Name.Any(c => !Uri.IsHexDigit(c)) ||
            (dir.Attributes & FileAttributes.ReparsePoint) != 0) return false;
        var app = Path.Combine(dir.FullName, "airsub.exe");
        if (!File.Exists(app) || (File.GetAttributes(app) & FileAttributes.ReparsePoint) != 0)
            return false;
        var info = FileVersionInfo.GetVersionInfo(app);
        return info.CompanyName == "dev.airsub" && info.OriginalFilename == "airsub.exe" &&
            Required.All(name => File.Exists(Path.Combine(dir.FullName, name)));
    }

    private sealed class Candidate
    {
        internal DirectoryInfo Directory;
        internal DateTime? LastLaunch;
    }

    private static DateTime? LastLaunch(DirectoryInfo dir)
    {
        var stamp = new FileInfo(Path.Combine(dir.FullName, Stamp));
        if (!stamp.Exists) return null;
        if ((stamp.Attributes & FileAttributes.ReparsePoint) != 0 || stamp.Length > 1024 * 1024)
            throw new IOException();
        using (var reader = stamp.OpenText())
            if (reader.ReadLine() != Header + dir.Name) throw new IOException();
        return stamp.LastWriteTimeUtc;
    }

    private static string ReadReceipt(FileStream file)
    {
        if (file.Length > 1024 * 1024) throw new IOException();
        using (var reader = new StreamReader(file, Encoding.UTF8, true, 1024, true))
            return reader.ReadToEnd();
    }

    private static void RecordLaunch(string stamp, string receipt, DateTime time)
    {
        if (!File.Exists(stamp))
        {
            using (var output = new FileStream(stamp, FileMode.CreateNew, FileAccess.Write))
            using (var writer = new StreamWriter(output)) writer.Write(receipt);
        }
        // Change only our own stamp, including in the presence of hard links.
        using (var file = new FileStream(Pin(stamp, false), FileAccess.Read))
        {
            if (ReadReceipt(file) != receipt) throw new IOException();
            long utc = time.ToFileTimeUtc();
            if (!SetFileTime(file.SafeFileHandle, IntPtr.Zero, IntPtr.Zero, ref utc))
                throw new IOException();
        }
    }

    // Called only after Process.Start succeeded, while holding the current
    // package lock. A cleanup failure must never turn a launch into an error.
    internal static void AfterLaunch(string root, string current, SortedDictionary<string, string> files)
    {
        try
        {
            using (var gate = new Mutex(false, @"Local\AirSub-Runtime-Maintenance"))
            {
                if (!Enter(gate, 3000)) return;
                try { Maintain(root, current, files); }
                finally { gate.ReleaseMutex(); }
            }
        }
        catch (Exception) { /* Best effort. Retry on the next launch. */ }
    }

    private static void Maintain(string root, string current, SortedDictionary<string, string> files)
    {
        using (var parent = Pin(Path.GetDirectoryName(root), true))
        using (var runtime = Pin(root, true))
        using (var active = Pin(Path.Combine(root, current), true))
        {
            var others = new List<Candidate>();
            foreach (var dir in new DirectoryInfo(root).EnumerateDirectories())
            {
                if (String.Equals(dir.Name, current, StringComparison.OrdinalIgnoreCase)) continue;
                try
                {
                    if (IsPackage(dir))
                        others.Add(new Candidate { Directory = dir, LastLaunch = LastLaunch(dir) });
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }

            // A failed first launch may also leave an unmarked extraction.
            // It must not displace a build that actually started successfully.
            var recent = others.OrderByDescending(entry => entry.LastLaunch)
                .ThenByDescending(entry => entry.Directory.CreationTimeUtc)
                .ThenBy(entry => entry.Directory.Name, StringComparer.Ordinal).ToList();
            // Ensure a rollback / rapid relaunch ranks ahead of the old current.
            var now = DateTime.UtcNow;
            if (recent.Count != 0 && now <= recent[0].LastLaunch)
                now = recent[0].LastLaunch.Value.AddMilliseconds(1);
            RecordLaunch(Path.Combine(root, current, Stamp), Receipt(current, files), now);

            // Current is excluded above. Keep the most recently used other build.
            foreach (var entry in recent.Skip(1))
            {
                try
                {
                    using (var gate = PackageMutex(entry.Directory.Name))
                    {
                        if (!Enter(gate, 0)) continue;
                        try { Retire(entry.Directory, files); }
                        finally { gate.ReleaseMutex(); }
                    }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
    }

    // Pin each directory against renames. Exclusive write + delete access to
    // every file also rejects running executables, loaded DLLs and open files.
    // Never clear attributes or traverse a junction, symlink or hard-linked file.
    private static SafeFileHandle Pin(string path, bool directory)
    {
        const uint readAttributes = 0x80, readWriteDelete = 0xc0010000;
        const uint openExisting = 3, openReparsePoint = 0x200000, backupSemantics = 0x2000000;
        var handle = CreateFile(path, directory ? readAttributes : readWriteDelete,
            directory ? FileShare.ReadWrite : FileShare.None, IntPtr.Zero, openExisting,
            openReparsePoint | backupSemantics, IntPtr.Zero);
        FileInfoNative info;
        if (handle.IsInvalid || !GetFileInformationByHandle(handle, out info) ||
            (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
            ((info.Attributes & FileAttributes.Directory) != 0) != directory ||
            (!directory && (info.Links != 1 || (info.Attributes & FileAttributes.ReadOnly) != 0)))
        {
            handle.Dispose();
            throw new IOException("运行缓存不可独占或包含链接。");
        }
        return handle;
    }

    private static void Retire(DirectoryInfo dir, SortedDictionary<string, string> current)
    {
        var folders = new List<KeyValuePair<string, SafeFileHandle>>();
        var handles = new List<FileStream>();
        var actual = new SortedDictionary<string, string>(StringComparer.Ordinal);
        try
        {
            folders.Add(new KeyValuePair<string, SafeFileHandle>(dir.FullName, Pin(dir.FullName, true)));
            string receipt = null;
            var stamp = Path.Combine(dir.FullName, Stamp);
            HashSet<string> allowed;
            if (File.Exists(stamp))
            {
                var marker = new FileStream(Pin(stamp, false), FileAccess.Read);
                handles.Add(marker);
                receipt = ReadReceipt(marker);
                allowed = new HashSet<string>(StringComparer.Ordinal);
                foreach (var line in receipt.Split('\n').Skip(1))
                {
                    if (line.Length == 0) continue;
                    if (line.Length <= 65 || line[64] != ' ') return;
                    allowed.Add(line.Substring(65));
                }
            }
            else
            {
                // Before receipts, allow only files shipped by the current
                // release and the additional x64 runtime dependency.
                allowed = new HashSet<string>(current.Keys, StringComparer.Ordinal);
                allowed.Add("vcruntime140_1.dll");
            }
            for (int i = 0; i < folders.Count; i++)
            {
                foreach (var path in Directory.EnumerateFileSystemEntries(folders[i].Key))
                {
                    var name = path.Substring(dir.FullName.Length + 1);
                    if (name == Stamp && receipt != null) continue;
                    var attributes = File.GetAttributes(path);
                    if ((attributes & FileAttributes.ReparsePoint) != 0) return;
                    if ((attributes & FileAttributes.Directory) != 0)
                    {
                        if (!allowed.Any(item => item.StartsWith(name + "\\", StringComparison.Ordinal))) return;
                        folders.Add(new KeyValuePair<string, SafeFileHandle>(path, Pin(path, true)));
                        continue;
                    }
                    if (!allowed.Contains(name)) return;
                    var file = new FileStream(Pin(path, false), FileAccess.Read);
                    handles.Add(file);
                    actual.Add(name, receipt != null ? Portable.Digest(file) : null);
                }
            }
            if (!Required.All(actual.ContainsKey)) return;
            if (receipt != null && receipt != Receipt(dir.Name, actual)) return;

            // Mark by handle only after the entire tree is accounted for.
            // If one mark fails, undo the earlier ones before releasing locks.
            const int fileDispositionInfo = 4;
            int remove = 1, cancel = 0;
            for (int i = 0; i < handles.Count; i++)
            {
                if (SetFileInformationByHandle(handles[i].SafeFileHandle, fileDispositionInfo,
                    ref remove, sizeof(int))) continue;
                for (int j = 0; j < i; j++)
                    SetFileInformationByHandle(handles[j].SafeFileHandle, fileDispositionInfo,
                        ref cancel, sizeof(int));
                return;
            }
            foreach (var file in handles) file.Dispose();
            for (int i = folders.Count - 1; i >= 0; i--)
            {
                folders[i].Value.Dispose();
                Directory.Delete(folders[i].Key, false);
            }
        }
        finally
        {
            foreach (var file in handles) file.Dispose();
            foreach (var folder in folders) folder.Value.Dispose();
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileInfoNative
    {
        public FileAttributes Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
        public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string path, uint access, FileShare share,
        IntPtr security, uint creation, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle file, out FileInfoNative info);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFileTime(SafeFileHandle file, IntPtr created, IntPtr accessed, ref long written);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFileInformationByHandle(SafeFileHandle file, int infoClass,
        ref int disposition, uint size);
}
