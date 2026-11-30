# CPU benchmark: three compiled (C#) kernels run for a fixed time budget, single-thread and
# all-core - Integer (xorshift/rotate ALU chain with a data-dependent branch), Float (eight
# independent mul/add chains plus a throughput sqrt) and Hash (FNV-style 64-bit mixing over a 4 MB
# cache-resident buffer).
#
# Why the kernels are C# instead of PowerShell loops: the previous revision timed interpreted
# PowerShell work units, and a unit was mostly the interpreter itself - measured on a Ryzen 7
# 5700X, the same trial-division math runs ~120x faster compiled, so ~99% of the old "Integer"
# score was PowerShell dispatch overhead rather than CPU work. A benchmark whose score is measured
# in interpreter calls cannot rank CPUs (two CPUs with equal interpreter speed tie even when their
# real throughput differs by 40%) and its multi-core ratio measured runspace-pool contention, not
# core scaling. The kernels below are a few hundred nanoseconds of native code per unit, so the
# score tracks the CPU.
#
# Method (mirrors how Cinebench/Geekbench score): each pass is a series of short, individually
# timed blocks of fixed duration; the reported score is the MEDIAN of the blocks, which rejects the
# odd block disturbed by a Windows service or the UI thread. Threads are pinned (one logical CPU
# per worker, single-core pass pinned to CPU 0) and raised to high priority with Windows power
# throttling disabled for the duration of the run, so the numbers reflect the CPU rather than the
# scheduler.
#
# Units: Integer = Mops/s (one op = one iteration of the mixed ALU block), Float = Mflop/s (25
# counted FLOPs per iteration), Hash = MB/s of buffer mixed. Units differ per kernel - compare a
# kernel against itself across machines/runs, never Integer against Float.

$Script:CpuKernelsReady = $false
$Script:CpuKernelVersion = 1

# Kernels ship inside SettDash.Core.dll (Core\Lib\CpuKernels.cs), compiled by Build.ps1: no
# per-run Add-Type (which was also stuck on the C# 5 compiler the PowerShell host provides).
# The type name is unchanged, so every [SettCpuKernels] call below still works.
function Initialize-CpuKernels {
    if ($Script:CpuKernelsReady) { return $true }
    if (-not (Initialize-SettCore)) {
        Write-GuiLog ((T "CPU benchmark kernels could not be loaded: {0}") -f "SettDash.Core unavailable") "ERR"
        return $false
    }
    if (-not ([System.Management.Automation.PSTypeName]"SettCpuKernels").Type) {
        Write-GuiLog ((T "CPU benchmark kernels could not be loaded: {0}") -f "SettCpuKernels missing") "ERR"
        return $false
    }
    $Script:CpuKernelsReady = $true
    return $true
}

# Kernel catalogue (order matters - it is the run order and the UI order). Unit is the display unit
# and Divisor converts the raw C# units (ops / flops / bytes) into that unit.
$Script:CpuKernels = @(
    [PSCustomObject]@{ Kernel = 'Integer'; Label = 'Integer ALU + branch'; Unit = 'Mops/s'; Divisor = 1e6 }
    [PSCustomObject]@{ Kernel = 'Float';   Label = 'Float mul/add + sqrt'; Unit = 'Mflop/s'; Divisor = 1e6 }
    [PSCustomObject]@{ Kernel = 'Hash';    Label = 'Hash (cache + ALU)';  Unit = 'MB/s';    Divisor = 1MB }
)

