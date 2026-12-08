function Show-PageUtilities {
    Clear-GuiContent
    Add-GuiPageTitle (T "Utilities")
    Add-GuiCard (T "Apps") (T "System tools and utilities.") {
        param($p)
        Add-GuiBtn $p "MSI Util v3" "InstallButtonStyle" { Invoke-LaunchApp "MSI_util_v3.exe" "MSI Util v3" }
        Add-GuiBtn $p "O&O AppBuster" "InstallButtonStyle" { Invoke-LaunchApp "OOAPB.exe" "O&O AppBuster" }
        Add-GuiBtn $p "Autoruns" "InstallButtonStyle" { Invoke-LaunchApp "Autoruns64.exe" "Autoruns" }
        Add-GuiBtn $p "sPowers" "InstallButtonStyle" { Invoke-LaunchApp "sPowers_x64.exe" "sPowers" }
        Add-GuiBtn $p (T "Filter Keys") "InstallButtonStyle" { Invoke-FilterKeysTool }
    } "&#xEA99;" -WrapButtons
    Add-GuiCard (T "Monitor") (T "Monitoring and display tools (copied to Desktop).") {
        param($p)
        Add-GuiBtn $p "TimerResolution" "InstallButtonStyle" { Invoke-LaunchToDesktop "TimerResolution.exe" "TimerResolution" }
    } "&#xEA99;" -WrapButtons
    Add-GuiCard "SETT Color" (T "Per-game color profiles: digital vibrance, saturation, gamma and resolution switching, restored when you leave the game. Downloads to your Desktop.") {
        param($p)
        Add-GuiBackgroundBtn $p (T "Download") { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTColor" -Label "SETT Color" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
    } "&#xEA99;" -WrapButtons
    Add-GuiCard "SETT Memory Cleaner" (T "Memory cleaning and optimization tool. Downloads to your Desktop.") {
        param($p)
        Add-GuiBackgroundBtn $p (T "Download") { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTMemoryCleaner" -Label "SETT Memory Cleaner" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
    } "&#xEA99;" -WrapButtons
    Add-GuiCard "SETT Metter" (T "Taskbar monitor for battery, CPU, RAM, GPU, VRAM and temperatures. Downloads to your Desktop.") {
        param($p)
        Add-GuiBackgroundBtn $p (T "Download") { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTMetter" -Label "SETT Metter" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
    } "&#xEA99;" -WrapButtons
    Add-GuiCard "SETT VPN" (T "VPN client. Downloads to your Desktop.") {
        param($p)
        Add-GuiBackgroundBtn $p (T "Download") { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SettVPN" -Label "SETT VPN" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
    } "&#xEA99;" -WrapButtons
    Add-GuiCard "SETT Converter" (T "Portable file converter for documents, images, media, archives and PDF. Downloads to your Desktop.") {
        param($p)
        Add-GuiBackgroundBtn $p (T "Download") { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTConverter" -Label "SETT Converter" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
    } "&#xEA99;" -WrapButtons
    Add-GuiCard "SETT UTILITY Extension" (T "Chrome browser extension for enhanced utility features. Downloads to your Downloads folder, then load unpacked in chrome://extensions.") {
        param($p)
        Add-GuiBtn $p (T "Download Extension") "InstallButtonStyle" { Invoke-CopySettUtility }
    } "&#xEA99;" -WrapButtons
}
