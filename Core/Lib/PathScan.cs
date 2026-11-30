// Recursive size scan used by Get-CleanPathSize in Core\Actions\Clean\SystemCleanerScan.ps1.
//
// The PowerShell version allocated one PSObject per file (Get-ChildItem | Measure-Object), which
// costs seconds and hundreds of MB on folders such as %LOCALAPPDATA%\Temp with tens of thousands
// of entries. This walks with DirectoryInfo, skips reparse points (junctions would otherwise be
// counted twice and could loop), and swallows access errors per directory like -ErrorAction
// SilentlyContinue did.
using System;
using System.Collections.Generic;
using System.IO;

namespace SettDash.Core
{
    public static class PathScan
    {
        // Sums file lengths of every path. Missing paths count as 0; the same path passed twice is
        // counted twice (the existing callers rely on that).
        public static long GetTotalSize(string[] paths)
        {
            if (paths == null) { return 0; }
            long total = 0;
            foreach (string path in paths)
            {
                if (string.IsNullOrEmpty(path)) { continue; }
                try
                {
                    if (File.Exists(path))
                    {
                        total += new FileInfo(path).Length;
                    }
                    else if (Directory.Exists(path))
                    {
                        total += DirectorySize(new DirectoryInfo(path));
                    }
                }
                catch
                {
                    // Unreadable path: same as -ErrorAction SilentlyContinue.
                }
            }
            return total;
        }

        private static long DirectorySize(DirectoryInfo root)
        {
            long total = 0;
            var pending = new Stack<DirectoryInfo>();
            pending.Push(root);
            while (pending.Count > 0)
            {
                DirectoryInfo dir = pending.Pop();
                try
                {
                    foreach (FileInfo file in dir.EnumerateFiles())
                    {
                        try { total += file.Length; } catch { }
                    }
                }
                catch { }
                try
                {
                    foreach (DirectoryInfo child in dir.EnumerateDirectories())
                    {
                        try
                        {
                            if ((child.Attributes & FileAttributes.ReparsePoint) != 0) { continue; }
                        }
                        catch { continue; }
                        pending.Push(child);
                    }
                }
                catch { }
            }
            return total;
        }
    }
}