# One telemetry reading (LibreHardwareMonitor), reduced to the figures that matter for a CPU
# benchmark. Returns $null when LHM is unavailable or reports no CPU sensor at all - the caller must
# treat that as "unknown", never as zero and never as another device's value.
function Get-CpuTelemetryReading {
    if (-not $Script:LHMAvailable) { return $null }
    $rows = @(Get-LHMSensorRows)
    if ($rows.Count -eq 0) { return $null }
    # HardwareType is "Cpu" for every CPU package; GPU hardware reports GpuAti/GpuNvidia/GpuIntel,
    # so an exact match here cannot pick up a GPU sensor by accident.
    $cpuRows = @($rows | Where-Object { $_.HardwareType -eq "Cpu" -and $null -ne $_.Value })
    if ($cpuRows.Count -eq 0) { return $null }

    $pick = {
        param([string]$Type, [string]$NamePattern)
        $hits = @($cpuRows | Where-Object { $_.SensorType -eq $Type -and $_.SensorName -match $NamePattern })
        if ($hits.Count -eq 0) { $hits = @($cpuRows | Where-Object { $_.SensorType -eq $Type }) }
        if ($hits.Count -eq 0) { return $null }
        return [double](($hits | Measure-Object -Property Value -Maximum).Maximum)
    }

    [PSCustomObject]@{
        Temperature = (& $pick "Temperature" "Package|Tctl|Core|CPU")
        Power       = (& $pick "Power" "Package|CPU")
        Clock       = (& $pick "Clock" "Cores|Core|Bus")
        Load        = (& $pick "Load" "CPU Total|Total")
    }
}

# Median of the per-block scores - the robust "steady state" number used as the benchmark score.
function Get-CpuMedian {
    param([double[]]$Values)
    if ($null -eq $Values) { return 0 }
    $sorted = @($Values | Sort-Object)
    if ($sorted.Count -eq 0) { return 0 }
    $mid = [int][math]::Floor($sorted.Count / 2)
    if (($sorted.Count % 2) -eq 1) { return [double]$sorted[$mid] }
    return ([double]$sorted[$mid - 1] + [double]$sorted[$mid]) / 2.0
}

# Builds one kernel profile from its per-block sample lists (already converted to display units).
function New-CpuKernelProfile {
    param($Kernel, [System.Collections.Generic.List[double]]$SingleSamples, [System.Collections.Generic.List[double]]$MultiSamples)
    $singleScore = [math]::Round((Get-CpuMedian -Values $SingleSamples.ToArray()))
    $multiScore = [math]::Round((Get-CpuMedian -Values $MultiSamples.ToArray()))
    $singleMin = if ($SingleSamples.Count -gt 0) { [math]::Round(($SingleSamples | Measure-Object -Minimum).Minimum) } else { 0 }
    $singleMax = if ($SingleSamples.Count -gt 0) { [math]::Round(($SingleSamples | Measure-Object -Maximum).Maximum) } else { 0 }
    $multiMin = if ($MultiSamples.Count -gt 0) { [math]::Round(($MultiSamples | Measure-Object -Minimum).Minimum) } else { 0 }
    $multiMax = if ($MultiSamples.Count -gt 0) { [math]::Round(($MultiSamples | Measure-Object -Maximum).Maximum) } else { 0 }
    [PSCustomObject]@{
        Kernel        = $Kernel.Kernel
        Label         = $Kernel.Label
        Unit          = $Kernel.Unit
        SingleScore   = $singleScore
        SingleMin     = $singleMin
        SingleMax     = $singleMax
        SingleSamples = $SingleSamples
        MultiScore    = $multiScore
        MultiMin      = $multiMin
        MultiMax      = $multiMax
        MultiSamples  = $MultiSamples
        # multi/single ratio - how well this kernel scales with cores. ~x11-x13 on an 8C/16T CPU,
        # well below the thread count when SMT, power limits or P/E-core scheduling get in the way.
        MtStRatio     = if ($singleScore -gt 0) { [math]::Round($multiScore / $singleScore, 2) } else { 0 }
    }
}

