using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;

// Launcher stub for portable-sideloader.
//
// The PortableApps.com Platform launches executables, never .ps1 files, so this exists for three
// reasons:
//
//   1. It gives the Platform something to put in the menu, and therefore something you can set
//      "Start Automatically" on.
//   2. It applies a staged self-update BEFORE any script is loaded. A running process cannot
//      overwrite its own files, so updates are staged into Data\update\ and swapped in here, at
//      the one moment nothing is holding them open.
//   3. It starts PowerShell with -ExecutionPolicy Bypass, so a .ps1 that arrived from the
//      internet (Mark-of-the-Web) cannot be blocked from running.
//
// Built by tools\build.ps1 with the csc.exe that ships with Windows - no toolchain required.

internal static class Launcher
{
    // With no arguments - which is how the Platform starts it - run the update check. That is the
    // prompt-on-launch behaviour; anything else passed through goes straight to the script.
    private const string DefaultCommand = "update";

    private static int Main(string[] args)
    {
        string exePath = Assembly.GetExecutingAssembly().Location;
        string root = Path.GetDirectoryName(exePath);
        bool launchedBare = args.Length == 0;
        bool preflight = launchedBare || (args.Length > 0 &&
            string.Equals(args[0], "update", StringComparison.OrdinalIgnoreCase));
        bool resumed = string.Equals(Environment.GetEnvironmentVariable("PORTABLE_SIDELOADER_RESUMED"), "1",
            StringComparison.Ordinal);

        WaitForParentExit();

        if (IsVersionRequest(args))
        {
            PrintVersion(root);
            return 0;
        }

        TryQuietly(() => CleanupPreviousStub(root));

        bool stagedApplied = false;
        try
        {
            stagedApplied = ApplyStagedUpdate(root, exePath);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("  ! staged update failed, continuing with current version: " + ex.Message);
        }

        string script = Path.Combine(root, "App", "sideload.ps1");
        if (!File.Exists(script))
        {
            Console.Error.WriteLine("Cannot find " + script);
            Pause(launchedBare);
            return 2;
        }

        if (preflight && !stagedApplied && !resumed)
        {
            string[] selfArgs = HasArgument(args, "-DryRun")
                ? new[] { "self-update", "-DryRun" }
                : new[] { "self-update", "-Yes" };
            int selfCode = RunScript(script, selfArgs);
            if (selfCode == 42)
            {
                // Replacing the running executable requires handing the console back to the
                // shell. A restarted child would then race interactive prompts with the shell's
                // new prompt, so apply App\ and tools\ now and defer only the launcher binary.
                try
                {
                    ApplyStagedUpdate(root, exePath, false);
                    Console.WriteLine("  continuing with the updated app and tools; the launcher binary will be replaced next run");
                }
                catch (Exception ex)
                {
                    Console.Error.WriteLine("  ! staged update failed, continuing with current version: " + ex.Message);
                }
            }
            if (selfCode != 0)
            {
                Pause(launchedBare);
                return selfCode;
            }
        }

        int exitCode = RunScript(script, args);
        Pause(launchedBare);
        return exitCode;
    }

    // A stub replaced on a previous run left itself behind as *.old; Windows would not let it be
    // deleted while it was the running image.
    private static void CleanupPreviousStub(string root)
    {
        foreach (string stale in Directory.GetFiles(root, "*.old*"))
        {
            TryQuietly(() => File.Delete(stale));
        }
    }

    private static bool ApplyStagedUpdate(string root, string exePath, bool replaceStub = true)
    {
        string staging = Path.Combine(root, "Data", "update");
        if (!Directory.Exists(staging)) return false;

        // Every top-level directory in the payload is replaced wholesale, except Data\ which is
        // yours. Bounded to one level, and self-maintaining: a release that adds a directory is
        // handled without touching this code again.
        foreach (string stagedDir in Directory.GetDirectories(staging))
        {
            string name = Path.GetFileName(stagedDir);
            if (string.Equals(name, "Data", StringComparison.OrdinalIgnoreCase)) continue;
            ReplaceDirectory(stagedDir, Path.Combine(root, name));
            Console.WriteLine("  applied staged update to " + name + "\\");
        }

        // Loose files at the package root - README and LICENSE - so an update refreshes
        // everything except the stub, which needs the rename dance below, and Data\, which is
        // yours and must never be overwritten.
        string stubName = Path.GetFileName(exePath);
        foreach (string staged in Directory.GetFiles(staging))
        {
            string name = Path.GetFileName(staged);
            if (string.Equals(name, stubName, StringComparison.OrdinalIgnoreCase)) continue;
            TryQuietly(() => File.Copy(staged, Path.Combine(root, name), true));
        }

        // The stub itself cannot be overwritten while it is running, but it CAN be renamed - so
        // move ourselves aside and drop the new one in. It takes effect on the next launch.
        string stagedStub = Path.Combine(staging, stubName);
        if (replaceStub && File.Exists(stagedStub))
        {
            string retired = exePath + ".old";
            if (File.Exists(retired)) TryQuietly(() => File.Delete(retired));
            if (File.Exists(retired)) {
                retired = exePath + "." + Guid.NewGuid().ToString("N") + ".old";
            }
            File.Move(exePath, retired);
            File.Copy(stagedStub, exePath, true);
            Console.WriteLine("  new launcher staged; it takes effect next launch");
        }

        if (replaceStub)
        {
            TryQuietly(() => Directory.Delete(staging, true));
        }
        else
        {
            // Retain only the staged launcher for the next invocation.
            foreach (string file in Directory.GetFiles(staging))
            {
                if (!string.Equals(Path.GetFileName(file), stubName, StringComparison.OrdinalIgnoreCase))
                    TryQuietly(() => File.Delete(file));
            }
            foreach (string directory in Directory.GetDirectories(staging))
                TryQuietly(() => Directory.Delete(directory, true));
        }
        return true;
    }

