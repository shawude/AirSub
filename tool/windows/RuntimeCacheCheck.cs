using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;

[assembly: AssemblyCompany("dev.airsub")]

// The test assembly is also the fixture's GUI and tray executable. It never
// loads Flutter, opens a socket or resolves the real application data folder.
internal static class RuntimeCacheCheck
{
    private static string sandbox, runtime;
    private static readonly byte[] Runner = File.ReadAllBytes(Assembly.GetExecutingAssembly().Location);

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new IOException(message);
    }

    private static void Begin(string name)
    {
        runtime = Path.Combine(sandbox, name, "AirSub", "runtime");
        Directory.CreateDirectory(runtime);
    }

    private static MemoryStream Package(int seed)
    {
        var data = new MemoryStream();
        using (var zip = new ZipArchive(data, ZipArchiveMode.Create, true))
        {
            foreach (var name in new[] { "airsub.exe", "airsub_tray.exe", "airsub_tray.dll",
                "flutter_windows.dll", "data/app.so", "data/icudtl.dat",
                "data/flutter_assets/AssetManifest.bin", "data/flutter_assets/assets/cat.png" })
            {
                var entry = zip.CreateEntry(name);
                entry.LastWriteTime = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);
                var content = name.EndsWith(".exe") ? Runner : BitConverter.GetBytes(seed);
                using (var file = entry.Open()) file.Write(content, 0, content.Length);
            }
        }
        data.Position = 0;
        return data;
    }

    private static string Launch(int seed)
    {
        string launched = null;
        using (var zip = Package(seed))
            Portable.Launch(zip, runtime, folder => {
                Require(File.Exists(Path.Combine(folder, "airsub.exe")), "Incomplete launch");
                launched = folder;
            });
        Require(launched != null && Directory.Exists(launched), "Lost current package");
        return launched;
    }

    private static void Only(params string[] expected)
    {
        var actual = Directory.GetDirectories(runtime);
        Require(actual.Length == expected.Length && expected.All(Directory.Exists),
            "Unexpected survivors in " + runtime + ": " + String.Join(", ", actual.Select(Path.GetFileName)) +
            "; expected " + String.Join(", ", expected.Select(Path.GetFileName)));
    }

    private static void Intact(string folder)
    {
        Require(Directory.GetFiles(folder, "*", SearchOption.AllDirectories).Length == 9,
            "A protected build was partially removed");
    }

    private static void History()
    {
        Begin("history");
        var a = Launch(1);
        var b = Launch(2);
        Only(a, b);
        Require(Launch(2) == b, "Same build did not reuse cache");
        Only(a, b);
        File.WriteAllText(Path.Combine(a, "data", "app.so"), "damaged");
        Require(Launch(1) == a, "Rollback failed");
        Require(File.ReadAllBytes(Path.Combine(a, "data", "app.so")).SequenceEqual(BitConverter.GetBytes(1)),
            "Cache repair failed");
        var c = Launch(3);
        Only(a, c);
        Intact(a);
        Intact(c);
        // A failed start must not advance history or remove the last working build.
        try
        {
            using (var zip = Package(4))
                Portable.Launch(zip, runtime, folder => { throw new InvalidOperationException(); });
            throw new IOException("Expected launch failure");
        }
        catch (InvalidOperationException) { }
        Intact(a);
        Intact(c);
        Only(c, Launch(5));
        Console.WriteLine("Launch, reuse, rollback, repair and failed start passed");
    }

    private static void BusyFile()
    {
        Begin("locked");
        var a = Launch(1);
        var b = Launch(2);
        var path = Path.Combine(a, "data", "flutter_assets", "assets", "cat.png");
        string c;
        using (File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        {
            c = Launch(3);
            Only(a, b, c);
            Intact(a);
        }
        Launch(3);
        Only(b, c);
        Console.WriteLine("Open file protects its entire build, next launch retries");
    }

    private static void Running(string exe)
    {
        Begin("running-" + exe);
        var a = Launch(1);
        var b = Launch(2);
        string c;
        using (var child = Process.Start(new ProcessStartInfo(Path.Combine(a, exe), "--hold") {
            WorkingDirectory = a, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true
        }))
        {
            try
            {
                var ready = child.StandardOutput.ReadLineAsync();
                Require(ready.Wait(10000) && ready.Result == "ready", "Fixture failed to start");
                c = Launch(3);
                Only(a, b, c);
                Intact(a);
                Require(!child.HasExited, "Interrupted " + exe);
            }
            finally
            {
                child.StandardInput.Close();
                Require(child.WaitForExit(10000), "Fixture failed to exit");
            }
        }
        Launch(3);
        Only(b, c);
        Console.WriteLine("Live " + exe + " protected until exit");
    }

    private static void ConcurrentExtraction()
    {
        Begin("concurrent");
        var a = Launch(1);
        var b = Launch(2);
        var ready = new ManualResetEvent(false);
        var release = new ManualResetEvent(false);
        var other = new Thread(() => {
            using (var gate = RuntimeCache.PackageMutex(Path.GetFileName(a)))
            {
                gate.WaitOne();
                ready.Set();
                release.WaitOne(15000);
                gate.ReleaseMutex();
            }
        });
        other.Start();
        string c;
        try
        {
            Require(ready.WaitOne(5000), "Missing package lock");
            c = Launch(3);
            Only(a, b, c);
            Intact(a);
        }
        finally
        {
            release.Set();
            other.Join();
            ready.Dispose();
            release.Dispose();
        }
        Launch(3);
        Only(b, c);
        Console.WriteLine("Concurrent extraction skipped and retried");
    }

    private static void Legacy()
    {
        Begin("legacy");
        var a = Launch(1);
        var b = Launch(2);
        File.Delete(Path.Combine(a, ".airsub-runtime"));
        File.Delete(Path.Combine(b, ".airsub-runtime"));
        Directory.SetCreationTimeUtc(a, DateTime.UtcNow.AddDays(-2));
        Directory.SetCreationTimeUtc(b, DateTime.UtcNow.AddDays(-1));
        var c = Launch(3);
        Only(b, c);
        Only(c, Launch(4));
        Console.WriteLine("Unmarked legacy caches migrated");
    }

    private static void ProtectedData()
    {
        Begin("protected");
        var home = Path.GetDirectoryName(runtime);
        var files = new[] { "history.vault", "vault.key", @"link\paired.json",
            @"diagnostics\events.log", @"outbox\payload.txt", @"inbox\photo.png" };
        foreach (var file in files)
        {
            var path = Path.Combine(home, file);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.WriteAllText(path, "keep");
        }
        var unknown = Path.Combine(runtime, new String('A', 24));
        Directory.CreateDirectory(unknown);
        File.WriteAllText(Path.Combine(unknown, "airsub.exe"), "not an application");
        var extra = Launch(1);
        var note = Path.Combine(extra, "data", "notes.txt");
        File.WriteAllText(note, "keep");
        var altered = Launch(2);
        var asset = Path.Combine(altered, "data", "icudtl.dat");
        File.WriteAllText(asset, "keep");
        var ro = Launch(3);
        var readOnly = Path.Combine(ro, "data", "app.so");
        File.SetAttributes(readOnly, FileAttributes.ReadOnly);
        var clean = Launch(4);
        var previous = Launch(5);
        var current = Launch(6);
        Require(!Directory.Exists(clean), "One busy entry blocked other cleanups");
        Require(File.ReadAllText(note) == "keep" && File.ReadAllText(asset) == "keep",
            "Modified or foreign content lost");
        Require(File.ReadAllText(Path.Combine(unknown, "airsub.exe")) == "not an application",
            "Unrelated directory was removed");
        foreach (var file in files)
            Require(File.ReadAllText(Path.Combine(home, file)) == "keep", "User data changed");
        Intact(ro);
        File.SetAttributes(readOnly, FileAttributes.Normal);
        Launch(6);
        Only(unknown, extra, altered, previous, current);
        Console.WriteLine("User data, unknown files, modified content and read-only files protected");
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern bool CreateHardLink(string link, string existing, IntPtr attributes);

    private static void ForeignEntries()
    {
        Begin("foreign");
        var a = Launch(1);
        var link = Path.Combine(sandbox, "hardlink");
        Require(CreateHardLink(link, Path.Combine(a, "data", "app.so"), IntPtr.Zero),
            "Could not create hard-link fixture");
        var b = Launch(2);
        var empty = Path.Combine(b, "data", "personal");
        Directory.CreateDirectory(empty);
        var c = Launch(3);
        var d = Launch(4);
        Only(a, b, c, d);
        Intact(a);
        Intact(b);
        Require(Directory.Exists(empty), "Unknown empty folder lost");
        File.Delete(link);
        Directory.Delete(empty, false);
        Launch(4);
        Only(c, d);
        // A blocked marker must not prevent launch or remove any other build.
        using (File.Open(Path.Combine(c, ".airsub-runtime"), FileMode.Open, FileAccess.Read, FileShare.None))
            Launch(3);
        Only(c, d);
        Console.WriteLine("Hard links, foreign folders and unavailable metadata protected");
    }

    private static void Links()
    {
        Begin("links");
        // The PowerShell fixture created two junctions into a separate tree.
        var outside = Path.Combine(sandbox, "outside");
        var protectedFile = Path.Combine(outside, "airsub.exe");
        var parent = Path.Combine(runtime, new String('B', 24));
        var another = Path.Combine(runtime, new String('C', 24));
        // The link target looks exactly like an otherwise removable old build.
        using (var package = Package(10))
        using (var zip = new ZipArchive(package, ZipArchiveMode.Read))
            zip.ExtractToDirectory(outside);
        var a = Launch(1);
        var b = Launch(2);
        var nested = Path.Combine(a, "data", "link");
        Directory.Move(another, nested);
        try
        {
            var c = Launch(3);
            Require(File.ReadAllBytes(protectedFile).SequenceEqual(Runner), "Followed a junction");
            Require(Directory.Exists(parent) && Directory.Exists(nested), "Removed a junction");
            Require(File.Exists(Path.Combine(a, "airsub.exe")), "Removed package containing a junction");
            Require(Directory.Exists(b) && Directory.Exists(c), "Incorrect retention around junction");
        }
        finally { Directory.Move(nested, another); }
        Console.WriteLine("Root and nested junctions skipped");
    }

    private static int Main(string[] args)
    {
        if (args.Length == 1 && args[0] == "--hold")
        {
            Console.WriteLine("ready");
            Console.ReadLine();
            return 0;
        }
        try
        {
            sandbox = Path.GetFullPath(args[0]);
            History();
            Legacy();
            BusyFile();
            Running("airsub.exe");
            Running("airsub_tray.exe");
            ConcurrentExtraction();
            ProtectedData();
            ForeignEntries();
            Links();
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            return 1;
        }
    }
}
