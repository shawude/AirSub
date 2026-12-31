using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Windows.Forms;

[assembly: AssemblyTitle("同频")]
#if AIRSUB_ARM64
[assembly: AssemblyDescription("同频 · Windows ARM64")]
#else
[assembly: AssemblyDescription("同频 · Windows x64")]
#endif
[assembly: AssemblyProduct("AirSub")]

internal static class Portable
{
    internal static string Digest(Stream stream)
    {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
    }

    // The embedded release is the only source of files. No network or elevated
    // permissions are needed. Replace a missing or damaged cache file atomically.
    private static SortedDictionary<string, string> Prepare(Stream release, string folder)
    {
        var files = new SortedDictionary<string, string>(StringComparer.Ordinal);
        RuntimeCache.EnsureDirectory(folder);
        using (var zip = new ZipArchive(release, ZipArchiveMode.Read, true))
        {
            string root = Path.GetFullPath(folder) + Path.DirectorySeparatorChar;
            foreach (var item in zip.Entries)
            {
                if (item.Name.Length == 0) continue;
                var path = Path.GetFullPath(Path.Combine(root, item.FullName));
                if (!path.StartsWith(root, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("应用包路径无效。");
                string expected;
                using (var source = item.Open()) expected = Digest(source);
                var relative = path.Substring(root.Length);
                files.Add(relative, expected);
                var parent = folder;
                foreach (var component in Path.GetDirectoryName(relative)
                    .Split(new[] { Path.DirectorySeparatorChar }, StringSplitOptions.RemoveEmptyEntries))
                {
                    parent = Path.Combine(parent, component);
                    RuntimeCache.EnsureDirectory(parent);
                }
                if (File.Exists(path))
                {
                    if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                        throw new InvalidDataException("运行文件不能是链接。");
                    using (var current = File.OpenRead(path))
                        if (Digest(current) == expected) continue;
                }
                var pending = path + "." + Guid.NewGuid().ToString("N") + ".part";
                try
                {
                    item.ExtractToFile(pending);
                    using (var copy = File.OpenRead(pending))
                        if (Digest(copy) != expected) throw new IOException("运行文件校验失败。");
                    if (File.Exists(path)) File.Replace(pending, path, null);
                    else File.Move(pending, path);
                }
                finally
                {
                    if (File.Exists(pending)) File.Delete(pending);
                }
            }
        }
        if (!File.Exists(Path.Combine(folder, "airsub.exe")) ||
            !File.Exists(Path.Combine(folder, "airsub_tray.exe")) ||
            !File.Exists(Path.Combine(folder, "airsub_tray.dll")) ||
            !File.Exists(Path.Combine(folder, "data", "app.so")))
            throw new InvalidDataException("同频运行文件不完整。");
        return files;
    }

    internal static void Launch(Stream zip, string runtime, Action<string> start)
    {
        var version = Digest(zip).Substring(0, 24);
        zip.Position = 0;
        RuntimeCache.EnsureDirectory(Path.GetDirectoryName(runtime));
        RuntimeCache.EnsureDirectory(runtime);
        var folder = Path.Combine(runtime, version);
        using (var gate = RuntimeCache.PackageMutex(version))
        {
            if (!RuntimeCache.Enter(gate, 30000)) throw new TimeoutException();
            try
            {
                var files = Prepare(zip, folder);
                start(folder);
                RuntimeCache.AfterLaunch(runtime, version, files);
            }
            finally { gate.ReleaseMutex(); }
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        bool check = args.Length == 1 && args[0] == "--verify";
        try
        {
            using (var zip = Assembly.GetExecutingAssembly().GetManifestResourceStream("AirSub.zip"))
            {
                if (check)
                {
                    var temp = Path.Combine(Path.GetTempPath(), "AirSub-verify-" + Guid.NewGuid().ToString("N"));
                    try { Prepare(zip, temp); }
                    finally { if (Directory.Exists(temp)) Directory.Delete(temp, true); }
                    return 0;
                }
                var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (String.IsNullOrEmpty(local)) throw new IOException("找不到本机应用数据目录。");
                Launch(zip, Path.Combine(local, "AirSub", "runtime"), folder => {
                    var start = new ProcessStartInfo(Path.Combine(folder, "airsub.exe")) {
                        Arguments = args.Length == 1 && args[0] == "--tray" ? "--tray" : "",
                        WorkingDirectory = folder, UseShellExecute = false
                    };
                    // The portable launcher exits before the chat session. Pass
                    // its exact identity to the runner and its tray descendants.
                    var launcher = Assembly.GetExecutingAssembly().Location;
                    using (var current = File.OpenRead(launcher))
                        start.EnvironmentVariables["AIRSUB_PORTABLE_SHA256"] = Digest(current);
                    start.EnvironmentVariables["AIRSUB_PORTABLE_PATH"] = launcher;
                    Process.Start(start).Dispose();
                });
            }
            return 0;
        }
        catch (Exception error)
        {
            if (!check)
                MessageBox.Show("同频启动失败。请退出托盘中的同频，检查可用空间后重试。\n\n" + error.Message,
                    "同频", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
