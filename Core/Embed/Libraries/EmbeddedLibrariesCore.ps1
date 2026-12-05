#region EMBEDDED LIBRARIES (LibreHardwareMonitorLib + HidSharp)
# Mirrors ResetExplode's SensorMonitor.cs: uses the same LibreHardwareMonitorLib (MPL 2.0) to read
# granular per-sensor CPU/GPU/motherboard/storage/network telemetry (temperature, power, per-core
# clock, fan speed, etc.) instead of generic WMI counters. HidSharp is a runtime dependency of
# LibreHardwareMonitorLib (USB HID access for some controllers/coolers).
$Script:EmbeddedLibraries = @{}
$Script:LHMAvailable = $false
$Script:LHMInitFailed = $false
$Script:LHMComputer = $null

# Used by: Start-GpuD3D11Benchmark. Vortice.Direct3D11/DXGI (MIT) + SharpGen.Runtime wrap the raw
# D3D11 COM API with managed types, letting us create a real hardware device and off-screen render
# target instead of relying on WPF's software-only RenderTargetBitmap compositor.
$Script:Vortice3DAvailable = $false
$Script:Vortice3DInitFailed = $false

# Order matters: each later DLL depends on the ones before it (transitive .NET Standard 2.0 deps
# first, then SharpGen's COM interop runtime, then Vortice's math/DXGI/Direct3D11 wrappers).
$Script:Vortice3DLibraryOrder = @(
    "System.Numerics.Vectors.dll",
    "System.Memory.dll",
    "System.Runtime.CompilerServices.Unsafe.dll",
    "SharpGen.Runtime.dll",
    "SharpGen.Runtime.COM.dll",
    "Vortice.Mathematics.dll",
    "Vortice.DirectX.dll",
    "Vortice.DXGI.dll",
    "Vortice.Direct3D11.dll"
)

# Extracted + loaded on first use rather than at startup, so a missing/broken DLL degrades to the
# PowerShell fallbacks instead of blocking the app. Callers check the return value.
$Script:SettCoreAvailable = $false
$Script:SettCoreFailed = $false
$Script:SettCoreDllPath = $null

# Used by: RAM benchmark, file/registry scans, signature checks, sensor polling.
# Loads Core\Lib\*.cs (compiled by Build.ps1). Returns $false when the DLL cannot be extracted or
# loaded, and every caller keeps a pure-PowerShell path for that case.
function Initialize-SettCore {
    if ($Script:SettCoreAvailable) { return $true }
    if ($Script:SettCoreFailed) { return $false }
    try {
        $libDir = Join-Path (Get-EmbeddedRuntimeDir) "Libraries"
        $outPath = Join-Path $libDir "SettDash.Core.dll"
        [void](Save-EmbeddedFile -Path $outPath -Bytes (Expand-EmbeddedBlob $Script:EmbeddedLibraries["SettDash.Core.dll"]))
        Add-Type -Path $outPath -ErrorAction Stop
        $Script:SettCoreDllPath = $outPath
        $Script:SettCoreAvailable = $true
        return $true
    } catch {
        $Script:SettCoreFailed = $true
        if (Get-Command Write-GuiLog -CommandType Function -ErrorAction SilentlyContinue) {
            Write-GuiLog ("SettDash.Core init failed: {0}" -f $_.Exception.Message) "WARN"
        }
        return $false
    }
}

# Extracts (once per running version) and loads the Vortice/SharpGen DLL chain required for real
# Direct3D11 GPU rendering. Safe to call multiple times (no-op after the first success/failure).
function Initialize-Vortice3D {
    if ($Script:Vortice3DAvailable) { return $true }
    if ($Script:Vortice3DInitFailed) { return $false }
    try {
        $libDir = Join-Path (Get-EmbeddedRuntimeDir) "Libraries"
        foreach ($key in $Script:Vortice3DLibraryOrder) {
            $outPath = Join-Path $libDir $key
            [void](Save-EmbeddedFile -Path $outPath -Bytes (Expand-EmbeddedBlob $Script:EmbeddedLibraries[$key]))
            Add-Type -Path $outPath -ErrorAction Stop
        }
        $Script:Vortice3DAvailable = $true
        return $true
    } catch {
        $Script:Vortice3DInitFailed = $true
        Write-GuiLog "Vortice Direct3D11 init failed: $_" "WARN"
        return $false
    }
}

