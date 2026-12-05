# Test-Settings.ps1
# Covers the logic that had no tests: the update-version decision and the Settings preferences
# (auto-start, minimize to tray, default startup page, auto update check).
#
# Nothing here touches the real profile: %APPDATA% is redirected to a scratch folder, and the
# registry cmdlets are shadowed by in-memory stubs so no Run key is ever written.

[CmdletBinding()]
param(
    [string]$RepoRoot
)

$ErrorActionPreference = "Continue"
if (-not $RepoRoot) { $RepoRoot = Split-Path $PSScriptRoot -Parent }
$RepoRoot = (Resolve-Path $RepoRoot).Path
. (Join-Path $PSScriptRoot "Common.ps1")

Set-StrictMode -Version Latest

$script:LogLines = New-Object System.Collections.ArrayList
function Write-GuiLog { param([string]$Message, [string]$Type = "INFO") [void]$script:LogLines.Add("$Type $Message") }
function Set-GuiProgress { param([double]$Value, [string]$Status) }

# Registry stubs: the app reads/writes HKCU:\...\Run, which must not happen during a test.
$script:RegStore = @{}
function Get-ItemProperty {
    param($Path, $Name, $ErrorAction)
    if ($Name -and $script:RegStore.ContainsKey($Name)) {
        $obj = New-Object System.Management.Automation.PSObject
        $obj | Add-Member -NotePropertyName $Name -NotePropertyValue $script:RegStore[$Name]
        return $obj
    }
    return $null
}
function Set-ItemProperty {
    param($Path, $Name, $Value, $Type, [switch]$Force, $ErrorAction)
    $script:RegStore[$Name] = $Value
}
function Remove-ItemProperty {
    param($Path, $Name, $ErrorAction)
    [void]$script:RegStore.Remove($Name)
}

$script:ScratchDir = Join-Path ([System.IO.Path]::GetTempPath()) ("settdash-settings-" + [guid]::NewGuid().ToString("N"))
New-Item -Path $script:ScratchDir -ItemType Directory -Force | Out-Null
$script:OldAppData = $env:APPDATA

