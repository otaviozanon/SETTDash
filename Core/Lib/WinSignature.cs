// Authenticode check used by the Startup/Services scan in
// Core\Actions\Clean\StartupManagerScan.ps1.
//
// Get-AuthenticodeSignature costs tens of milliseconds per executable because it goes through the
// PowerShell security provider. WinVerifyTrust is the same OS call without that layer, which is
// what makes the scan feel instant. Signer name still comes from the embedded certificate, and the
// publisher extraction keeps the "O=..." rule the old code used.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using System.Text.RegularExpressions;

namespace SettDash.Core
{
    public static class WinSignature
    {
        private const uint WTD_UI_NONE = 2;
        private const uint WTD_REVOKE_NONE = 0;
        private const uint WTD_CHOICE_FILE = 1;
        private const uint WTD_STATEACTION_VERIFY = 1;
        private const uint WTD_STATEACTION_CLOSE = 2;
        private const uint WTD_CACHE_ONLY_URL_RETRIEVAL = 0x1000;

        [StructLayout(LayoutKind.Sequential)]
        private struct WINTRUST_FILE_INFO
        {
            public uint cbStruct;
            public IntPtr pcwszFilePath;
            public IntPtr hFile;
            public IntPtr pgKnownSubject;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct WINTRUST_DATA
        {
            public uint cbStruct;
            public IntPtr pPolicyCallbackData;
            public IntPtr pSIPClientData;
            public uint dwUIChoice;
            public uint fdwRevocationChecks;
            public uint dwUnionChoice;
            public IntPtr pFile;
            public uint dwStateAction;
            public IntPtr hWVTStateData;
            public IntPtr pwszURLReference;
            public uint dwProvFlags;
            public uint dwUIContext;
            public IntPtr pSignatureSettings;
        }

        [DllImport("wintrust.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint WinVerifyTrust(IntPtr hwnd, ref Guid pgActionID, IntPtr pWVTData);

        private static readonly Guid WINTRUST_ACTION_GENERIC_VERIFY_V2 =
            new Guid("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");

        // True when the file carries a valid embedded Authenticode signature. Catalog-signed
        // binaries (most of %windir%\System32) have no embedded signature, so callers must keep
        // their existing "lives under Windows" fallback instead of treating false as unsigned.
        public static bool HasValidSignature(string path)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) { return false; }
            IntPtr fileInfo = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(WINTRUST_FILE_INFO)));
            IntPtr filePath = Marshal.StringToHGlobalUni(path);
            IntPtr dataPtr = IntPtr.Zero;
            try
            {
                var file = new WINTRUST_FILE_INFO
                {
                    cbStruct = (uint)Marshal.SizeOf(typeof(WINTRUST_FILE_INFO)),
                    pcwszFilePath = filePath
                };
                Marshal.StructureToPtr(file, fileInfo, false);

                var data = new WINTRUST_DATA
                {
                    cbStruct = (uint)Marshal.SizeOf(typeof(WINTRUST_DATA)),
                    dwUIChoice = WTD_UI_NONE,
                    fdwRevocationChecks = WTD_REVOKE_NONE,
                    dwUnionChoice = WTD_CHOICE_FILE,
                    pFile = fileInfo,
                    dwStateAction = WTD_STATEACTION_VERIFY,
                    dwProvFlags = WTD_CACHE_ONLY_URL_RETRIEVAL
                };
                dataPtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(WINTRUST_DATA)));
                Marshal.StructureToPtr(data, dataPtr, false);

                Guid action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
                uint result = WinVerifyTrust(IntPtr.Zero, ref action, dataPtr);

                var close = (WINTRUST_DATA)Marshal.PtrToStructure(dataPtr, typeof(WINTRUST_DATA));
                close.dwStateAction = WTD_STATEACTION_CLOSE;
                Marshal.StructureToPtr(close, dataPtr, false);
                WinVerifyTrust(IntPtr.Zero, ref action, dataPtr);

                return result == 0;
            }
            catch
            {
                return false;
            }
            finally
            {
                if (dataPtr != IntPtr.Zero) { Marshal.FreeHGlobal(dataPtr); }
                Marshal.FreeHGlobal(fileInfo);
                Marshal.FreeHGlobal(filePath);
            }
        }

        // "Unsigned" when the file is readable but has no valid signature, the O= company when it
        // has one, and null when the file itself cannot be inspected (same as the old catch path).
        public static string GetPublisher(string path)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) { return null; }
            try
            {
                if (!HasValidSignature(path)) { return "Unsigned"; }
                var certificate = new X509Certificate2(X509Certificate.CreateFromSignedFile(path));
                Match match = Regex.Match(certificate.Subject, @"O=([^,]+)");
                return match.Success ? match.Groups[1].Value.Trim() : "Unsigned";
            }
            catch
            {
                return null;
            }
        }

        public static bool IsMicrosoftPublisher(string path)
        {
            string publisher = GetPublisher(path);
            return publisher != null &&
                   publisher.Equals("Microsoft Corporation", StringComparison.OrdinalIgnoreCase);
        }
    }
}
