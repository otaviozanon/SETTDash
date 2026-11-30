// Owns the LibreHardwareMonitor Computer on a dedicated thread.
//
// Why this exists: the page used to call Computer.Open() on the WPF UI thread and then Update()
// on it from a timer on that same thread (a background-runspace attempt came back empty because
// the Ring0 handles were opened on the UI thread). Opening and reading on ONE background thread
// removes the multi-second stall from the UI without fighting handle affinity, and returns plain
// objects instead of one PSCustomObject per sensor.
using System;
using System.Collections.Generic;
using System.Threading;
using LibreHardwareMonitor.Hardware;

namespace SettDash.Core.Sensors
{
    public sealed class SensorReading
    {
        public string HardwareType { get; set; }
        public string HardwareName { get; set; }
        public string SensorType { get; set; }
        public string SensorName { get; set; }
        public double? Value { get; set; }
        public double? Min { get; set; }
        public double? Max { get; set; }
    }

    public static class SensorService
    {
        private static readonly object Gate = new object();
        private static readonly ManualResetEventSlim ReadyEvent = new ManualResetEventSlim(false);
        private static Thread _thread;
        private static volatile bool _ready;
        private static volatile bool _failed;
        private static volatile bool _stopping;
        private static volatile SensorReading[] _last = new SensorReading[0];
        private static volatile string _error = "";

        public static bool IsReady { get { return _ready; } }
        public static string LastError { get { return _error; } }

        // Starts the poll thread once and waits for Computer.Open() to finish. Returns false when
        // the hardware layer cannot be opened (missing/blocked driver, no PawnIO, ...), which the
        // caller treats exactly like the old failed-initialization flag.
        public static bool EnsureStarted(int timeoutMs)
        {
            if (_ready) { return true; }
            if (_failed) { return false; }
            lock (Gate)
            {
                if (_thread == null)
                {
                    _thread = new Thread(Loop);
                    _thread.IsBackground = true;
                    _thread.Name = "SETTDash sensors";
                    _thread.Start();
                }
            }
            ReadyEvent.Wait(timeoutMs <= 0 ? 20000 : timeoutMs);
            return _ready;
        }

        public static bool EnsureStarted() { return EnsureStarted(20000); }

        // Latest complete snapshot (all hardware walked). Never blocks on the hardware after the
        // first successful start; the caller may be a UI timer.
        public static SensorReading[] Snapshot()
        {
            if (!EnsureStarted()) { return new SensorReading[0]; }
            SensorReading[] current = _last;
            return (SensorReading[])current.Clone();
        }

        public static void Stop() { _stopping = true; }

        private static void Loop()
        {
            Computer computer = null;
            try
            {
                computer = new Computer
                {
                    IsCpuEnabled = true,
                    IsGpuEnabled = true,
                    IsMemoryEnabled = true,
                    IsMotherboardEnabled = true,
                    IsStorageEnabled = true,
                    IsNetworkEnabled = true,
                    IsControllerEnabled = true
                };
                computer.Open();
                while (!_stopping)
                {
                    var list = new List<SensorReading>(256);
                    foreach (IHardware hardware in computer.Hardware) { Walk(hardware, list); }
                    _last = list.ToArray();
                    _ready = true;
                    ReadyEvent.Set();
                    for (int i = 0; i < 10 && !_stopping; i++) { Thread.Sleep(100); }
                }
            }
            catch (Exception ex)
            {
                _error = ex.Message;
                _failed = true;
                ReadyEvent.Set();
            }
            finally
            {
                if (computer != null) { try { computer.Close(); } catch { } }
            }
        }

        private static void Walk(IHardware hardware, List<SensorReading> list)
        {
            try { hardware.Update(); } catch { }
            ISensor[] sensors = hardware.Sensors;
            if (sensors != null)
            {
                foreach (ISensor sensor in sensors)
                {
                    if (sensor == null) { continue; }
                    list.Add(new SensorReading
                    {
                        HardwareType = hardware.HardwareType.ToString(),
                        HardwareName = hardware.Name,
                        SensorType = sensor.SensorType.ToString(),
                        SensorName = sensor.Name,
                        Value = sensor.Value,
                        Min = sensor.Min,
                        Max = sensor.Max
                    });
                }
            }
            IHardware[] sub = hardware.SubHardware;
            if (sub != null)
            {
                foreach (IHardware child in sub) { Walk(child, list); }
            }
        }
    }
}
