using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("同频")]
#if AIRSUB_ARM64
[assembly: AssemblyDescription("同频 · Windows ARM64")]
#else
[assembly: AssemblyDescription("同频 · Windows x64")]
#endif
[assembly: AssemblyProduct("AirSub")]
[assembly: AssemblyVersion("0.1.0.1")]

internal static class Portable
{
    private static string Digest(Stream stream)
    {
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
    }

    // The embedded release is the only source of files. No network or elevated
    // permissions are needed. Replace a missing or damaged cache file atomically.
    private static void Prepare(Stream release, string folder)
    {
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
                if (File.Exists(path))
                {
                    using (var current = File.OpenRead(path))
                        if (Digest(current) == expected) continue;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(path));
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
    }

    [STAThread]
    private static int Main(string[] args)
    {
        bool check = args.Length == 1 && args[0] == "--verify";
        try
        {
            using (var zip = Assembly.GetExecutingAssembly().GetManifestResourceStream("AirSub.zip"))
            {
                var version = Digest(zip).Substring(0, 24);
                zip.Position = 0;
                var folder = check
                    ? Path.Combine(Path.GetTempPath(), "AirSub-verify-" + Guid.NewGuid().ToString("N"))
                    : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                   "AirSub", "runtime", version);
                using (var gate = new Mutex(false, @"Local\AirSub-Package-" + version))
                {
                    try { if (!gate.WaitOne(TimeSpan.FromSeconds(30))) throw new TimeoutException(); }
                    catch (AbandonedMutexException) { }
                    try
                    {
                        Prepare(zip, folder);
                        if (!check)
                        {
                            Process.Start(new ProcessStartInfo(Path.Combine(folder, "airsub.exe")) {
                                Arguments = args.Length == 1 && args[0] == "--tray" ? "--tray" : "",
                                WorkingDirectory = folder, UseShellExecute = false
                            }).Dispose();
                        }
                    }
                    finally
                    {
                        gate.ReleaseMutex();
                        if (check && Directory.Exists(folder)) Directory.Delete(folder, true);
                    }
                }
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