# Orchestrates the whole CPU benchmark. $DurationSeconds is the TOTAL budget (~30/60/120/180/240 s),
# split across the <6 passes (3 kernels x single/all-core); blocks are ~400 ms each and their count
# is derived from that budget, so the run never exceeds it by more than one block.
function Get-CpuBenchmarkResult {
    param([double]$DurationSeconds = 30, [scriptblock]$OnSingleSample = $null, [scriptblock]$OnMultiSample = $null, [scriptblock]$OnTelemetrySample = $null, [scriptblock]$CancelCheck = $null)

    if (-not (Initialize-CpuKernels)) {
        throw "CPU benchmark kernels are unavailable on this system (see the log for the compiler error)."
    }

    $cpus = [SettCpuKernels]::LogicalProcessors
    $kernels = $Script:CpuKernels
    $blockMs = 400
    $warmupMs = 120

    # Budget per pass minus the one-off warm-up, in blocks of $blockMs. Clamped so a very short
    # budget still produces 3 samples (enough for a median) and a long one (240 s -> ~99 blocks
    # per pass) does not run past the requested budget.
    $perPassSeconds = $DurationSeconds / ($kernels.Count * 2)
    $blocks = [int][math]::Floor((($perPassSeconds - ($warmupMs / 1000.0)) * 1000.0) / $blockMs)
    if ($blocks -lt 3) { $blocks = 3 }
    if ($blocks -gt 120) { $blocks = 120 }

    $totalSteps = $kernels.Count * 2 * ($blocks + 1)
    # A hashtable (not a plain counter variable) so the progress state survives the child scope of
    # each '&' invocation below.
    $progress = @{ Step = 0; Total = $totalSteps }
    # Always calls Set-GuiProgress - even with no status text - because that is what pumps the WPF
    # dispatcher inside this blocking loop. Without the pump the window never repaints and the Stop
    # click is only processed after the whole benchmark finishes (the old revision had exactly that
    # bug during its single-core passes).
    $advance = {
        param([string]$Status)
        $progress.Step++
        $pct = 5 + [math]::Min(90, [math]::Round(($progress.Step / [double]$progress.Total) * 90))
        Set-GuiProgress $pct $Status
    }

    $profiles = @()
    $cancelled = $false
    $started = [System.Diagnostics.Stopwatch]::StartNew()

    # Telemetry: peak CPU temperature/power/clock/load observed while the benchmark runs. Sampled
    # BETWEEN blocks (never inside one), so the sampler's own CPU cost cannot compete with the
    # measured kernel threads. Unavailable when LibreHardwareMonitor cannot be opened - the result
    # then reports Available = $false instead of inventing a number.
    $telemetry = [PSCustomObject]@{
        Available = $false
        Samples   = 0
        MaxTemp   = $null
        MaxPower  = $null
        MaxClock  = $null
        MaxLoad   = $null
    }
    # Hashtable, not a plain variable: the sampler below is invoked with '&', which runs in a child
    # scope, so a plain $lastTelemetryMs assignment inside it would be discarded on return and the
    # rate limit would silently never apply (that bug sampled once per block instead of once a second).
    $telemetryState = @{ LastMs = -1000.0 }
    try {
        if (-not $Script:LHMAvailable) { [void](Initialize-LibreHardwareMonitor) }
    } catch { }
    $sampleTelemetry = {
        $nowMs = $started.Elapsed.TotalMilliseconds
        if (($nowMs - $telemetryState.LastMs) -lt 1200.0) { return }
        $telemetryState.LastMs = $nowMs
        $reading = Get-CpuTelemetryReading
        if (-not $reading) { return }
        $telemetry.Available = $true
        $telemetry.Samples++
        if ($null -ne $reading.Temperature -and ($null -eq $telemetry.MaxTemp -or $reading.Temperature -gt $telemetry.MaxTemp)) { $telemetry.MaxTemp = [math]::Round($reading.Temperature, 1) }
        if ($null -ne $reading.Power -and ($null -eq $telemetry.MaxPower -or $reading.Power -gt $telemetry.MaxPower)) { $telemetry.MaxPower = [math]::Round($reading.Power, 1) }
        if ($null -ne $reading.Clock -and ($null -eq $telemetry.MaxClock -or $reading.Clock -gt $telemetry.MaxClock)) { $telemetry.MaxClock = [math]::Round($reading.Clock, 0) }
        if ($null -ne $reading.Load -and ($null -eq $telemetry.MaxLoad -or $reading.Load -gt $telemetry.MaxLoad)) { $telemetry.MaxLoad = [math]::Round($reading.Load, 1) }
        if ($OnTelemetrySample) { & $OnTelemetrySample $telemetry }
    }.GetNewClosure()

    try {
        [SettCpuKernels]::Prepare()
        [SettCpuKernels]::ResetCancel()
        & $sampleTelemetry

        foreach ($kernel in $kernels) {
            if ($CancelCheck -and (& $CancelCheck)) { $cancelled = $true; break }

            # Warm-up: JITs the kernel and faults in the Hash buffer before any block is scored.
            & $advance "$($kernel.Kernel) kernel: warm-up"
            [void][SettCpuKernels]::RunBlock($kernel.Kernel, $warmupMs, 1)
            & $sampleTelemetry

            $singleSamples = [System.Collections.Generic.List[double]]::new()
            $multiSamples = [System.Collections.Generic.List[double]]::new()

            # The status text is only passed on the first block of each pass; the remaining blocks
            # call $advance with $null so Set-GuiProgress still pumps the dispatcher (keeping Stop
            # responsive) without writing a log line per block.
            for ($b = 0; $b -lt $blocks; $b++) {
                if ($CancelCheck -and (& $CancelCheck)) { $cancelled = $true; break }
                $label = if ($b -eq 0) { "$($kernel.Kernel) single-core ($blocks blocks, 1 thread)" } else { $null }
                & $advance $label
                $run = [SettCpuKernels]::RunBlock($kernel.Kernel, $blockMs, 1)
                if ($run.Seconds -gt 0) {
                    $value = [math]::Round(($run.Units / $run.Seconds) / $kernel.Divisor)
                    $singleSamples.Add($value) | Out-Null
                    if ($OnSingleSample) { & $OnSingleSample $kernel.Kernel $value }
                }
                & $sampleTelemetry
            }

            for ($b = 0; $b -lt $blocks; $b++) {
                if ($CancelCheck -and (& $CancelCheck)) { $cancelled = $true; break }
                $label = if ($b -eq 0) { "$($kernel.Kernel) all-core ($blocks blocks, $cpus threads)" } else { $null }
                & $advance $label
                $run = [SettCpuKernels]::RunBlock($kernel.Kernel, $blockMs, $cpus)
                if ($run.Seconds -gt 0) {
                    $value = [math]::Round(($run.Units / $run.Seconds) / $kernel.Divisor)
                    $multiSamples.Add($value) | Out-Null
                    if ($OnMultiSample) { & $OnMultiSample $kernel.Kernel $value }
                }
                & $sampleTelemetry
            }

            $profiles += New-CpuKernelProfile -Kernel $kernel -SingleSamples $singleSamples -MultiSamples $multiSamples
            if ($cancelled) { break }
        }
    } finally {
        [SettCpuKernels]::Restore()
    }

    if ($CancelCheck -and (& $CancelCheck)) { $cancelled = $true }
    $started.Stop()

    $result = @{
        Version         = $Script:CpuKernelVersion
        Threads         = $cpus
        Cancelled       = $cancelled
        DurationSeconds = $DurationSeconds
        ElapsedSeconds  = [math]::Round($started.Elapsed.TotalSeconds, 1)
        Blocks          = $blocks
        Telemetry       = $telemetry
        Integer         = $null
        Float           = $null
        Hash            = $null
    }
    foreach ($p in $profiles) { $result.($p.Kernel) = $p }

    Set-GuiProgress 100 $(if ($cancelled) { "CPU benchmark stopped." } else { "CPU benchmark complete." })
    return $result
}
