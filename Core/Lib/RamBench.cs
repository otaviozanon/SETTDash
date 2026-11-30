// RAM benchmark kernels for Core\Actions\Benchmark\RamBenchmark.ps1.
//
// The PowerShell versions of these loops were measurable in the result:
//   - the latency phase chased a permutation with `$idx = $order[$idx]` per interpreted step, so
//     the reported ns/access was the interpreter's cost, not the DRAM's;
//   - write/read passes paid a PowerShell iteration per 1 MB chunk, understating throughput.
// The outer timing/progress/cancel loop stays in PowerShell; only the inner work moved here, so
// the benchmark still reports the same shape of samples to the UI.
using System;
using System.Diagnostics;
using System.Threading;

namespace SettDash.Core
{
    public static class RamBench
    {
        // Copies $chunk repeatedly over the whole destination (same workload as the old per-chunk
        // PowerShell loop). Returns the bytes written.
        public static long WriteChunked(byte[] chunk, byte[] destination)
        {
            int chunkSize = chunk.Length;
            int size = destination.Length;
            int offset = 0;
            while (offset < size)
            {
                int length = Math.Min(chunkSize, size - offset);
                Buffer.BlockCopy(chunk, 0, destination, offset, length);
                offset += length;
            }
            return size;
        }

        // Reads the whole source into one small reused cache-sized buffer (the pure-read phase).
        public static long ReadChunked(byte[] source, byte[] scratch)
        {
            int chunkSize = scratch.Length;
            int size = source.Length;
            int offset = 0;
            while (offset < size)
            {
                int length = Math.Min(chunkSize, size - offset);
                Buffer.BlockCopy(source, offset, scratch, 0, length);
                offset += length;
            }
            return size;
        }

        // One read+write pass over two equally sized buffers.
        public static long Copy(byte[] source, byte[] destination)
        {
            Buffer.BlockCopy(source, 0, destination, 0, source.Length);
            return 2L * source.Length;
        }

        // Sattolo single-cycle permutation (same algorithm the PowerShell version used): every
        // element belongs to one cycle, so the pointer chase cannot be learned by the prefetcher.
        public static int[] BuildChaseOrder(int elements, int seed)
        {
            var order = new int[elements];
            for (int i = 0; i < elements; i++) { order[i] = i; }
            var random = new Random(seed);
            for (int i = elements - 1; i > 0; i--)
            {
                int j = random.Next(0, i);
                int swap = order[i];
                order[i] = order[j];
                order[j] = swap;
            }
            return order;
        }

        // Follows order[idx] $accesses times and returns the average nanoseconds per access.
        // Compiled, so the number now reflects memory latency instead of interpreter overhead.
        public static double ChaseNsPerAccess(int[] order, int accesses)
        {
            if (order == null || order.Length == 0 || accesses <= 0) { return 0.0; }
            int index = 0;
            var sw = Stopwatch.StartNew();
            for (int i = 0; i < accesses; i++) { index = order[index]; }
            sw.Stop();
            GC.KeepAlive(order);
            return sw.Elapsed.TotalMilliseconds * 1000000.0 / accesses;
        }
    }

    // Multi-threaded copy bandwidth: one worker per logical core, each with a private source and
    // destination buffer, exactly like the RunspacePool version - but without a PowerShell
    // runspace per thread. The PowerShell side keeps polling TotalBytes once per second for the
    // chart and can Cancel() at any time.
    public sealed class MultiCopyRunner : IDisposable
    {
        private readonly Thread[] _threads;
        private readonly long[] _counters;
        private volatile bool _cancel;
        private bool _disposed;

        public int Threads { get { return _threads.Length; } }

        public MultiCopyRunner(int perThreadMB, double seconds)
        {
            int threadCount = Environment.ProcessorCount;
            _threads = new Thread[threadCount];
            _counters = new long[threadCount];
            var start = new ManualResetEventSlim(false);
            for (int i = 0; i < threadCount; i++)
            {
                int slot = i;
                var worker = new Thread(delegate()
                {
                    try
                    {
                        int size = perThreadMB * 1024 * 1024;
                        var source = new byte[size];
                        var destination = new byte[size];
                        new Random(slot * 7919 + 13).NextBytes(source);
                        start.Wait();
                        var sw = Stopwatch.StartNew();
                        while (sw.Elapsed.TotalSeconds < seconds && !_cancel)
                        {
                            Buffer.BlockCopy(source, 0, destination, 0, size);
                            Interlocked.Add(ref _counters[slot], 2L * size);
                        }
                    }
                    catch
                    {
                        // Allocation failure only disables this worker; the caller sees a lower
                        // total instead of a broken sample.
                    }
                });
                worker.IsBackground = true;
                worker.Name = "SETTDash RAM copy " + slot;
                _threads[i] = worker;
                worker.Start();
            }
            start.Set();
        }

        public long TotalBytes
        {
            get
            {
                long total = 0;
                for (int i = 0; i < _counters.Length; i++) { total += Interlocked.Read(ref _counters[i]); }
                return total;
            }
        }

        public bool Done
        {
            get
            {
                for (int i = 0; i < _threads.Length; i++) { if (_threads[i].IsAlive) { return false; } }
                return true;
            }
        }

        public void Cancel() { _cancel = true; }

        public void Dispose()
        {
            if (_disposed) { return; }
            _disposed = true;
            _cancel = true;
        }
    }
}
