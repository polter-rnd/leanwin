#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Battery-oriented policy tweaks for Windows 11 with backup and rollback.

.DESCRIPTION
    Sets Group Policy registry values that cut telemetry and background activity:
    diagnostic data, app inventory, error reporting, activity history, Widgets,
    Edge background processes, efficiency mode, Copilot/AI, telemetry and promotions,
    Delivery Optimization peering, Start menu web suggestions, indexing on battery,
    Store auto-updates, and per-user tips/suggestions/promoted apps.
    Pen, touch and Windows Hello are not touched. Windows Update and Defender keep working:
    Defender only stops uploading sample files. Optional items change more (AUOptions: updates,
    LowCpuPriority: Defender scans, memory integrity).

    The original state of each value is saved before the first change to
    %ProgramData%\LeanWin\policies-backup.json and restored with -Undo.
    HKCU values go to the user running the script: run it from your own account.

.PARAMETER DryRun
    Show what would change without changing anything.

.PARAMETER IncludeOptional
    Also apply the whole optional list (read the notes in $Optional first).

.PARAMETER OptionalItem
    Apply only the named optional items: LetAppsRunInBackground, AUOptions, DisableFileSyncNGSC,
    DisableLocation, HideRecommendedSection, HasAccepted (online speech recognition),
    KFMBlockOptIn, BrowserSignin, Enabled (memory integrity), LowCpuPriority (Defender scans),
    EnableTransparency, TaskbarAnimations, MinAnimate (visual effects).

.PARAMETER AllowBackgroundApps
    Package family names of Store apps still allowed in the background under
    LetAppsRunInBackground (written to LetAppsRunInBackground_ForceAllowTheseApps).
    Find a name with: Get-AppxPackage *WhatsApp* | ForEach-Object PackageFamilyName

.PARAMETER Exclude
    Values to leave alone, as "<Path>\<Name>" (wildcards allowed),
    e.g. '*\Edge\NetworkPredictionOptions' or 'HKCU:*ContentDeliveryManager*'.

.PARAMETER Undo
    Restore the values saved in the backup file and remove keys this script created.

.PARAMETER Only
    With -Undo: restore only these values ("<Path>\<Name>", wildcards allowed);
    the rest stay in the backup.

.EXAMPLE
    .\LeanWin-Policies.ps1 -DryRun
    .\LeanWin-Policies.ps1
    .\LeanWin-Policies.ps1 -IncludeOptional
    .\LeanWin-Policies.ps1 -OptionalItem LetAppsRunInBackground
    .\LeanWin-Policies.ps1 -OptionalItem LetAppsRunInBackground -AllowBackgroundApps 5319275A.WhatsAppDesktop_cv1g1gvanyjgm
    .\LeanWin-Policies.ps1 -Exclude '*\Edge\NetworkPredictionOptions'
    .\LeanWin-Policies.ps1 -Undo
    .\LeanWin-Policies.ps1 -Undo -Only '*\Edge\NetworkPredictionOptions'
