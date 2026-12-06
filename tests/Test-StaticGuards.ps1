# Test-StaticGuards.ps1
# Static checks for the three bug classes that reached the user in v3.2.31/v3.2.32 and could not be
# caught by a syntax check. Each guard encodes a rule that the fixes follow; breaking the rule in a
# new page or action fails this test before anything is compiled.
#
#   1. $null.Count      - a collection-returning function that yields nothing returns $null, and
#                         $null.Count throws under Set-StrictMode -Version Latest.
#   2. .CimClass        - scheduled-task triggers/actions do not all expose CimClass, and reading it
#                         inside a nested pipeline overflowed the stack in the compiled host.
#   3. @( ... | ConvertFrom-Json ) - ConvertFrom-Json emits a top-level JSON array as ONE object, so
#                         wrapping the pipeline in @() yields a single-element array of arrays
#                         (silently dropping every record read from that file).
#
# It reads the repository sources only: nothing is built, executed, or modified.

[CmdletBinding()]
param(
    [string]$RepoRoot
)

$ErrorActionPreference = "Stop"
if (-not $RepoRoot) { $RepoRoot = Split-Path $PSScriptRoot -Parent }
$RepoRoot = (Resolve-Path $RepoRoot).Path
. (Join-Path $PSScriptRoot "Common.ps1")

$sourceFiles = @(
    Get-ChildItem -Path $RepoRoot -Recurse -Include *.ps1 -File |
        Where-Object {
            $_.Name -notmatch '^SETTDash' -and
            $_.FullName -notmatch '\\tests\\' -and
            $_.FullName -notmatch '\\\.git\\'
        }
)
Assert-True ($sourceFiles.Count -gt 50) "Source tree was found" "$($sourceFiles.Count) .ps1 files under $RepoRoot"

# ---------------------------------------------------------------------------------------------
# 0. Every source file is part of the build
# ---------------------------------------------------------------------------------------------
# Build.ps1 concatenates an explicit list. A file that exists but is not listed is silently left
# out of SETTDash.ps1 (how Localization.ps1 shipped without the T() it defines), and the tests
# that load the build order never see it.

Write-Section "Test-StaticGuards: build input"

$buildText = Get-Content -Path (Join-Path $RepoRoot "Build.ps1") -Raw -Encoding UTF8
$buildParts = @([regex]::Matches($buildText, '"(?:Core|Main|Sidebar)\\[^"]+\.(?:ps1|xaml)"') | ForEach-Object { $_.Value.Trim('"') })
$xamlFiles = @(Get-ChildItem -Path $RepoRoot -Recurse -Include *.xaml -File | Where-Object { $_.FullName -notmatch '\\tests\\' })
$missingFromBuild = @(@($sourceFiles) + $xamlFiles |
    ForEach-Object { $_.FullName.Substring($RepoRoot.Length + 1) } |
    Where-Object { $_ -match '^(Core|Main|Sidebar)\\' -and $buildParts -notcontains $_ })
Assert-Equal 0 $missingFromBuild.Count "Every source file is part of the build"
foreach ($m in $missingFromBuild) { Write-Host "         $m" -ForegroundColor DarkYellow }

# ---------------------------------------------------------------------------------------------
# 1. Collection-returning functions must be wrapped in @() before .Count / .Length / [0]
# ---------------------------------------------------------------------------------------------

Write-Section "Test-StaticGuards: $null.Count"

# A function counts as collection-returning when its body builds an array ($x = @() ... +=) or
# returns an array literal. Detected from the AST, so new helper functions are covered automatically.
$collectionFunctions = New-Object System.Collections.Generic.HashSet[string]
foreach ($file in $sourceFiles) {
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
    foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        $body = $fn.Body.Extent.Text
        if ($body -match 'return\s+@\(' -or
            ($body -match '=\s*@\(\)' -and $body -match '\+=') -or
            ($body -match '=\s*\@\(\)' -and $body -match 'return\s+\$')) {
            [void]$collectionFunctions.Add($fn.Name)
        }
    }
}
Assert-True ($collectionFunctions.Count -gt 20) "Collection-returning functions detected" "$($collectionFunctions.Count) functions"