    private static bool HasArgument(string[] args, string wanted)
    {
        foreach (string arg in args)
        {
            if (string.Equals(arg, wanted, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    private static bool IsVersionRequest(string[] args)
    {
        if (args.Length != 1) return false;
        return string.Equals(args[0], "-V", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(args[0], "-v", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(args[0], "--version", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(args[0], "-Version", StringComparison.OrdinalIgnoreCase);
    }

    private static void PrintVersion(string root)
    {
        string path = Path.Combine(root, "App", "VERSION");
        string version = File.Exists(path) ? File.ReadAllText(path).Trim() :
            Assembly.GetExecutingAssembly().GetName().Version.ToString();
        Console.WriteLine("portable-sideloader " + version);
    }

    private static void Relaunch(string exePath, string[] args)
    {
        string commandLine = "";
        foreach (string arg in args) commandLine += " " + Quote(arg);
        ProcessStartInfo psi = new ProcessStartInfo(exePath, commandLine.Trim());
        psi.UseShellExecute = false;
        psi.EnvironmentVariables["PORTABLE_SIDELOADER_RESUMED"] = "1";
        psi.EnvironmentVariables["PORTABLE_SIDELOADER_PARENT_PID"] = Process.GetCurrentProcess().Id.ToString();
        Process.Start(psi);
        Console.WriteLine("  restarting portable-sideloader before the normal update pass");
    }

    private static void WaitForParentExit()
    {
        string raw = Environment.GetEnvironmentVariable("PORTABLE_SIDELOADER_PARENT_PID");
        int pid;
        if (!Int32.TryParse(raw, out pid)) return;
        try { Process.GetProcessById(pid).WaitForExit(); } catch { /* parent already exited */ }
    }

    private static void ReplaceDirectory(string staged, string live)
    {
        string retired = live + ".replaced";

        // A previous update may have left a backup that is still locked or inaccessible.
        // Give this swap its own backup path so cleanup cannot block the update.
        if (Directory.Exists(retired) || File.Exists(retired))
            retired += "." + Guid.NewGuid().ToString("N");

        if (Directory.Exists(live)) Directory.Move(live, retired);

        try
        {
            Directory.Move(staged, live);
        }
        catch
        {
            // Put the old one back rather than leaving the install missing a directory entirely.
            if (!Directory.Exists(live) && Directory.Exists(retired)) Directory.Move(retired, live);
            throw;
        }

        TryQuietly(() => CleanupRetiredDirectories(live));
    }

    private static void CleanupRetiredDirectories(string live)
    {
        string backupName = Path.GetFileName(live) + ".replaced";
        string prefix = backupName + ".";
        foreach (string directory in Directory.GetDirectories(Path.GetDirectoryName(live), backupName + "*"))
        {
            string name = Path.GetFileName(directory);
            Guid id;
            if (string.Equals(name, backupName, StringComparison.OrdinalIgnoreCase) ||
                (name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) &&
                 Guid.TryParseExact(name.Substring(prefix.Length), "N", out id)))
            {
                TryQuietly(() => Directory.Delete(directory, true));
            }
        }
    }

    private static int RunScript(string script, string[] args)
    {
        string arguments = "-NoProfile -ExecutionPolicy Bypass -File " + Quote(script);
        if (args.Length == 0)
        {
            arguments += " " + DefaultCommand;
        }
        else
        {
            foreach (string a in args) arguments += " " + Quote(a);
        }

        ProcessStartInfo psi = new ProcessStartInfo(FindPowerShell(), arguments);
        psi.UseShellExecute = false;
        psi.WorkingDirectory = Path.GetDirectoryName(script);
        arguments += " -LauncherCommand " + Quote(".\\" + Path.GetFileName(Assembly.GetExecutingAssembly().Location));
        psi.Arguments = arguments;

        using (Process p = Process.Start(psi))
        {
            p.WaitForExit();
            return p.ExitCode;
        }
    }

    // PowerShell 7 if it is on PATH, otherwise the 5.1 that ships with Windows.
    private static string FindPowerShell()
    {
        string path = Environment.GetEnvironmentVariable("PATH") ?? string.Empty;
        foreach (string exe in new[] { "pwsh.exe", "powershell.exe" })
        {
            foreach (string dir in path.Split(';'))
            {
                if (dir.Length == 0) continue;
                try
                {
                    string candidate = Path.Combine(dir.Trim(), exe);
                    if (File.Exists(candidate)) return candidate;
                }
                catch { /* malformed PATH entry */ }
            }
        }
        return Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe");
    }

    private static string Quote(string value)
    {
        if (value.Length > 0 && value.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return value;
        return "\"" + value.Replace("\"", "\\\"") + "\"";
    }

    // Started from the Platform there is no parent console, so the window would close before the
    // summary could be read. Started with arguments from a shell, do not get in the way.
    private static void Pause(bool launchedBare)
    {
        if (!launchedBare || Console.IsOutputRedirected) return;
        Console.WriteLine();
        Console.Write("  Press any key to close...");
        try { Console.ReadKey(true); } catch { /* no interactive console */ }
        Console.WriteLine();
    }

    private static void TryQuietly(Action action)
    {
        try { action(); } catch { /* best effort */ }
    }
}
