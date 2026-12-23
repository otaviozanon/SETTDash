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
    Add-GuiCard "SETT" (T "SETT tools: color profiles, memory cleaner, taskbar monitor, VPN, file converter, file sharing and Chrome extension. Apps download to your Desktop; the extension downloads to your Downloads folder.") {
        param($p)
        Add-GuiBackgroundBtn $p "Color" { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTColor" -Label "SETT Color" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
        Add-GuiBackgroundBtn $p "Memory Cleaner" { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTMemoryCleaner" -Label "SETT Memory Cleaner" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
        Add-GuiBackgroundBtn $p "Metter" { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTMetter" -Label "SETT Metter" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
        Add-GuiBackgroundBtn $p "VPN" { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SettVPN" -Label "SETT VPN" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
        Add-GuiBackgroundBtn $p "Converter" { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTConverter" -Label "SETT Converter" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
        Add-GuiBackgroundBtn $p "Share" { Invoke-DownloadLatestRelease -RepoOwner "otaviozanon" -RepoName "SETTShare" -Label "SETT Share" } @('Invoke-DownloadLatestRelease') $null "InstallButtonStyle"
        Add-GuiBtn $p (T "Extension") "InstallButtonStyle" { Invoke-CopySettUtility }
    } "&#xEA99;" -WrapButtons
}
