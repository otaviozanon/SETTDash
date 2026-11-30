// Unbuffered 4K I/O handle used by the Disk benchmark (previously Add-Type'd twice, once inline
// and once inside every queue-depth runspace). Lives in SettDash.Core now; the assembly is in the
// process AppDomain, so the runspace workers see the type without compiling anything.
using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class SettDiskIo
{
    const uint GENERIC_READ = 0x80000000;
    const uint GENERIC_WRITE = 0x40000000;
    const uint FILE_SHARE_READ = 0x1;
    const uint FILE_SHARE_WRITE = 0x2;
    const uint OPEN_EXISTING = 3;
    const uint FILE_FLAG_NO_BUFFERING = 0x20000000;

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    private static extern SafeFileHandle CreateFile(string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    // FILE_SHARE_READ | FILE_SHARE_WRITE: the queue-depth test opens this same file from several
    // threads concurrently, each requesting GENERIC_READ | GENERIC_WRITE. Without also sharing
    // WRITE, the first handle blocks every later open with ERROR_SHARING_VIOLATION and the test
    // silently collapses to one worker.
    public static SafeFileHandle OpenUnbuffered(string path)
    {
        SafeFileHandle h = CreateFile(path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_NO_BUFFERING, IntPtr.Zero);
        if (h.IsInvalid) throw new IOException("CreateFile (unbuffered) failed, Win32 error " + Marshal.GetLastWin32Error());
        return h;
    }
}
