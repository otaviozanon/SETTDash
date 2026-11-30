// Registry Cleaner scan used by Get-RegistryCleanerItems in
// Core\Actions\Clean\RegistryCleanerScan.ps1.
//
// The PowerShell scan paid a Get-ItemProperty/Test-Path round trip (and a PSObject) per key and
// per value. This reads the same six categories straight from the registry and returns plain
// objects with the exact shape the existing fix/UI code expects. Only the scan moved: backup and
// deletion stay in PowerShell so the sandbox keeps intercepting them.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace SettDash.Core
{
    public sealed class RegistryIssue
    {
        public string Label { get; set; }
        public string Detail { get; set; }
        public bool Selected { get; set; }
        public string KeyPath { get; set; }
        public string ValueName { get; set; }
        public string FixOp { get; set; }
    }

    public static class RegistryScan
    {
        private const string AppPaths = @"HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths";
        private const string SharedDlls = @"HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\SharedDLLs";
        private const string FontsKey = @"HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts";
        private const string ServicesKey = @"HKLM:\SYSTEM\CurrentControlSet\Services";
        private const string Uninstall64 = @"HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";
        private const string Uninstall32 = @"HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall";
        private const string UninstallUser = @"HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";

        public static RegistryIssue[] Scan()
        {
            var items = new List<RegistryIssue>(64);
            ScanAppPaths(items);
            ScanSharedDlls(items);
            ScanRunKeys(items);
            ScanFonts(items);
            ScanServices(items);
            ScanUninstall(items);
            return items.ToArray();
        }

        private static bool Exists(string path)
        {
            return File.Exists(path) || Directory.Exists(path);
        }

        private static RegistryKey OpenKey(string psPath)
        {
            if (string.IsNullOrEmpty(psPath) || psPath.Length < 6) { return null; }
            string relative = psPath.Substring(6).TrimStart('\\');
            if (psPath.StartsWith(@"HKLM:\", StringComparison.OrdinalIgnoreCase))
            {
                return Registry.LocalMachine.OpenSubKey(relative);
            }
            if (psPath.StartsWith(@"HKCU:\", StringComparison.OrdinalIgnoreCase))
            {
                return Registry.CurrentUser.OpenSubKey(relative);
            }
            return null;
        }

        // "C:\x\app.exe -arg" or "\"C:\x\app.exe\" -arg" -> "C:\x\app.exe". Unquoted commands are
        // split on the first space, mirroring the original PowerShell.
        private static string ExecutableOf(string command)
        {
            if (string.IsNullOrEmpty(command)) { return null; }
            Match quoted = Regex.Match(command, "^\"([^\"]+)\"");
            if (quoted.Success) { return quoted.Groups[1].Value; }
            int space = command.IndexOf(' ');
            return space > 0 ? command.Substring(0, space) : command;
        }

        private static void ScanAppPaths(List<RegistryIssue> items)
        {
            try
            {
                using (RegistryKey root = OpenKey(AppPaths))
                {
                    if (root == null) { return; }
                    foreach (string name in root.GetSubKeyNames())
                    {
                        try
                        {
                            using (RegistryKey sub = root.OpenSubKey(name))
                            {
                                if (sub == null) { continue; }
                                string exe = sub.GetValue(null) as string;
                                if (!string.IsNullOrEmpty(exe) && !Exists(exe))
                                {
                                    items.Add(new RegistryIssue
                                    {
                                        Label = "Broken App Path: " + name,
                                        Detail = "Missing: " + exe,
                                        Selected = false,
                                        KeyPath = AppPaths + "\\" + name,
                                        ValueName = "",
                                        FixOp = "delete-key"
                                    });
                                }
                            }
                        }
                        catch { }
                    }
                }
            }
            catch { }
        }

        private static void ScanSharedDlls(List<RegistryIssue> items)
        {
            try
            {
                using (RegistryKey key = OpenKey(SharedDlls))
                {
                    if (key == null) { return; }
                    foreach (string name in key.GetValueNames())
                    {
                        if (string.IsNullOrEmpty(name) || name.StartsWith("PS", StringComparison.Ordinal)) { continue; }
                        if (!Exists(name))
                        {
                            items.Add(new RegistryIssue
                            {
                                Label = "Shared DLL reference missing",
                                Detail = name,
                                Selected = false,
                                KeyPath = SharedDlls,
                                ValueName = name,
                                FixOp = "delete-value"
                            });
                        }
                    }
                }
            }
            catch { }
        }

        private static void ScanRunKeys(List<RegistryIssue> items)
        {
            string[] runKeys =
            {
                @"HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run",
                @"HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce",
                @"HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run",
                @"HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce"
            };
            foreach (string runKey in runKeys)
            {
                try
                {
                    using (RegistryKey key = OpenKey(runKey))
                    {
                        if (key == null) { continue; }
                        foreach (string name in key.GetValueNames())
                        {
                            if (string.IsNullOrEmpty(name) || name.StartsWith("PS", StringComparison.Ordinal)) { continue; }
                            string command = key.GetValue(name) as string;
                            if (string.IsNullOrEmpty(command)) { continue; }
                            string exe = ExecutableOf(command);
                            if (!string.IsNullOrEmpty(exe) && exe.IndexOf('\\') >= 0 && !Exists(exe))
                            {
                                items.Add(new RegistryIssue
                                {
                                    Label = "Startup entry missing file: " + name,
                                    Detail = command,
                                    Selected = false,
                                    KeyPath = runKey,
                                    ValueName = name,
                                    FixOp = "delete-value"
                                });
                            }
                        }
                    }
                }
                catch { }
            }
        }

        private static void ScanFonts(List<RegistryIssue> items)
        {
            try
            {
                using (RegistryKey key = OpenKey(FontsKey))
                {
                    if (key == null) { return; }
                    string fontsDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "Fonts");
                    foreach (string name in key.GetValueNames())
                    {
                        if (string.IsNullOrEmpty(name) || name.StartsWith("PS", StringComparison.Ordinal)) { continue; }
                        string file = key.GetValue(name) as string;
                        if (string.IsNullOrEmpty(file)) { continue; }
                        if (file.IndexOf('\\') < 0) { file = Path.Combine(fontsDir, file); }
                        if (!Exists(file))
                        {
                            items.Add(new RegistryIssue
                            {
                                Label = "Font file missing: " + name,
                                Detail = file,
                                Selected = false,
                                KeyPath = FontsKey,
                                ValueName = name,
                                FixOp = "delete-value"
                            });
                        }
                    }
                }
            }
            catch { }
        }

        private static void ScanServices(List<RegistryIssue> items)
        {
            try
            {
                using (RegistryKey root = OpenKey(ServicesKey))
                {
                    if (root == null) { return; }
                    string windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
                    int seen = 0;
                    foreach (string name in root.GetSubKeyNames())
                    {
                        if (seen++ >= 400) { break; }
                        try
                        {
                            using (RegistryKey service = root.OpenSubKey(name))
                            {
                                if (service == null) { continue; }
                                string imagePath = service.GetValue("ImagePath") as string;
                                if (string.IsNullOrEmpty(imagePath)) { continue; }
                                string exe = ExecutableOf(imagePath);
                                if (string.IsNullOrEmpty(exe)) { continue; }
                                exe = Regex.Replace(exe, "^\\\\SystemRoot", windows, RegexOptions.IgnoreCase);
                                string lower = exe.ToLowerInvariant();
                                if (Regex.IsMatch(lower, @"^[a-z]:\\") &&
                                    !Regex.IsMatch(lower, @"\\windows\\") &&
                                    !Regex.IsMatch(lower, @"\\microsoft\\") &&
                                    !Exists(exe))
                                {
                                    items.Add(new RegistryIssue
                                    {
                                        Label = "Service '" + name + "' missing executable",
                                        Detail = exe,
                                        Selected = false,
                                        KeyPath = ServicesKey + "\\" + name,
                                        ValueName = "",
                                        FixOp = "delete-key"
                                    });
                                }
                            }
                        }
                        catch { }
                    }
                }
            }
            catch { }
        }

        private static void ScanUninstall(List<RegistryIssue> items)
        {
            string[] roots = { Uninstall64, Uninstall32, UninstallUser };
            foreach (string rootPath in roots)
            {
                try
                {
                    using (RegistryKey root = OpenKey(rootPath))
                    {
                        if (root == null) { continue; }
                        foreach (string name in root.GetSubKeyNames())
                        {
                            try
                            {
                                using (RegistryKey entry = root.OpenSubKey(name))
                                {
                                    if (entry == null) { continue; }
                                    string displayName = entry.GetValue("DisplayName") as string;
                                    if (string.IsNullOrEmpty(displayName)) { continue; }
                                    if (Regex.IsMatch(displayName, "^(Microsoft|Windows)|KB\\d{6,}|Security Update|Hotfix")) { continue; }
                                    string installLocation = entry.GetValue("InstallLocation") as string;
                                    string displayIcon = entry.GetValue("DisplayIcon") as string;
                                    bool installOk = !string.IsNullOrEmpty(installLocation) && Exists(installLocation);
                                    bool iconOk = false;
                                    if (!string.IsNullOrEmpty(displayIcon))
                                    {
                                        string iconPath = displayIcon.Split(',')[0].Trim('"', ' ');
                                        iconOk = iconPath.Length > 0 && Exists(iconPath);
                                    }
                                    if (!installOk && !iconOk && !string.IsNullOrEmpty(installLocation))
                                    {
                                        items.Add(new RegistryIssue
                                        {
                                            Label = "Orphaned uninstall entry: " + displayName,
                                            Detail = "Install folder missing",
                                            Selected = false,
                                            KeyPath = rootPath + "\\" + name,
                                            ValueName = "",
                                            FixOp = "delete-key"
                                        });
                                    }
                                }
                            }
                            catch { }
                        }
                    }
                }
                catch { }
            }
        }
    }
}