try {
    $env:APPDATA = Join-Path $script:ScratchDir "AppData"
    New-Item -Path $env:APPDATA -ItemType Directory -Force | Out-Null

    . (Join-Path $RepoRoot "Core\Helpers\Theme.ps1")
    . (Join-Path $RepoRoot "Core\Helpers\Localization.ps1")
    . (Join-Path $RepoRoot "Core\Actions\Settings\AppBehavior.ps1")
    . (Join-Path $RepoRoot "Core\Helpers\UpdateChecker.ps1")
    . (Join-Path $RepoRoot "Core\Actions\Clean\RegistryCleanerScan.ps1")
    $Script:CurrentLanguage = "EN"
    $Script:AppVersion = "4.0.7"

    Write-Section "Test-Settings: update availability"

    Assert-Equal "4.0.8" (Get-UpdateAvailability -CurrentVersion "4.0.7" -LatestTag "v4.0.8") "A newer tag is offered"
    Assert-Equal "4.0.8" (Get-UpdateAvailability -CurrentVersion "4.0.7" -LatestTag "4.0.8") "The leading 'v' is optional"
    Assert-Equal "4.0.10" (Get-UpdateAvailability -CurrentVersion "4.0.7" -LatestTag "v4.0.10") "Versions compare numerically, not as text"
    Assert-True ($null -eq (Get-UpdateAvailability -CurrentVersion "4.0.7" -LatestTag "v4.0.7")) "The same version is not an update"
    Assert-True ($null -eq (Get-UpdateAvailability -CurrentVersion "4.0.7" -LatestTag "v4.0.6")) "An older tag is not an update"
    Assert-True ($null -eq (Get-UpdateAvailability -CurrentVersion "not-a-version" -LatestTag "v4.0.8")) "An unparsable current version is ignored"
    Assert-True ($null -eq (Get-UpdateAvailability -CurrentVersion "4.0.7" -LatestTag "banana")) "An unparsable tag is ignored"
    Assert-True ($null -eq (Get-UpdateAvailability -CurrentVersion "" -LatestTag "")) "Empty versions are ignored"

    Write-Section "Test-Settings: update integrity"

    $hex = "ab" * 32
    Assert-Equal $hex (Get-UpdateExpectedHash "sha256:$($hex.ToUpper())") "GitHub's sha256:<HEX> digest is normalized to lowercase hex"
    Assert-Equal $hex (Get-UpdateExpectedHash $hex) "A bare 64-hex digest is accepted"
    Assert-Equal "" (Get-UpdateExpectedHash "") "A missing digest yields no hash"
    Assert-Equal "" (Get-UpdateExpectedHash "sha256:abc") "A truncated digest yields no hash"
    Assert-Equal "" (Get-UpdateExpectedHash "md5:$hex") "A digest of another algorithm yields no hash"

    # Profile folders with an apostrophe (C:\Users\O'Neil) used to break the hidden helper's syntax.
    foreach ($user in @("plain", "O'Neil", "D$([char]0x2019)Arc", "a [b] `$c")) {
        $helper = Get-SelfUpdateHelperScript -NewExe "C:\Users\$user\AppData\Local\SETTDash\runtime\SETTDash_v9.9.9.exe" `
            -CurrentExe "C:\Users\$user\Desktop\SETTDash.exe" -LogPath "C:\Users\$user\AppData\Local\SETTDash\Backups\updater.log" `
            -ParentPid 1234 -ExpectedHash $hex
        $tokens = $null; $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($helper, [ref]$tokens, [ref]$parseErrors)
        Assert-Equal 0 @($parseErrors).Count "Self-update helper parses for profile '$user'"
        $literals = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value })
        Assert-True ($literals -contains "C:\Users\$user\Desktop\SETTDash.exe") "Self-update helper keeps the exact exe path for profile '$user'"
    }
    $threw = $false
    try { [void](Get-SelfUpdateHelperScript -NewExe "a" -CurrentExe "b" -LogPath "C:\x\l.log" -ParentPid 1 -ExpectedHash "") } catch { $threw = $true }
    Assert-True $threw "The self-update helper refuses to be built without a digest"

    function Show-UpdateConfirmDialog { param($CurrentVersion, $NewVersion) $script:DialogShown = $true; return $false }
    function Invoke-SelfUpdate { $script:SelfUpdateCalled = $true }
    $release = { param($digest) [pscustomobject]@{ tag_name = "v4.0.8"; html_url = "https://github.com/otaviozanon/SETTDash/releases/tag/v4.0.8"
        assets = @([pscustomobject]@{ name = "SETTDash.exe"; size = 10; browser_download_url = "https://example.invalid/SETTDash.exe"; digest = $digest }) } }

    $script:DialogShown = $false; $script:SelfUpdateCalled = $false
    Assert-Equal "nodigest" (Complete-UpdateCheck -Result ([pscustomobject]@{ Release = (& $release ""); Error = "" })) "A release without a digest is refused"
    Assert-True (-not $script:DialogShown -and -not $script:SelfUpdateCalled) "A release without a digest never reaches the dialog or the installer"
    Assert-Equal "postponed" (Complete-UpdateCheck -Result ([pscustomobject]@{ Release = (& $release "sha256:$hex"); Error = "" })) "A release with a digest asks the user"
    Assert-True ($script:DialogShown -and -not $script:SelfUpdateCalled) "Declining the dialog does not install"
    Assert-Equal "current" (Complete-UpdateCheck -Result ([pscustomobject]@{ Release = [pscustomobject]@{ tag_name = "v4.0.7"; assets = @() }; Error = "" })) "The same version is reported as current"
    Assert-Equal "noasset" (Complete-UpdateCheck -Result ([pscustomobject]@{ Release = [pscustomobject]@{ tag_name = "v4.0.8"; assets = @() }; Error = "" })) "A release without an exe is reported"
    Assert-Equal "failed" (Complete-UpdateCheck -Result ([pscustomobject]@{ Release = $null; Error = "timeout" })) "A network error is reported, not thrown"
    Assert-Equal "failed" (Complete-UpdateCheck -Result $null) "An empty job result is reported, not thrown"

    $env:SETTDASH_NO_UPDATE_CHECK = "1"
    $script:LogLines.Clear()
    Assert-NoThrow { Invoke-CheckForUpdates } "The unattended switch skips the check without throwing"
    Assert-Equal 0 $script:LogLines.Count "The unattended switch logs nothing"
    Remove-Item Env:\SETTDASH_NO_UPDATE_CHECK -ErrorAction SilentlyContinue

    Write-Section "Test-Settings: preferences"

    Assert-True (Get-GuiAutoUpdateCheckPref) "Auto update check defaults to on"
    Save-GuiAutoUpdateCheckPref $false
    Assert-True (-not (Get-GuiAutoUpdateCheckPref)) "Auto update check can be disabled"
    Save-GuiAutoUpdateCheckPref $true
    Assert-True (Get-GuiAutoUpdateCheckPref) "Auto update check can be enabled again"

    Assert-True (-not (Get-GuiMinimizeToTrayPref)) "Minimize to tray defaults to off"
    Save-GuiMinimizeToTrayPref $true
    Assert-True (Get-GuiMinimizeToTrayPref) "Minimize to tray can be enabled"
    Save-GuiMinimizeToTrayPref $false
    Assert-True (-not (Get-GuiMinimizeToTrayPref)) "Minimize to tray can be disabled again"

    Assert-Equal "navHome" (Get-GuiDefaultStartupPagePref) "Default startup page falls back to Home"
    Save-GuiDefaultStartupPagePref "navStartup"
    Assert-Equal "navStartup" (Get-GuiDefaultStartupPagePref) "A valid startup page is restored"
    Save-GuiDefaultStartupPagePref "navNotAPage"
    Assert-Equal "navHome" (Get-GuiDefaultStartupPagePref) "An unknown startup page falls back to Home"

    # Saving one preference must not drop the others.
    Save-GuiSettingValue -Key "Theme" -Value "TerminalRetro"
    Save-GuiAutoUpdateCheckPref $false
    $data = Get-GuiSettingsData
    Assert-Equal "TerminalRetro" $data["Theme"] "Saving a preference keeps the other keys"
    Assert-True (-not [bool]$data["AutoUpdateCheck"]) "The new preference landed in settings.json"

    Write-Section "Test-Settings: auto-start"

    Assert-True (-not (Test-GuiAutoStartEnabled)) "Auto-start is off when the Run value is absent"
    $target = Get-GuiAutoStartTarget
    Assert-True ([bool]$target) "The auto-start target is the running process" "$target"

    Invoke-AutoStartApply
    Assert-True (Test-GuiAutoStartEnabled) "Enable auto-start writes the Run value"
    Assert-Equal ('"' + $target + '"') $script:RegStore["SETTDash"] "The Run value points at the quoted executable"

    Invoke-AutoStartRevert
    Assert-True (-not (Test-GuiAutoStartEnabled)) "Disable auto-start removes the Run value"
    Assert-Equal 0 $script:RegStore.Count "Disable auto-start leaves no value behind"

    Write-Section "Test-Settings: LibreHardwareMonitor driver location"

    # Dot-source as UTF-8: the repo files carry no BOM, and Windows PowerShell 5.1 would read the
    # degree sign in this file as ANSI and fail to parse it.
    $embeddedLib = Join-Path $RepoRoot "Core\Embed\Libraries\EmbeddedLibrariesCore.ps1"
    . ([scriptblock]::Create([System.IO.File]::ReadAllText($embeddedLib, [System.Text.Encoding]::UTF8)))
    $driverLock = Lock-LhmDriverPath $script:ScratchDir
    Assert-True ([bool]$driverLock) "The driver path placeholder is created next to the executable" "$driverLock"
    Assert-True (Test-Path -LiteralPath $driverLock -PathType Container) "The placeholder is a directory (blocks the .sys write)"
    $fileBlocked = $false
    try {
        [System.IO.File]::Create($driverLock, 1, [System.IO.FileOptions]::DeleteOnClose).Dispose()
    } catch {
        $fileBlocked = $true
        # Caught .NET exceptions still land in $Error; drop ours so the suite's "no unexpected
        # errors" check keeps its meaning.
        if ($Error.Count -gt 0) { $Error.RemoveAt(0) }
    }
    Assert-True $fileBlocked "LibreHardwareMonitor cannot create SETTDash.sys there"
    Unlock-LhmDriverPath $driverLock
    Assert-True (-not (Test-Path -LiteralPath $driverLock)) "The placeholder is removed after the driver opens"

    Write-Section "Test-Settings: no unexpected errors"

    Assert-Equal 0 @($Error | Where-Object {
        $_ -is [System.Management.Automation.ErrorRecord] -and
        $_.InvocationInfo -and $_.InvocationInfo.ScriptName -eq $PSCommandPath
    }).Count "The suite raised no unexpected error"
} finally {
    $env:APPDATA = $script:OldAppData
    Remove-Item Env:\SETTDASH_NO_UPDATE_CHECK -ErrorAction SilentlyContinue
    if (Test-Path $script:ScratchDir) { Remove-Item -Path $script:ScratchDir -Recurse -Force -ErrorAction SilentlyContinue }
}

Complete-Tests "Test-Settings"