# LibreHardwareMonitor 0.9.4 (Ring0.GetFilePath) writes its kernel driver next to the running
# executable (Path.ChangeExtension(MainModule.FileName, ".sys")) whenever that folder is writable.
# A directory at that exact path makes its "can I create this file?" check fail, so the driver
# falls back to the folder the library was extracted to (%LOCALAPPDATA%\SETTDash\runtime) instead
# of the user's Desktop or program folder. The placeholder only exists during Open().
function Lock-LhmDriverPath {
    param([string]$AppRoot)
    if (-not $AppRoot) { return $null }
    $path = Join-Path $AppRoot "SETTDash.sys"
    # A driver file left behind by an older build/crash would block the directory; it is not
    # loaded at this point (nothing opened it yet in this process).
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        try { Remove-Item -LiteralPath $path -Force -ErrorAction Stop } catch { return $null }
    }
    try {
        New-Item -Path $path -ItemType Directory -Force -ErrorAction Stop | Out-Null
        return $path
    } catch { return $null }
}

function Unlock-LhmDriverPath {
    param([string]$Path)
    if (-not $Path) { return }
    try { Remove-Item -LiteralPath $Path -Force -Recurse -ErrorAction Stop } catch {}
}

# Used by: Show-PageYourPCSensors. Extracts the embedded DLLs to <runtime>\v<version>\Libraries
# (verified against the blob), loads them via Add-Type and opens a LibreHardwareMonitor.Hardware.Computer instance with the same
# flags SensorMonitor.cs uses. Safe to call multiple times (no-op after the first success/failure).
function Initialize-LibreHardwareMonitor {
    $driverLock = Lock-LhmDriverPath $Script:AppDir
    try { return Initialize-LibreHardwareMonitorCore }
    finally { Unlock-LhmDriverPath $driverLock }
}

function Initialize-LibreHardwareMonitorCore {
    if ($Script:LHMAvailable) { return $true }
    if ($Script:LHMInitFailed) { return $false }
    # Preferred path: Core\Lib\Sensors.cs owns Computer.Open/Update on one dedicated thread. The
    # old code opened it on the UI thread and walked it from a DispatcherTimer, which stalled the
    # window for the duration of every hardware read.
    if (Initialize-SettCore) {
        try {
            # HidSharp + LibreHardwareMonitor must be loaded in the AppDomain before the compiled
            # service opens the Computer: LHM resolves HidSharp lazily for controllers, and a
            # missing dependency inside its own worker thread kills the process instead of throwing.
            $libDir = Join-Path (Get-EmbeddedRuntimeDir) "Libraries"
            foreach ($key in @("HidSharp.dll", "LibreHardwareMonitorLib.dll")) {
                $outPath = Join-Path $libDir $key
                [void](Save-EmbeddedFile -Path $outPath -Bytes (Expand-EmbeddedBlob $Script:EmbeddedLibraries[$key]))
                Add-Type -Path $outPath -ErrorAction Stop
            }
            if ([SettDash.Core.Sensors.SensorService]::EnsureStarted(20000)) {
                $Script:LHMAvailable = $true
                Write-GuiLog "LibreHardwareMonitor initialized (dedicated poll thread)" "OK"
                return $true
            }
            $Script:LHMInitFailed = $true
            Write-GuiLog ("LibreHardwareMonitor init failed: {0}" -f [SettDash.Core.Sensors.SensorService]::LastError) "WARN"
            return $false
        } catch {
            $Script:LHMInitFailed = $true
            Write-GuiLog "LibreHardwareMonitor init failed: $_" "WARN"
            return $false
        }
    }
    try {
        $libDir = Join-Path (Get-EmbeddedRuntimeDir) "Libraries"
        foreach ($key in @("HidSharp.dll", "LibreHardwareMonitorLib.dll")) {
            $outPath = Join-Path $libDir $key
            [void](Save-EmbeddedFile -Path $outPath -Bytes (Expand-EmbeddedBlob $Script:EmbeddedLibraries[$key]))
            Add-Type -Path $outPath -ErrorAction Stop
        }
        $computer = New-Object -TypeName "LibreHardwareMonitor.Hardware.Computer"
        $computer.IsCpuEnabled = $true
        $computer.IsGpuEnabled = $true
        $computer.IsMemoryEnabled = $true
        $computer.IsMotherboardEnabled = $true
        $computer.IsStorageEnabled = $true
        $computer.IsNetworkEnabled = $true
        $computer.IsControllerEnabled = $true
        $computer.Open()
        $Script:LHMComputer = $computer
        $Script:LHMAvailable = $true
        Write-GuiLog "LibreHardwareMonitor initialized (granular CPU/GPU/storage sensors enabled)" "OK"
        return $true
    } catch {
        $Script:LHMInitFailed = $true
        Write-GuiLog "LibreHardwareMonitor init failed: $_" "WARN"
        return $false
    }
}

