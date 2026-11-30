// Raw D3DCompile interop for the GPU benchmark. Pulled out of GpuBenchmark.ps1's runtime Add-Type
// so the shader compiler is ready before the first run instead of being compiled on demand.
using System;
using System.Runtime.InteropServices;

public static class D3DShaderCompiler
{
    [DllImport("d3dcompiler_47.dll", CharSet = CharSet.Ansi)]
    private static extern int D3DCompile(
        [MarshalAs(UnmanagedType.LPStr)] string pSrcData, UIntPtr srcDataSize,
        string pSourceName, IntPtr pDefines, IntPtr pInclude,
        [MarshalAs(UnmanagedType.LPStr)] string pEntrypoint,
        [MarshalAs(UnmanagedType.LPStr)] string pTarget,
        uint flags1, uint flags2, out IntPtr ppCode, out IntPtr ppErrorMsgs);

    [ComImport, Guid("8BA5FB08-5195-40E2-AC58-0D989C3A0102"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3DBlobCOM
    {
        [PreserveSig] IntPtr GetBufferPointer();
        [PreserveSig] UIntPtr GetBufferSize();
    }

    public static byte[] Compile(string hlsl, string entryPoint, string target)
    {
        IntPtr code = IntPtr.Zero, errors = IntPtr.Zero;
        int hr = D3DCompile(hlsl, (UIntPtr)hlsl.Length, "shader.hlsl", IntPtr.Zero, IntPtr.Zero, entryPoint, target, 0, 0, out code, out errors);
        if (hr != 0)
        {
            string msg = "D3DCompile failed (HRESULT 0x" + hr.ToString("X8") + ")";
            if (errors != IntPtr.Zero)
            {
                var blobErr = (ID3DBlobCOM)Marshal.GetObjectForIUnknown(errors);
                IntPtr p = blobErr.GetBufferPointer();
                int len = (int)blobErr.GetBufferSize();
                msg = Marshal.PtrToStringAnsi(p, len) + " (HRESULT 0x" + hr.ToString("X8") + ")";
                Marshal.Release(errors);
            }
            throw new Exception(msg);
        }
        var blob = (ID3DBlobCOM)Marshal.GetObjectForIUnknown(code);
        IntPtr bufPtr = blob.GetBufferPointer();
        int bufLen = (int)blob.GetBufferSize();
        byte[] result = new byte[bufLen];
        Marshal.Copy(bufPtr, result, 0, bufLen);
        Marshal.Release(code);
        return result;
    }
}
