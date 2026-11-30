// CPU benchmark kernels, previously compiled at runtime by Add-Type in
// Core\Actions\Benchmark\CpuBenchmark.ps1. Same code, now compiled with the rest of SettDash.Core:
// no per-run compilation, no C# 5 limit, and the type is available to every runspace because the
// assembly lives in the process AppDomain.
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class SettCpuKernels
{
    public const int Version = 1;
    // Counted floating-point operations per Float-kernel iteration:
    // 4 x (mul+add) for a0..a7 = 16, plus 4 mul + 3 add + 1 sqrt + 1 add into acc = 9.
    public const int FlopsPerIteration = 25;

    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GetCurrentThread();
    [DllImport("kernel32.dll", SetLastError = true)] private static extern UIntPtr SetThreadAffinityMask(IntPtr hThread, UIntPtr dwThreadAffinityMask);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetPriorityClass(IntPtr hProcess, uint dwPriorityClass);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetThreadPriority(IntPtr hThread, int nPriority);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetProcessInformation(IntPtr hProcess, int infoClass, ref POWER_THROTTLING_STATE state, int size);

    [StructLayout(LayoutKind.Sequential)]
    private struct POWER_THROTTLING_STATE { public uint Version; public uint ControlMask; public uint StateMask; }

    private const uint HIGH_PRIORITY_CLASS = 0x00000080;
    private const uint NORMAL_PRIORITY_CLASS = 0x00000020;
    private const int THREAD_PRIORITY_HIGHEST = 2;
    private const int ProcessPowerThrottling = 4;
    private const uint PROCESS_POWER_THROTTLING_EXECUTION_SPEED = 0x1;

    // Set by the GUI thread on Stop; checked between inner chunks (a few microseconds), so a run
    // aborts promptly instead of after the current multi-second pass.
    private static volatile bool s_cancel;
    // Written once per block so the JIT cannot prove the kernel results are dead and delete them.
    private static ulong s_sink;
    private static ulong[] s_hashData;

    public static void ResetCancel() { s_cancel = false; }
    public static void RequestCancel() { s_cancel = true; }

    public static int LogicalProcessors { get { return Environment.ProcessorCount; } }

    // Process-wide setup: high priority plus a disabled power-throttling execution-speed mask, so
    // Windows does not downclock the benchmark as a background workload (EcoQoS). Also allocates
    // the Hash kernel buffer here, never inside a timed block.
    public static void Prepare()
    {
        try { SetPriorityClass(GetCurrentProcess(), HIGH_PRIORITY_CLASS); } catch { }
        try {
            var st = new POWER_THROTTLING_STATE();
            st.Version = 1; st.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED; st.StateMask = 0;
            SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, ref st, Marshal.SizeOf(typeof(POWER_THROTTLING_STATE)));
        } catch { }
        if (s_hashData == null) {
            var data = new ulong[(4 * 1024 * 1024) / 8];
            ulong x = 0x243F6A8885A308D3UL;
            for (int i = 0; i < data.Length; i++) {
                x ^= x << 13; x ^= x >> 7; x ^= x << 17;
                data[i] = x;
            }
            s_hashData = data;
        }
    }

    public static void Restore()
    {
        try { SetPriorityClass(GetCurrentProcess(), NORMAL_PRIORITY_CLASS); } catch { }
    }

    public class BlockResult
    {
        public string Kernel;
        public int Threads;
        public double Units;
        public double Seconds;
        public double Score { get { return Seconds > 0.0 ? Units / Seconds : 0.0; } }
    }

    // Runs one timed block: spawns 'threads' workers (each pinned to one logical CPU), releases
    // them together and sums their units over the wall-clock time they were running. Thread
    // creation is ~1% of a 400 ms block and is deliberately included in the wall time, so the
    // reported score is what the machine actually delivered.
    public static BlockResult RunBlock(string kernel, int milliseconds, int threads)
    {
        if (threads < 1) threads = 1;
        int cpus = Environment.ProcessorCount;
        if (threads > cpus) threads = cpus;

        var units = new double[threads];
        var workers = new Thread[threads];
        var gate = new ManualResetEventSlim(false);

        for (int t = 0; t < threads; t++) {
            int index = t;
            workers[t] = new Thread(new ThreadStart(delegate {
                try { SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST); } catch { }
                // >62 logical CPUs means multiple processor groups; leave those unpinned (the
                // 64-bit affinity mask cannot address them anyway).
                if (index < 62) {
                    try { SetThreadAffinityMask(GetCurrentThread(), (UIntPtr)(1UL << index)); } catch { }
                }
                gate.Wait();
                units[index] = RunKernel(kernel, milliseconds);
            }));
            workers[t].IsBackground = true;
            workers[t].Start();
        }

        var sw = Stopwatch.StartNew();
        gate.Set();
        for (int t = 0; t < threads; t++) workers[t].Join();
        sw.Stop();

        double total = 0.0;
        for (int t = 0; t < threads; t++) total += units[t];

        var result = new BlockResult();
        result.Kernel = kernel;
        result.Threads = threads;
        result.Units = total;
        result.Seconds = sw.Elapsed.TotalSeconds;
        return result;
    }

    private static double RunKernel(string kernel, int ms)
    {
        if (kernel == "Float") return KernelFloat(ms);
        if (kernel == "Hash") return KernelHash(ms);
        return KernelInteger(ms);
    }

    // Integer: xorshift + 64-bit multiply + rotate, with one data-dependent branch taken ~12% of
    // the time. Mixes the integer ALU (mul/xor/shift/rotate) with the branch predictor, which is
    // what most scalar game/server code actually spends its integer cycles on.
    private static double KernelInteger(int ms)
    {
        ulong x = 0x9E3779B97F4A7C15UL;
        ulong acc = 0x1234567UL;
        long ops = 0;
        var sw = Stopwatch.StartNew();
        while (true) {
            for (int i = 0; i < 2048; i++) {
                x ^= x >> 12;
                x ^= x << 25;
                x ^= x >> 27;
                ulong m = x * 0x2545F4914F6CDD1DUL;
                if ((m & 0x1C000000UL) == 0) acc += m; else acc ^= m;
                acc = (acc << 9) | (acc >> 55);
                x += 0x9E3779B97F4A7C15UL;
            }
            ops += 2048;
            if (sw.ElapsedMilliseconds >= ms || s_cancel) break;
        }
        s_sink ^= acc;
        return (double)ops;
    }

    // Float: eight independent mul/add chains (so the FPU throughput is measured, not the latency
    // of one dependent chain) plus one sqrt per iteration from already-computed values, which
    // keeps sqrt throughput-bound as well. All values stay bounded (each chain converges to a
    // small constant, sqrt input is a sum of squares).
    private static double KernelFloat(int ms)
    {
        double a0 = 1.0, a1 = 1.1, a2 = 1.2, a3 = 1.3, a4 = 1.4, a5 = 1.5, a6 = 1.6, a7 = 1.7;
        double acc = 0.0;
        const double k = 1.0000000001;
        const double d = 0.0000000001;
        long iters = 0;
        var sw = Stopwatch.StartNew();
        while (true) {
            for (int i = 0; i < 1024; i++) {
                a0 = a0 * k + d; a1 = a1 * k + d; a2 = a2 * k + d; a3 = a3 * k + d;
                a4 = a4 * k + d; a5 = a5 * k + d; a6 = a6 * k + d; a7 = a7 * k + d;
                acc += Math.Sqrt(a0 * a0 + a1 * a1 + a2 * a2 + a3 * a3);
            }
            iters += 1024;
            if (sw.ElapsedMilliseconds >= ms || s_cancel) break;
        }
        s_sink ^= (ulong)BitConverter.DoubleToInt64Bits(acc + a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7);
        return (double)(iters * FlopsPerIteration);
    }

    // Hash: eight independent FNV-style lanes over a 4 MB buffer (larger than any consumer L2,
    // small enough to stay in L3 on most CPUs). Measures cache/L3 read throughput fused with the
    // integer multiply pipeline - the access pattern behind hashing, checksums and table lookups.
    private static double KernelHash(int ms)
    {
        ulong[] data = s_hashData;
        int n = data.Length;
        ulong h0 = 0x9E3779B97F4A7C15UL, h1 = 0xC2B2AE3D27D4EB4FUL;
        ulong h2 = 0x165667B19E3779F9UL, h3 = 0x85EBCA77C2B2AE63UL;
        ulong h4 = 0x27D4EB2F165667C5UL, h5 = 0x94D049BB133111EBUL;
        ulong h6 = 0xD6E8FEB86659FD93UL, h7 = 0xA0761D6478BD642FUL;
        long bytes = 0;
        var sw = Stopwatch.StartNew();
        while (true) {
            for (int i = 0; i < n; i += 8) {
                h0 = (h0 ^ data[i]) * 0x100000001B3UL;
                h1 = (h1 ^ data[i + 1]) * 0x9E3779B97F4A7C15UL;
                h2 = (h2 ^ data[i + 2]) * 0xC2B2AE3D27D4EB4FUL;
                h3 = (h3 ^ data[i + 3]) * 0x165667B19E3779F9UL;
                h4 = (h4 ^ data[i + 4]) * 0x85EBCA77C2B2AE63UL;
                h5 = (h5 ^ data[i + 5]) * 0x27D4EB2F165667C5UL;
                h6 = (h6 ^ data[i + 6]) * 0x94D049BB133111EBUL;
                h7 = (h7 ^ data[i + 7]) * 0xA0761D6478BD642FUL;
            }
            bytes += (long)n * 8L;
            if (sw.ElapsedMilliseconds >= ms || s_cancel) break;
        }
        s_sink ^= h0 ^ h1 ^ h2 ^ h3 ^ h4 ^ h5 ^ h6 ^ h7;
        return (double)bytes;
    }
}