$countViolations = @()
foreach ($file in $sourceFiles) {
    $lines = @(Get-Content -Path $file.FullName -Encoding UTF8)

    # Variables assigned from a collection-returning function WITHOUT @() on the same line.
    $unwrapped = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\$([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$') {
            $varName = $Matches[1]
            $rhs = $Matches[2]
            if ($rhs -match '@\(') { continue }
            if ($rhs -notmatch '^\(?([A-Za-z][A-Za-z0-9-]*)') { continue }
            if (-not $collectionFunctions.Contains($Matches[1])) { continue }
            $unwrapped += [pscustomobject]@{ Var = $varName; Line = ($i + 1) }
        }
    }

    foreach ($u in $unwrapped) {
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if ($line.TrimStart().StartsWith('#')) { continue }
            $risky = $line -match "\`$$($u.Var)\.(Count|Length)\b" -or $line -match "\`$$($u.Var)\[0\]"
            if ($risky) {
                $countViolations += "{0}:{1}: `$$($u.Var)` = ... (line {2}) is used as `$$($u.Var).Count/index at line {3}" -f `
                    $file.Name, $u.Line, $u.Line, ($i + 1)
                break
            }
        }
    }
}
Assert-Equal 0 $countViolations.Count "No unwrapped collection result is used with .Count/.Length/[0]"
foreach ($v in $countViolations) { Write-Host "         $v" -ForegroundColor DarkYellow }

# ---------------------------------------------------------------------------------------------
# 2. .CimClass must be read through Get-SafeProp
# ---------------------------------------------------------------------------------------------

Write-Section "Test-StaticGuards: .CimClass"

$cimViolations = @()
foreach ($file in $sourceFiles) {
    $lineNo = 0
    foreach ($line in (Get-Content -Path $file.FullName -Encoding UTF8)) {
        $lineNo++
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line -notmatch '\.CimClass') { continue }
        # Allowed only as Get-SafeProp <object> 'CimClass'
        if ($line -match "Get-SafeProp\s+\S+\s+'CimClass'") { continue }
        $cimViolations += "{0}:{1}: {2}" -f $file.Name, $lineNo, $line.Trim()
    }
}
Assert-Equal 0 $cimViolations.Count "CimClass is only read via Get-SafeProp (never as a direct member)"
foreach ($v in $cimViolations) { Write-Host "         $v" -ForegroundColor DarkYellow }

# ---------------------------------------------------------------------------------------------
# 3. @( ... | ConvertFrom-Json ) wraps the array, it does not flatten it
# ---------------------------------------------------------------------------------------------

Write-Section "Test-StaticGuards: ConvertFrom-Json unwrapping"

$jsonViolations = @()
foreach ($file in $sourceFiles) {
    $lineNo = 0
    foreach ($line in (Get-Content -Path $file.FullName -Encoding UTF8)) {
        $lineNo++
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line -match '@\([^)]*ConvertFrom-Json') {
            $jsonViolations += "{0}:{1}: {2}" -f $file.Name, $lineNo, $line.Trim()
        }
    }
}
Assert-Equal 0 $jsonViolations.Count "ConvertFrom-Json output is assigned before being wrapped in @()"
foreach ($v in $jsonViolations) { Write-Host "         $v" -ForegroundColor DarkYellow }

# ---------------------------------------------------------------------------------------------
# 4. Runtime files must never live under %TEMP%
# ---------------------------------------------------------------------------------------------

Write-Section "Test-StaticGuards: runtime paths"

$tempViolations = @()
foreach ($file in $sourceFiles) {
    $lineNo = 0
    foreach ($line in (Get-Content -Path $file.FullName -Encoding UTF8)) {
        $lineNo++
        if ($line.TrimStart().StartsWith('#')) { continue }
        # $Script:TempDir holds the embedded font and other files that must survive Full Cleanup.
        if ($line -match '\$Script:TempDir\s*=' -and $line -match '\$env:TEMP\b|\[System\.IO\.Path\]::GetTempPath') {
            $tempViolations += "{0}:{1}: {2}" -f $file.Name, $lineNo, $line.Trim()
        }
    }
}
Assert-Equal 0 $tempViolations.Count "`$Script:TempDir is not created under %TEMP%"
foreach ($v in $tempViolations) { Write-Host "         $v" -ForegroundColor DarkYellow }

Write-Section "Test-StaticGuards: benchmark telemetry"

# The CPU and GPU benchmarks report the silicon temperature (and power/clock/load) captured while
# they ran. These assertions keep that wiring intact:
#   - both benchmark cores expose a telemetry reader and put a Telemetry object on the result;
#   - the GPU reader matches its hardware through the "Gpu*" hardware type (LibreHardwareMonitor
#     reports GpuAti/GpuNvidia/GpuIntel, never a literal "Gpu"), so it can never silently report the
#     CPU temperature as the GPU temperature;
#   - both benchmark pages render a temperature tile and the export page emits the rows.
$benchDir = Join-Path $RepoRoot "Core\Actions\Benchmark"
$cpuBenchText = Get-Content -Path (Join-Path $benchDir "CpuBenchmark.ps1") -Raw -Encoding UTF8
$gpuBenchText = Get-Content -Path (Join-Path $benchDir "GpuBenchmark.ps1") -Raw -Encoding UTF8
$cpuPageText = Get-Content -Path (Join-Path $RepoRoot "Sidebar\Pages\BenchCpu.ps1") -Raw -Encoding UTF8
$gpuPageText = Get-Content -Path (Join-Path $RepoRoot "Sidebar\Pages\BenchGpu.ps1") -Raw -Encoding UTF8
$exportPageText = Get-Content -Path (Join-Path $RepoRoot "Sidebar\Pages\BenchExport.ps1") -Raw -Encoding UTF8

Assert-True ($cpuBenchText -match 'function Get-CpuTelemetryReading') "CPU benchmark exposes Get-CpuTelemetryReading"
Assert-True ($cpuBenchText -match 'Telemetry\s*=\s*\$telemetry') "CPU benchmark result carries a Telemetry object"
Assert-True ($cpuBenchText -match 'HardwareType -eq "Cpu"') "CPU telemetry only reads Cpu hardware"
Assert-True ($gpuBenchText -match 'function Get-GpuTelemetryReading') "GPU benchmark exposes Get-GpuTelemetryReading"
Assert-True ($gpuBenchText -match 'Telemetry\s*=\s*\$telemetry') "GPU benchmark result carries a Telemetry object"
Assert-True ($gpuBenchText -match 'HardwareType -like "Gpu\*"') "GPU telemetry matches GpuAti/GpuNvidia/GpuIntel (not a literal 'Gpu')"
Assert-True ($gpuBenchText -notmatch '\$gpuRows\s*=\s*@\(\$rows\s*\|\s*Where-Object\s*\{\s*\$null -ne \$_.Value') "GPU telemetry does not fall back to non-GPU sensors"
# The samplers are invoked with '&' (child scope), so the rate-limit timestamp must live in a
# hashtable; a plain variable assignment inside the scriptblock is discarded and the throttle
# never applies (it sampled once per block instead of once per second).
Assert-True ($cpuBenchText -notmatch '\$lastTelemetryMs\s*=') "CPU telemetry rate limit uses hashtable state, not a closure-scoped variable"
Assert-True ($gpuBenchText -notmatch '\$lastTelemetryMs\s*=') "GPU telemetry rate limit uses hashtable state, not a closure-scoped variable"
Assert-True ($cpuPageText -match 'Max CPU Temp') "CPU page shows a CPU temperature tile"
Assert-True ($gpuPageText -match 'Max GPU Temp') "GPU page shows a GPU temperature tile"
Assert-True ($exportPageText -match 'Max CPU Temp') "Export page reports the CPU temperature"
Assert-True ($exportPageText -match 'Max GPU Temp') "Export page reports the GPU temperature"

Write-Section "Test-StaticGuards: unattended update check"

# The smoke suite runs the compiled app with nobody at the keyboard. If GitHub has a release newer
# than the local build, the startup update prompt is a blocking modal and the sweep hangs until the
# timeout - so the switch must exist in the app and be set by the test.
$updateText = Get-Content -Path (Join-Path $RepoRoot "Core\Helpers\UpdateChecker.ps1") -Raw -Encoding UTF8
$smokeText = Get-Content -Path (Join-Path $RepoRoot "tests\Test-Smoke.ps1") -Raw -Encoding UTF8
Assert-True ($updateText -match '\$env:SETTDASH_NO_UPDATE_CHECK') "Update checker honours SETTDASH_NO_UPDATE_CHECK"
Assert-True ($smokeText -match '\$env:SETTDASH_NO_UPDATE_CHECK\s*=\s*"1"') "Smoke run disables the blocking update check"

Write-Section "Test-StaticGuards: FirstChanceException"

$firstChanceViolations = @()
foreach ($file in $sourceFiles) {
    $lineNo = 0
    foreach ($line in (Get-Content -Path $file.FullName -Encoding UTF8)) {
        $lineNo++
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line -match 'add_FirstChanceException') {
            $firstChanceViolations += "{0}:{1}: {2}" -f $file.Name, $lineNo, $line.Trim()
        }
    }
}
# .NET raises a first-chance exception for every failed assembly probe, and in the ps2exe host each
# one re-enters the PowerShell handler synchronously until the stack dies. It crashed the app on
# "Your PC > Disks" (non-admin) and cannot be made safe from script code.
Assert-Equal 0 $firstChanceViolations.Count "No FirstChanceException hook (stack-overflow source in the compiled host)"
foreach ($v in $firstChanceViolations) { Write-Host "         $v" -ForegroundColor DarkYellow }

# ---------------------------------------------------------------------------------------------
# 5. GUI work must stay on the dispatcher: no bare .Show()/.Close() from a background runspace
# ---------------------------------------------------------------------------------------------

Write-Section "Test-StaticGuards: sidebar wiring"

$sidebar = Join-Path $RepoRoot "Sidebar\Sidebar.ps1"
$sidebarText = Get-Content -Path $sidebar -Raw -Encoding UTF8
Assert-True ($sidebarText -match '\$navHandlers\s*=\s*@\{') "Sidebar still exposes `$navHandlers"
$navKeys = [regex]::Matches($sidebarText, '(?m)^\s*"(nav[A-Za-z0-9_]+)"\s*=')
Assert-True ($navKeys.Count -ge 20) "Sidebar wires at least 20 navigation handlers" "$($navKeys.Count) found"
$duplicateNav = @($navKeys | ForEach-Object { $_.Groups[1].Value } | Group-Object | Where-Object { $_.Count -gt 1 })
Assert-Equal 0 $duplicateNav.Count "No navigation key is wired twice"

Write-Section "Test-StaticGuards: sidebar search"

# The search box must be the FIRST thing in the sidebar list (before the QUICK header), and the
# filter must hide non-matching items while showing only the section they live in.
$layoutText = Get-Content -Path (Join-Path $RepoRoot "Main\Layout.xaml") -Raw -Encoding UTF8
$layoutXml = $null
try { $layoutXml = [xml]$layoutText } catch { }
Assert-True ($null -ne $layoutXml) "Main\Layout.xaml is well-formed XML"
Assert-True ($layoutText -match 'x:Name="txtAppVersion"') "Sidebar header exposes the version label filled from `$Script:AppVersion"
Assert-True ($layoutText -match 'x:Name="txtNavSearch"') "Sidebar exposes the global search box"
Assert-True ($layoutText.IndexOf('x:Name="txtNavSearch"') -lt $layoutText.IndexOf('x:Name="hdrQuick"')) "The search box comes before the first sidebar section"
Assert-True ($sidebarText -match 'function Update-SidebarSearch') "Sidebar implements the search filter"
Assert-True ($sidebarText -match 'Update-SidebarSearch -Query') "The search box is wired to the filter"
Assert-True ($sidebarText -match 'SidebarSectionState') "The filter restores section state when cleared"
Assert-True ($sidebarText -match '\.Visibility = if \(\$match\) \{ ''Visible'' \}') "The filter hides non-matching nav items"

Write-Section "Test-StaticGuards: background job translations"

# The worker runspace has no app functions. T() has no verb-noun name, so the dependency scanner
# cannot discover it and a job that logs translated text dies with "The term 'T' is not recognized".
$bgText = Get-Content -Path (Join-Path $RepoRoot "Core\Helpers\BackgroundJob.ps1") -Raw -Encoding UTF8
Assert-True ($bgText -match 'Get-GuiFunctionBundle -Names \(\$Functions \+ ''T''\)') "Background jobs bundle the translation helper T"

Write-Section "Test-StaticGuards: localization keys"

# T() takes the English source text, never an invented KEY_NAME: a pseudo key only exists in the
# PT-BR dictionary, so the English UI shows the raw token (how OPTIMIZE_ALL_BTN reached a button).
$pseudoKeyViolations = @()
foreach ($file in $sourceFiles) {
    $lineNo = 0
    foreach ($line in (Get-Content -Path $file.FullName -Encoding UTF8)) {
        $lineNo++
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line -match 'T\s+"[A-Z0-9]+_[A-Z0-9_]+"') {
            $pseudoKeyViolations += "{0}:{1}: {2}" -f $file.Name, $lineNo, $line.Trim()
        }
    }
}
Assert-Equal 0 $pseudoKeyViolations.Count "T() is called with English text, never an invented KEY_NAME"
foreach ($v in $pseudoKeyViolations) { Write-Host "         $v" -ForegroundColor DarkYellow }

# The version lives only in $Script:AppVersion (Main\Window.ps1, injected by Build.ps1). A version
# baked into a T() key only matches its PT-BR entry while both are rewritten by the same replace.
$versionKeyViolations = @()
foreach ($file in $sourceFiles) {
    $lineNo = 0
    foreach ($line in (Get-Content -Path $file.FullName -Encoding UTF8)) {
        $lineNo++
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line -match 'T\s+"[^"]*v[0-9]+\.[0-9]+\.[0-9]+') {
            $versionKeyViolations += "{0}:{1}: {2}" -f $file.Name, $lineNo, $line.Trim()
        }
    }
}
Assert-Equal 0 $versionKeyViolations.Count "T() keys never contain a hard-coded version"
foreach ($v in $versionKeyViolations) { Write-Host "         $v" -ForegroundColor DarkYellow }