#>
[CmdletBinding()]
param(
    [switch]$Undo,
    [switch]$IncludeOptional,
    [ValidateSet('LetAppsRunInBackground', 'AUOptions', 'DisableFileSyncNGSC', 'DisableLocation', 'HideRecommendedSection', 'HasAccepted', 'KFMBlockOptIn', 'BrowserSignin',
                 'Enabled', 'LowCpuPriority', 'EnableTransparency', 'TaskbarAnimations', 'MinAnimate')]
    [string[]]$OptionalItem,
    [string[]]$AllowBackgroundApps,
    [string[]]$Exclude,
    [string[]]$Only,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$BackupDir  = Join-Path $env:ProgramData 'LeanWin'
$BackupFile = Join-Path $BackupDir 'policies-backup.json'

function New-Policy([string]$Path, [string]$Name, $Value, [string]$Note, [string]$Type = 'DWord') {
    [pscustomobject]@{ Path = $Path; Name = $Name; Value = $Value; Note = $Note; Type = $Type }
}

# ---------------------------------------------------------------------------
# Core list: safe on any Windows 11 PC.
# ---------------------------------------------------------------------------
$Core = @(
    # Telemetry
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 1 'Diagnostic data: Required only (lowest level honored on Pro)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications' 1 'No feedback prompts'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' 'AITEnable' 0 'Application telemetry off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' 'DisableInventory' 1 'Inventory Collector off (may be ignored on newest builds)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' 'DisablePCA' 1 'Program Compatibility Assistant off (Windows resets the PcaSvc start type)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows' 'CEIPEnable' 0 'Customer Experience Improvement Program off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting' 'Disabled' 1 'Windows Error Reporting off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy' 1 'Advertising ID off'
    New-Policy 'HKCU:\Software\Policies\Microsoft\Windows\CloudContent' 'DisableTailoredExperiencesWithDiagnosticData' 1 'No tailored experiences'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata' 'PreventDeviceMetadataFromNetwork' 1 'No device info/apps downloaded for new devices (drivers still come from Windows Update)'

    # Defender: cloud protection stays on, files are never uploaded as samples
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet' 'SubmitSamplesConsent' 2 'Defender never sends file samples (cloud lookups stay on; Block at First Sight cannot analyze unknown files)'

    # Activity history
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'EnableActivityFeed' 0 'Activity history off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'PublishUserActivities' 0 'Activity history: do not publish'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'UploadUserActivities' 0 'Activity history: do not upload'

    # Background activity that costs battery
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0 'Widgets board off (no background feed refresh)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0 'Edge: no preloaded processes at logon'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0 'Edge: no processes after the window is closed'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0 'Delivery Optimization: HTTP only, no peer upload/download'
    New-Policy 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1 'Start/Search: no Bing web suggestions'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Maps' 'AutoDownloadAndUpdateMapData' 0 'No automatic offline map updates'

    # Edge: "Recommended" policies set the default but still let you change it in Edge settings
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\Recommended' 'EfficiencyMode' 5 'Edge efficiency mode: maximum savings on battery'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\Recommended' 'SleepingTabsEnabled' 1 'Edge sleeping tabs on'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\Recommended' 'SleepingTabsTimeout' 300 'Edge: inactive tabs sleep after 5 minutes'

    # Edge: Copilot and AI
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'HubsSidebarEnabled' 0 'Edge sidebar off (includes the Copilot button)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StandaloneHubsSidebarEnabled' 0 'Standalone sidebar off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'Microsoft365CopilotChatIconEnabled' 0 'No Copilot Chat toolbar icon'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'CopilotPageContext' 0 'Copilot cannot read page/PDF content'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'CopilotCDPPageContext' 0 'Copilot cannot read page content (CDP)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeEntraCopilotPageContext' 0 'Copilot cannot read page content (work profile)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'CopilotAddressBarSuggestionsEnabled' 0 'No Copilot suggestions in the address bar'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'CopilotNewTabPageEnabled' 0 'No Copilot new tab page'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'AllowBrowsingWithCopilot' 0 'No Browse with Copilot'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'M365LinksAutoOpenCopilotEnabled' 0 'Copilot does not auto-open for Microsoft 365 links'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'ComposeInlineEnabled' 0 'No Copilot compose/rewrite in text fields'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeDiscoverEnabled' 0 'Discover pane off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'DiscoverPageContextEnabled' 0 'Discover cannot read page content (legacy)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'NewTabPageBingChatEnabled' 0 'No Bing chat on the new tab page (legacy)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'AIGenThemesEnabled' 0 'No AI-generated themes'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeHistoryAISearchEnabled' 0 'No AI search over history'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'GenAILocalFoundationalModelSettings' 1 'Do not download the local AI model (deletes it if present)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BuiltInAIAPIsEnabled' 0 'Websites cannot use the built-in AI APIs'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeAutofillMlEnabled' 0 'No machine-learning autofill'
    # Edge: telemetry and cloud services
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'DiagnosticData' 0 'Edge diagnostic data off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'PersonalizationReportingEnabled' 0 'No browsing data for personalization/ads'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'UserFeedbackAllowed' 0 'No feedback prompts'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'SpotlightExperiencesAndRecommendationsEnabled' 0 'No Spotlight recommendations'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'ShowRecommendationsEnabled' 0 'No feature recommendations/notifications'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'ExperimentationAndConfigurationServiceControl' 1 'Configurations only, no experiments'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'ConfigureDoNotTrack' 1 'Send Do Not Track'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'AlternateErrorPagesEnabled' 0 'No web service for error pages'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'ResolveNavigationErrorsUseWebService' 0 'No web service to resolve navigation errors'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'AddressBarTrendingSuggestEnabled' 0 'No trending suggestions in the address bar'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'LinkedAccountEnabled' 0 'No LinkedIn account linking'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'MicrosoftEditorProofingEnabled' 0 'Cloud spell check off (basic spell check stays)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'MicrosoftEditorSynonymsEnabled' 0 'Cloud synonyms off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'TextPredictionEnabled' 0 'No text prediction'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeEnhanceImagesEnabled' 0 'Images are not sent to the cloud for enhancement'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'VisualSearchEnabled' 0 'No visual search'
    # Edge: promotions and extras
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeShoppingAssistantEnabled' 0 'No shopping assistant/coupons'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeFollowEnabled' 0 'No creator follow feature'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'ShowMicrosoftRewards' 0 'No Microsoft Rewards'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'MicrosoftEdgeInsiderPromotionEnabled' 0 'No Edge Insider promotion'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'PromotionalTabsEnabled' 0 'No promotional tabs'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'HideFirstRunExperience' 1 'No first-run wizard'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeWalletCheckoutEnabled' 0 'No Wallet checkout'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'WalletDonationEnabled' 0 'No Wallet donations'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'CryptoWalletEnabled' 0 'No crypto wallet'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'EdgeEDropEnabled' 0 'Drop (file sharing between devices) off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'WebWidgetAllowed' 0 'No Edge bar widget'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'ShowAcrobatSubscriptionButton' 0 'No Acrobat subscription button'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'DefaultBrowserSettingEnabled' 0 'Edge does not ask to become the default browser'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'DefaultBrowserSettingsCampaignEnabled' 0 'No default-browser campaigns'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'TabServicesEnabled' 0 'No cloud tab-grouping suggestions'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'AllowGamesMenu' 0 'No games menu'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'AllowSurfGame' 0 'No surf game'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'OutlookHubMenuEnabled' 0 'No Outlook menu'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'MicrosoftOfficeMenuEnabled' 0 'No Office menu'
    # Edge: new tab page and preloading (background network/CPU)
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'NewTabPageContentEnabled' 0 'No MSN feed on the new tab page'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'NewTabPagePrerenderEnabled' 0 'New tab page is not prerendered in the background'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'NewTabPageAllowedBackgroundTypes' 1 'No Bing image of the day'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'NewTabPageHideDefaultTopSites' 1 'No sponsored top sites'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'NetworkPredictionOptions' 2 'No link/page preloading (pages may open a bit slower)'

    # Windows: Copilot, Recall, search cloud content
    New-Policy 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1 'Windows Copilot off (legacy policy; remove the Copilot app with LeanWin-Apps.ps1)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1 'Recall snapshots off'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'AllowRecallEnablement' 0 'Recall cannot be enabled'
    New-Policy 'HKLM:\SOFTWARE\Policies\WindowsNotepad' 'DisableAIFeatures' 1 'Notepad: no Copilot/AI rewrite and summarize'
    New-Policy 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint' 'DisableImageCreator' 1 'Paint: no Image Creator'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'AllowCloudSearch' 0 'Search does not query OneDrive/Outlook cloud content'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'AllowSearchToUseLocation' 0 'Search does not use location'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'EnableDynamicContentInWSB' 0 'No search highlights (downloaded doodles/trending content)'

    # Pen and keyboard: stop sending inking/typing data (handwriting recognition keeps working)
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\TabletPC' 'PreventHandwritingDataSharing' 1 'Handwriting data is not shared with Microsoft'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\HandwritingErrorReports' 'PreventHandwritingErrorReports' 1 'No handwriting error reports'
    New-Policy 'HKCU:\Software\Microsoft\Input\TIPC' 'Enabled' 0 '"Improve inking and typing" off'

    # Gaming: Game Bar capture and background recording
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0 'Game DVR off'
    New-Policy 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0 'Game capture off'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0 'App capture off'
    New-Policy 'HKCU:\Software\Microsoft\GameBar' 'UseNexusForGameBarEnabled' 0 'Controller Xbox button does not open Game Bar'

    # Search indexer
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search' 'PreventIndexOnBattery' 1 'Indexer pauses on battery (search still works with the existing index)'

    # Microsoft Store: no automatic app downloads (update apps manually: Store > Library > Get updates)
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' 'AutoDownload' 2 'Store: automatic app updates off'

    # Tips, suggestions and promoted apps (per-user settings, not policies)
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SilentInstalledAppsEnabled' 0 'No silent install of promoted apps'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'PreInstalledAppsEnabled' 0 'No reinstall of promoted apps'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'OemPreInstalledAppsEnabled' 0 'No OEM promoted apps'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SystemPaneSuggestionsEnabled' 0 'No suggestions in Start'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SoftLandingEnabled' 0 'No tips about Windows'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338388Enabled' 0 'No app suggestions in Start'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338389Enabled' 0 'No "tips and suggestions" notifications'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-310093Enabled' 0 'No welcome experience after updates'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338393Enabled' 0 'No suggested content in Settings'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353694Enabled' 0 'No suggested content in Settings'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353696Enabled' 0 'No suggested content in Settings'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338387Enabled' 0 'No fun facts/tips on the lock screen'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'RotatingLockScreenOverlayEnabled' 0 'No tips overlay on the lock screen'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_IrisRecommendations' 0 'No tips/new-app recommendations in Start'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 0 'No "finish setting up your device" prompts'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353698Enabled' 0 'No suggested content in Settings'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SystemSettings\AccountNotifications' 'EnableAccountNotifications' 0 'No account notifications in Settings'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_AccountNotifications' 0 'No account notifications in Start'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowSyncProviderNotifications' 0 'No OneDrive/Microsoft 365 ads in File Explorer'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.Suggested' 'Enabled' 0 'No "Suggested" notifications (Microsoft service ads)'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.BackupReminder' 'Enabled' 0 'No Windows Backup reminders'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Mobility' 'OptedIn' 0 'No Phone Link suggestions'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableConsumerAccountStateContent' 1 'No Microsoft 365/account ads on Settings Home'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableCopilotPinScreen' 1 'No "pin Copilot" prompt'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'HideRecommendedPersonalizedSites' 1 'No personalized website recommendations in Start'
)

# ---------------------------------------------------------------------------
# Optional list (-IncludeOptional or -OptionalItem): each item has a trade-off.
# ---------------------------------------------------------------------------
$Optional = @(
    # Store apps (Phone Link, WhatsApp, new Teams, Spotify...) get no notifications or sync until opened.
    # Desktop apps are unaffected.
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground' 2 'Store apps: background execution denied'
    # Updates download only when you click "Download and install". Security updates wait too: check every 1-2 weeks.
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'AUOptions' 2 'Windows Update: notify before downloading'
    # OneDrive stops syncing and leaves the Explorer pane; the local folder stays. First download all files
    # (online-only files will not open) and turn off folder backup (Desktop/Documents would still point into OneDrive).
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 1 'OneDrive: file sync off (download all files and turn off folder backup first)'
    # Location off for Windows and all apps; rotation and auto-brightness sensors keep working.
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' 'DisableLocation' 1 'Location off (no auto time zone, Find My Device, location in apps)'
    New-Policy 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'HideRecommendedSection' 1 'Start: Recommended section hidden (no recent files there)'
    # Dictation audio is no longer sent to Microsoft. Voice Access and Live Captions run locally and keep working.
    New-Policy 'HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' 'HasAccepted' 0 'Online speech recognition off (voice typing with Win+H needs it)'
    # Folder backup of Desktop/Documents/Pictures cannot be turned on.
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive' 'KFMBlockOptIn' 1 'OneDrive: no folder backup prompts (existing folder backup keeps working)'
    # No sync of passwords, favorites and history.
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BrowserSignin' 0 'Edge: browser sign-in off (no sign-in prompts, no sync)'
    # Same as Windows Security > Core isolation > Memory integrity: Off. Weaker kernel protection;
    # Windows Security shows a warning. No effect if it was turned on with UEFI lock. Reboot needed.
    New-Policy 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled' 0 'Memory integrity off (faster, mostly on older CPUs; less protection; reboot)'
    New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Scan' 'LowCpuPriority' 1 'Defender: scheduled scans at low CPU priority'
    # Visual effects; the two animation values apply after sign-out.
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0 'Transparency effects off'
    New-Policy 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0 'Taskbar animations off'
    New-Policy 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'Window minimize/maximize animation off' 'String'
)

# ---------------------------------------------------------------------------
function Get-PolicyValue([string]$Path, [string]$Name) {
    $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    return $item.$Name
}

# Registry value type name (DWord, String, MultiString, QWord, ...); DWord if unknown.
function Get-PolicyKind([string]$Path, [string]$Name) {
    try { return (Get-Item -Path $Path -ErrorAction Stop).GetValueKind($Name).ToString() } catch { return 'DWord' }
}

function ConvertTo-RegValue($Value, [string]$Type) {
    switch ($Type) {
        'DWord'       { return [int]$Value }
        'QWord'       { return [long]$Value }
        'MultiString' { return ,([string[]]@($Value)) }
        'Binary'      { return ,([byte[]]@($Value)) }
        default       { return [string]$Value }
    }
}

function Set-PolicyValue([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -Path $Path -Name $Name -Value (ConvertTo-RegValue $Value $Type) -PropertyType $Type -Force | Out-Null
}

function Format-Value($Value) { if ($null -eq $Value) { '(not set)' } else { @($Value) -join ';' } }

function Test-NameMatch([string]$Name, [string[]]$Patterns) {
    foreach ($p in @($Patterns)) { if ($p -and $Name -like $p) { return $true } }
    return $false
}

function Save-Backup($Backup) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    [pscustomobject]@{
        # foreach form: @($emptyGenericList) inside a hashtable literal throws "Argument types do not match".
        Entries     = @(foreach ($x in $Backup.Entries.Values) { $x })
        CreatedKeys = @(foreach ($x in $Backup.CreatedKeys) { $x })
    } | ConvertTo-Json -Depth 4 | Set-Content -Path $BackupFile -Encoding UTF8
}

function Read-Backup {
    $b = [pscustomobject]@{
        Entries     = [ordered]@{}
        CreatedKeys = New-Object System.Collections.Generic.List[string]
    }
    if (Test-Path $BackupFile) {
        $json = Get-Content $BackupFile -Raw | ConvertFrom-Json
        foreach ($v in @($json.Entries)) { if ($v) { $b.Entries["$($v.Path)|$($v.Name)"] = $v } }
        foreach ($k in @($json.CreatedKeys)) { if ($k) { $b.CreatedKeys.Add([string]$k) } }
    }
    return $b
}

# ---------------------------------------------------------------------------
# Undo
# ---------------------------------------------------------------------------
if ($Undo) {
    if (-not (Test-Path $BackupFile)) {
        Write-Warning "No backup found at $BackupFile - nothing to restore."
        return
    }
    $backup = Read-Backup
    $failed = 0
    $remaining = [ordered]@{}   # not selected by -Only, or failed

    foreach ($id in @($backup.Entries.Keys)) {
        $v = $backup.Entries[$id]
        if ($Only -and -not (Test-NameMatch "$($v.Path)\$($v.Name)" $Only)) { $remaining[$id] = $v; continue }
        if ($v.Existed) {
            $kind = [string]$v.Kind
            $shown = Format-Value $v.OldValue
            if ($DryRun) { Write-Host "[DryRun] $($v.Path)\$($v.Name) -> $shown ($kind)" -ForegroundColor Yellow; continue }
            try {
                Set-PolicyValue $v.Path $v.Name $v.OldValue $kind
                Write-Host "Restored $($v.Path)\$($v.Name) = $shown" -ForegroundColor Green
            } catch { $failed++; $remaining[$id] = $v; Write-Warning "$($v.Path)\$($v.Name): $($_.Exception.Message)" }
        } else {
            if ($DryRun) { Write-Host "[DryRun] remove $($v.Path)\$($v.Name)" -ForegroundColor Yellow; continue }
            if ($null -eq (Get-PolicyValue $v.Path $v.Name)) { continue }
            try {
                Remove-ItemProperty -Path $v.Path -Name $v.Name -ErrorAction Stop
                Write-Host "Removed $($v.Path)\$($v.Name)" -ForegroundColor Green
            } catch { $failed++; $remaining[$id] = $v; Write-Warning "$($v.Path)\$($v.Name): $($_.Exception.Message)" }
        }
    }

    # Delete keys this script created, deepest first, only if they are empty now.
    $keptKeys = New-Object System.Collections.Generic.List[string]
    foreach ($k in ($backup.CreatedKeys | Sort-Object Length -Descending)) {
        if (-not (Test-Path $k)) { continue }
        $key = Get-Item $k
        if ($key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) {
            if ($DryRun) { Write-Host "[DryRun] remove empty key $k" -ForegroundColor Yellow; continue }
            Remove-Item $k -ErrorAction SilentlyContinue
            Write-Host "Removed empty key $k" -ForegroundColor DarkGray
        } else {
            $keptKeys.Add($k)
        }
    }

    if (-not $DryRun) {
        if ($remaining.Count) {
            $backup.Entries = $remaining
            $backup.CreatedKeys = $keptKeys
            Save-Backup $backup
        } else {
            Remove-Item $BackupFile -ErrorAction SilentlyContinue
        }
        if ($failed) { Write-Warning "$failed value(s) were not restored; they stay in $BackupFile. Fix the cause and run -Undo again." }
        Write-Host "`nDone. Reboot to apply (restart Edge for Edge policies)." -ForegroundColor Cyan
    }
    return
}

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
$plan = @($Core)
if ($IncludeOptional) { $plan += $Optional }
elseif ($OptionalItem) { $plan += @($Optional | Where-Object { $OptionalItem -contains $_.Name }) }

if ($AllowBackgroundApps) {
    if ($plan | Where-Object { $_.Name -eq 'LetAppsRunInBackground' }) {
        $plan += New-Policy 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground_ForceAllowTheseApps' ([string[]]$AllowBackgroundApps) 'Store apps still allowed in the background' 'MultiString'
    } else {
        Write-Warning '-AllowBackgroundApps only makes sense with -OptionalItem LetAppsRunInBackground (or -IncludeOptional) - ignored.'
    }
}

# Keep originals from earlier runs; only new values are added.
$backup = Read-Backup

# Windows Insider builds require Optional diagnostic data; Required-only stops new flights.
$selfHost = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsSelfHost\Applicability' -ErrorAction SilentlyContinue
if ($selfHost -and ($selfHost.BranchName -or $selfHost.EnablePreviewBuilds)) {
    Write-Warning "Windows Insider detected (channel: $($selfHost.BranchName)). Skipping AllowTelemetry: Insider builds need optional diagnostic data."
    $plan = @($plan | Where-Object { $_.Name -ne 'AllowTelemetry' })
}

foreach ($p in $plan) {
    $id = "$($p.Path)|$($p.Name)"
    if (Test-NameMatch "$($p.Path)\$($p.Name)" $Exclude) { Write-Host "$($p.Name) excluded - kept." -ForegroundColor DarkGray; continue }
    $current = Get-PolicyValue $p.Path $p.Name

    $target = Format-Value $p.Value
    if ($null -ne $current -and (Format-Value $current) -eq $target) {
        Write-Host "$($p.Name) already $target  ($($p.Note))"
        continue
    }
    $shown = Format-Value $current
    if ($DryRun) {
        Write-Host "[DryRun] $($p.Path)\$($p.Name): $shown -> $target  ($($p.Note))" -ForegroundColor Yellow
        continue
    }

    # Save the original state BEFORE changing.
    $dirty = $false
    $isNew = -not $backup.Entries.Contains($id)
    if ($isNew) {
        $backup.Entries[$id] = [pscustomobject]@{
            Path = $p.Path; Name = $p.Name
            Existed = ($null -ne $current); OldValue = $current
            Kind = $(if ($null -ne $current) { Get-PolicyKind $p.Path $p.Name } else { $null })
        }
        $dirty = $true
    }
    # Record every key level this script is about to create.
    $walk = $p.Path
    while ($walk -and -not (Test-Path $walk)) {
        if (-not $backup.CreatedKeys.Contains($walk)) { $backup.CreatedKeys.Add($walk); $dirty = $true }
        $walk = Split-Path $walk -Parent
    }
    if ($dirty) { Save-Backup $backup }

    try {
        Set-PolicyValue $p.Path $p.Name $p.Value $p.Type
        Write-Host "$($p.Name): $shown -> $target  ($($p.Note))" -ForegroundColor Green
    } catch {
        if ($isNew) { $backup.Entries.Remove($id); Save-Backup $backup }   # nothing changed: not ours to undo
        Write-Warning "$($p.Path)\$($p.Name): $($_.Exception.Message)"
        if ($_.Exception.GetBaseException() -is [System.UnauthorizedAccessException]) {
            # UCPD blocks some values (e.g. Dsh\AllowNewsAndInterests) for PowerShell, even as admin.
            Write-Warning '  Windows blocks scripted writes to this value. Set the same policy in gpedit.msc (see docs/GUIDE.md).'
        }
    }
}

if (-not $DryRun -and $backup.Entries.Count) {
    Write-Host "`nBackup: $BackupFile" -ForegroundColor Cyan
    Write-Host 'Done. Reboot to apply (restart Edge for Edge policies; check edge://policy).' -ForegroundColor Cyan
    Write-Host 'Roll back with: .\LeanWin-Policies.ps1 -Undo' -ForegroundColor Cyan
}