# Recursively walks one hardware node (and its sub-hardware), appending every sensor reading to $List.
function Walk-LHMHardwareInternal {
    param($Hw, $List)
    try { $Hw.Update() } catch {}
    foreach ($s in $Hw.Sensors) {
        # NOTE: rows are added even when Value is currently null (mirrors ResetExplode's Walk(), which
        # always creates the SensorRow and lets Format() render "—"). Many sensors (Fan/Voltage/Control/
        # Throughput) report null on the very first poll - skipping them here used to make their whole
        # category vanish from the pills until that exact sensor happened to have a value already.
        $List.Add([PSCustomObject]@{
            HardwareType = $Hw.HardwareType.ToString()
            HardwareName = $Hw.Name
            SensorType   = $s.SensorType.ToString()
            SensorName   = $s.Name
            Value        = $(if ($null -ne $s.Value) { [double]$s.Value } else { $null })
            Min          = $(if ($null -ne $s.Min) { [double]$s.Min } else { $null })
            Max          = $(if ($null -ne $s.Max) { [double]$s.Max } else { $null })
        }) | Out-Null
    }
    foreach ($sub in $Hw.SubHardware) { Walk-LHMHardwareInternal -Hw $sub -List $List }
}

# Returns every current sensor reading across all detected hardware, mirroring SensorMonitor.Refresh/Walk.
function Get-LHMSensorRows {
    if (-not $Script:LHMAvailable) { return @() }
    # Latest snapshot from the dedicated poll thread: no hardware call happens on the caller's
    # thread (previously this ran Computer.Update for every hardware node on the UI thread).
    if ($Script:SettCoreAvailable) {
        try { return @([SettDash.Core.Sensors.SensorService]::Snapshot()) } catch { }
    }
    if (-not $Script:LHMComputer) { return @() }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($hw in $Script:LHMComputer.Hardware) { Walk-LHMHardwareInternal -Hw $hw -List $list }
    return $list
}

# Formats a raw sensor value according to its LibreHardwareMonitor SensorType.
# $Value may be $null (e.g. Min/Max not yet sampled) -> renders as "—", mirroring SensorRow.Format.
function Format-LHMSensorValue {
    param([string]$Type, $Value)
    if ($null -eq $Value) { return "—" }
    $Value = [double]$Value
    switch ($Type) {
        "Temperature" { "$([math]::Round($Value,1)) °C" }
        "Load"        { "$([math]::Round($Value,1)) %" }
        "Power"       { "$([math]::Round($Value,2)) W" }
        "Clock"       { "$([math]::Round($Value,0)) MHz" }
        "Fan"         { "$([math]::Round($Value,0)) RPM" }
        "Voltage"     { "$([math]::Round($Value,3)) V" }
        "Current"     { "$([math]::Round($Value,2)) A" }
        "Data"        { "$([math]::Round($Value,1)) GB" }
        "SmallData"   { "$([math]::Round($Value,1)) MB" }
        "Throughput"  { "$([math]::Round($Value/1MB,2)) MB/s" }
        "Flow"        { "$([math]::Round($Value,1)) L/h" }
        "Control"     { "$([math]::Round($Value,0)) %" }
        "Level"       { "$([math]::Round($Value,1)) %" }
        "Factor"      { "$([math]::Round($Value,2))" }
        "Energy"      { "$([math]::Round($Value,1)) mWh" }
        "Noise"       { "$([math]::Round($Value,0)) dBA" }
        "Humidity"    { "$([math]::Round($Value,1)) %" }
        default       { "$Value" }
    }
}

# Returns display rows (grouped by hardware name, with headers when more than one device) for the
# given set of LibreHardwareMonitor HardwareType names - used to build each Sensors page category tab.
function Get-LHMCategoryRows {
    param([string[]]$HardwareTypes)
    $rows = @()
    $all = @(Get-LHMSensorRows | Where-Object { $HardwareTypes -contains $_.HardwareType })
    $groups = @($all | Group-Object HardwareName)
    foreach ($g in $groups) {
        if ($groups.Count -gt 1) { $rows += @{IsHeader=$true; Label=$g.Name} }
        foreach ($s in $g.Group) {
            $rows += @{Label=$s.SensorName; Value=(Format-LHMSensorValue $s.SensorType $s.Value)}
        }
    }
    return $rows
}
#endregion