# Report only (never fails): T() falls back to English for a missing PT-BR key, so untranslated
# strings are a coverage gap, not a bug. Keys are read from the dictionary's AST.
$locAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot "Core\Helpers\Localization.ps1"), [ref]$null, [ref]$null)
$ptTable = $locAst.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$Script:PT_BR' }, $true)
$ptKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
if ($ptTable) {
    $hashAst = $ptTable.Right.Find({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)
    foreach ($pair in $hashAst.KeyValuePairs) { [void]$ptKeys.Add([string]$pair.Item1.Value) }
}
$untranslated = New-Object 'System.Collections.Generic.SortedSet[string]'
foreach ($file in $sourceFiles) {
    $text = [System.IO.File]::ReadAllText($file.FullName)
    foreach ($m in [regex]::Matches($text, "(?<![\w-])T\s+(?:`"([^`"`$]+)`"|'([^']+)')")) {
        $key = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        if (-not $ptKeys.Contains($key)) { [void]$untranslated.Add($key) }
    }
}
Write-Host ("         localization: {0} PT-BR keys, {1} T() literals without a translation (report only)" -f $ptKeys.Count, $untranslated.Count) -ForegroundColor DarkGray
foreach ($k in @($untranslated | Select-Object -First 15)) { Write-Host "           - $k" -ForegroundColor DarkGray }

Write-Section "Test-StaticGuards: Your PC page exports"

# Every hardware page must offer the same HTML/PDF report as "Your PC > System", fed with the
# rows it shows on screen. The page builds the dictionary before calling Add-GuiPageTitle.
foreach ($page in @('YourPCGpu', 'YourPCCpu', 'YourPCDisks', 'YourPCEnergy', 'YourPCSensors')) {
    $pageText = Get-Content -Path (Join-Path $RepoRoot "Sidebar\Pages\$page.ps1") -Raw -Encoding UTF8
    Assert-True ($pageText -match 'Add-GuiPageTitle .* -ExportCategories \$exportCategories') "$page exports its on-screen rows"
    Assert-True ($pageText -match 'Add-GuiExportCategory \$exportCategories') "$page feeds at least one export section"
}
Assert-True ((Get-Content -Path (Join-Path $RepoRoot "Core\Helpers\Cards.ps1") -Raw -Encoding UTF8) -match 'function New-GuiExportReportButton') "Export button is shared by every info page"

Write-Section "Test-StaticGuards: embedded third-party files"

# Every blob under Core\Embed (except SettDash.Core.dll, regenerated by Build.ps1) is pinned in
# Core\Embed\manifest.json by the SHA-256 of its decompressed bytes. Replacing a tool means updating
# its manifest entry in the same commit, so an unreviewed binary swap fails here.
$manifestPath = Join-Path $RepoRoot "Core\Embed\manifest.json"
Assert-True (Test-Path -LiteralPath $manifestPath) "Core\Embed\manifest.json exists"
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$manifestFiles = @($manifest.files)
$embeddedSeen = @()
$embedMismatches = @()
foreach ($blobFile in @(Get-ChildItem -Path (Join-Path $RepoRoot "Core\Embed") -Recurse -Filter *.ps1 -File)) {
    $blobText = [System.IO.File]::ReadAllText($blobFile.FullName)
    foreach ($m in [regex]::Matches($blobText, "(?s)\`$Script:Embedded\w+\['([^']+)'\]\s*=\s*@'\r?\n(.*?)\r?\n'@")) {
        $blobName = $m.Groups[1].Value
        if ($blobName -eq 'SettDash.Core.dll') { continue }
        $embeddedSeen += $blobName
        $entry = @($manifestFiles | Where-Object { $_.name -eq $blobName }) | Select-Object -First 1
        if (-not $entry) { $embedMismatches += "$blobName : not listed in manifest.json"; continue }
        $raw = [Convert]::FromBase64String(($m.Groups[2].Value -replace '\s', ''))
        $inStream = New-Object System.IO.MemoryStream(,$raw)
        $gzip = New-Object System.IO.Compression.GZipStream($inStream, [System.IO.Compression.CompressionMode]::Decompress)
        $outStream = New-Object System.IO.MemoryStream
        try { $gzip.CopyTo($outStream); $blobBytes = $outStream.ToArray() } finally { $gzip.Dispose(); $inStream.Dispose(); $outStream.Dispose() }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { $blobHash = ([BitConverter]::ToString($sha.ComputeHash($blobBytes)) -replace '-', '').ToLower() } finally { $sha.Dispose() }
        if ($blobHash -ne $entry.sha256) { $embedMismatches += "$blobName : sha256 $blobHash, manifest $($entry.sha256)" }
    }
}
foreach ($entry in $manifestFiles) {
    if ($embeddedSeen -notcontains $entry.name) { $embedMismatches += "$($entry.name) : listed in manifest.json but not embedded" }
}
Assert-True ($embeddedSeen.Count -gt 0) "Embedded blobs were found" "$($embeddedSeen.Count) blobs"
Assert-Equal 0 $embedMismatches.Count "Every embedded file matches its manifest.json SHA-256"
foreach ($v in $embedMismatches) { Write-Host "         $v" -ForegroundColor DarkYellow }

Complete-Tests "Test-StaticGuards"
