#Requires -Version 5.1
<#
.SYNOPSIS
    Manage apps sideloaded into a PortableApps.com menu - the ones the official updater skips.

.DESCRIPTION
    Commands:
      ls                      List app folders, their managers, and installed versions.
      search <term>           Search recipes, Scoop, and PortableApps.com. Use -Interactive to browse.
      find <term>             Alias for search.
      show <app>              Show details for an installed app or an available package.
      info <app>              Alias for show.
      install <name>          Add an app and install it into the PortableApps folder.
      adopt <folder> [source] Register an existing folder or apply a recipe to a managed app.
      path <app>              Add or remove app directories from user PATH.
      update [app]            Review unmanaged folders and check for updates, prompting per app.
      export <app> [recipe]   Save an app's settings as a recipe in Data\recipes\.
      self-update             Check and stage portable-sideloader itself (launcher preflight).
      bump <app> [version]    Record a version in .sideload.json without installing anything.
      remove <app>            Uninstall an app and stop managing it.

.EXAMPLE
    .\sideload.ps1 ls

.EXAMPLE
    .\sideload.ps1 search slicer

.EXAMPLE
    .\sideload.ps1 update -DryRun

.EXAMPLE
    .\sideload.ps1 install orcaslicer

.EXAMPLE
    .\sideload.ps1 remove UserBenchMark -KeepData
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('ls', 'list', 'search', 'find', 'show', 'info', 'explain', 'adopt', 'install', 'path', 'update', 'self-update', 'remove',
                 'categorize', 'hold', 'unhold', 'bump', 'restore', 'export', 'help')]
    [string]   $Command = 'help',

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]] $Name,

    # Code lives in App\ and is replaced wholesale on update; everything you own lives in Data\.
    [string]   $DataDir,
    [string]   $ConfigPath,
    [string]   $LocalConfigPath,
    [string]   $ManifestPath,
    [string]   $LauncherCommand,

    # Everything below falls back to config.json when not supplied.
    [string]   $PortableAppsRoot,
    [string]   $StatePath,
    [string]   $CacheDir,
    [string]   $BackupRoot,
    [int]      $TimeoutSec,
    [int]      $StaleDays,

    # install / add
    [string]   $Bucket,
    [string]   $Id,
    [string]   $DisplayName,
    [string]   $WatchUrl,
    [string]   $VersionPattern,
    [string[]] $Preserve,
    [string]   $Category,
    [string]   $Reason,
    [string]   $Package,
    [string]   $PackageVersion,

    [switch]   $List,
    [switch]   $Force,
    [switch]   $Import,
    [switch]   $DryRun,
    [switch]   $Yes,
    [switch]   $KeepData,
    [switch]   $NoBackup,
    [switch]   $Refresh,
    [switch]   $PortableApps,
    [switch]   $Interactive,
    [switch]   $AddToPath,
    [switch]   $Remove,
    [switch]   $SelfManaged,
    [string[]] $Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'Continue'

if (-not $DataDir) { $DataDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'Data' }
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.json' }

. (Join-Path $PSScriptRoot 'src\Common.ps1')
. (Join-Path $PSScriptRoot 'src\Providers.ps1')
. (Join-Path $PSScriptRoot 'src\PortableApps.ps1')
. (Join-Path $PSScriptRoot 'src\Registry.ps1')
. (Join-Path $PSScriptRoot 'src\Package.ps1')
. (Join-Path $PSScriptRoot 'src\Infer.ps1')
. (Join-Path $PSScriptRoot 'src\PlatformMenu.ps1')
. (Join-Path $PSScriptRoot 'src\Path.ps1')
. (Join-Path $PSScriptRoot 'src\Recipe.ps1')
. (Join-Path $PSScriptRoot 'src\ConsolePicker.ps1')

try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

$script:PackageRoot = Split-Path -Parent $PSScriptRoot
$script:CommandName = $LauncherCommand
if (-not $script:CommandName) { $script:CommandName = '.\sideload.ps1' }
if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null }
if (-not $LocalConfigPath) { $LocalConfigPath = Join-Path $DataDir 'config.local.json' }
if (-not $ManifestPath)    { $ManifestPath    = Join-Path $DataDir 'apps.json' }
$script:ShippedRecipeDir = Join-Path $PSScriptRoot 'recipes'
$script:PrivateRecipeDir = Join-Path $DataDir 'recipes'

$script:Cfg = Get-Config -Path $ConfigPath -LocalPath $LocalConfigPath
Set-ProviderConfig -Config $script:Cfg

function Resolve-ConfigPath {
    # Relative paths from config.json resolve under Data\, never next to the code.
    param([string]$Value, [string]$Fallback)
    $v = if ($Value) { $Value } else { $Fallback }
    if ([IO.Path]::IsPathRooted($v)) { return $v }
    return (Join-Path $DataDir $v)
}

$sevenZipPaths  = @(Get-Setting $script:Cfg 'sevenZipPaths' $null @())
$CacheDir       = Resolve-ConfigPath $CacheDir   (Get-Setting $script:Cfg 'cacheDir'   $null 'cache')
$BackupRoot     = Resolve-ConfigPath $BackupRoot (Get-Setting $script:Cfg 'backupRoot' $null 'backups')
$StatePath      = Resolve-ConfigPath $StatePath  (Get-Setting $script:Cfg 'statePath'  $null 'state.json')
$TimeoutSec     = [int](Get-Setting $script:Cfg 'timeoutSec'       $TimeoutSec 30)
$StaleDays      = [int](Get-Setting $script:Cfg 'staleDays'        $StaleDays 180)
$dlTimeoutSec   = [int](Get-Setting $script:Cfg 'downloadTimeoutSec' $null 600)
$bucketCacheHrs = [int](Get-Setting $script:Cfg 'bucketCacheHours'   $null 24)
$confirmExternalRemoval = [bool](Get-Setting $script:Cfg 'confirmExternalRemoval' $null $true)

$script:StatusColor = @{
    UpdateAvailable = 'Yellow'
    UpToDate        = 'Green'
    Differs         = 'Magenta'
    NoBaseline      = 'DarkYellow'
    Unknown         = 'Red'
    MissingFolder   = 'Red'
}

#region helpers ---------------------------------------------------------------

function Write-Head {
    param([string]$Text)
    Write-Host ''
    Write-Host "  $Text" -ForegroundColor Cyan
    Write-Host ''
}

function Write-MenuRefreshHint {
    Write-Host '    If the app does not appear in the PortableApps menu, choose Apps > Refresh App Icons.' -ForegroundColor DarkGray
}

function Confirm-Action {
    param([string]$Prompt, [switch]$DefaultYes)
    if ($Yes) { return $true }
    $suffix = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    $answer = Read-Host "    $Prompt $suffix"
    if (-not $answer) { return [bool]$DefaultYes }
    return $answer -match '^(y|yes)$'
}

function Resolve-Upstream {
    param($Entry)
    $provider = Get-Prop $Entry 'provider' 'todo'
    try {
        $up = Get-LatestVersion -Provider $provider -Source (Get-Prop $Entry 'source') -TimeoutSec $TimeoutSec
        return [pscustomobject]@{
            Version = Get-Prop $up 'Version'
            Url     = Get-Prop $up 'Url'
            Hash    = Get-Prop $up 'Hash'
            Homepage = Get-Prop $up 'Homepage'
            Persist = @(Get-Prop $up 'Persist' @())
            Origin  = Get-Prop $up 'Origin' $provider
            Error   = if (Get-Prop $up 'Version') { '' } else { 'provider returned no version' }
        }
    } catch {
        return [pscustomobject]@{
            Version = $null; Url = $null; Hash = $null; Homepage = $null; Persist = @()
            Origin = $provider; Error = $_.Exception.Message
        }
    }
}

function Test-SelfEntry {
    param($Entry)
    return [bool](Get-Prop $Entry 'self' $false)
}

function Get-HoldInfo {
    <#
        "hold" may be true, or a string explaining why. A held app is still checked and reported -
        you want to know a release exists - but it is never offered for update without -Force.

        The case this exists for: the Scoop manifest for MobaXterm tracks the freeware Home
        edition, so updating a licensed Pro install would quietly replace it with a different
        product.
    #>
    param($Entry)
    $hold = Get-Prop $Entry 'hold' $null
    if ($null -eq $hold -or $hold -eq $false) {
        return [pscustomobject]@{ Held = $false; Reason = '' }
    }
    $reason = if ($hold -is [string]) { $hold } else { '' }
    return [pscustomobject]@{ Held = $true; Reason = $reason }
}

function Test-SelfManaged {
    <#
        "selfManaged": true marks an app that updates itself (a built-in auto-updater, a
        launcher that self-patches, etc). Like a held app it is still checked and reported so
        you know when a newer release lands, but `update` never offers to replace its files -
        doing so could fight the app's own updater or overwrite state it manages. Use
        `bump <app>` to tell sideload.ps1 the app has already moved to a newer version.
    #>
    param($Entry)
    return [bool](Get-Prop $Entry 'selfManaged' $false)
}

function Get-AppFolder {
    # A self entry owns the package this script is running from, wherever that happens to be -
    # a dev checkout outside the PortableApps tree still resolves correctly.
    param($Entry, [string]$Root)
    if (Test-SelfEntry $Entry) { return $script:PackageRoot }
    return (Join-Path $Root $Entry.id)
}

function Get-AppRow {
    param($Entry, [string]$Root, [switch]$Online)

    $Entry  = Get-EffectiveEntry $Entry
    $id     = $Entry.id
    $name   = Get-Prop $Entry 'name' $id
    $appDir = Get-AppFolder -Entry $Entry -Root $Root

    # Our own version is shipped in App\VERSION rather than sniffed from a binary.
    if (Test-SelfEntry $Entry) {
        # Fall back to 0 rather than $null when VERSION is absent. A null would report NoBaseline,
        # which never triggers an update - so a build that shipped without the file could never
        # replace itself. Reporting 0 makes any release newer, and the next update self-heals.
        $versionFile = Join-Path $PSScriptRoot 'VERSION'
        $selfVersion = if (Test-Path -LiteralPath $versionFile) {
            (Get-Content -LiteralPath $versionFile -Raw).Trim()
        } else { '0' }
        $selfFrom = if (Test-Path -LiteralPath $versionFile) { 'App\VERSION' }
                    else { 'App\VERSION missing, assuming 0' }

        $selfUp = if ($Online) { Resolve-Upstream -Entry $Entry } else { $null }
        $selfHold = Get-HoldInfo -Entry $Entry
        return [pscustomobject]@{
            App = $id; Name = $name; AppDir = $appDir
            Installed = $selfVersion
            InstalledFrom = $selfFrom
            Heuristic = $false
            Latest = if ($selfUp) { $selfUp.Version } else { $null }
            Status = if ($Online) { Compare-AppVersion -Installed $selfVersion -Latest $selfUp.Version } else { 'Local' }
            Detail = if ($selfUp) { $selfUp.Error } else { '' }
            Provider = Get-Prop $Entry 'provider' 'todo'
            Upstream = $selfUp
            Notes = Get-Prop $Entry 'notes' ''
            Held = $selfHold.Held; HoldReason = $selfHold.Reason
            SelfManaged = Test-SelfManaged $Entry
        }
    }

    $installed = $null; $from = ''; $heuristic = $false
    if (Test-Path -LiteralPath $appDir) {
        $found = Get-InstalledVersion -AppDir $appDir -Name $name -Exe (Get-Prop $Entry 'exe')
        if ($found) {
            $installed = $found.Version; $from = $found.Source; $heuristic = $found.Heuristic
        } else {
            $anyExe = Get-ChildItem -LiteralPath $appDir -Filter *.exe -File -Recurse -ErrorAction SilentlyContinue |
                Select-Object -First 1
            $from = if ($anyExe) { 'exe carries no version resource' } else { 'no program files in folder' }
        }
    } else {
        $from = 'missing folder'
    }

    $up = if ($Online) { Resolve-Upstream -Entry $Entry } else { $null }

    $status = if ($Online) { Compare-AppVersion -Installed $installed -Latest $up.Version } else { 'Local' }
    if (-not (Test-Path -LiteralPath $appDir)) { $status = 'MissingFolder' }

    $detail = if ($up) { $up.Error } else { '' }
    if ($status -eq 'NoBaseline' -and -not $detail) { $detail = $from }

    $hold = Get-HoldInfo -Entry $Entry
    return [pscustomobject]@{
        App = $id; Name = $name; AppDir = $appDir
        Installed = $installed; InstalledFrom = $from; Heuristic = $heuristic
        Latest = if ($up) { $up.Version } else { $null }
        Status = $status; Detail = $detail
        Provider = Get-Prop $Entry 'provider' 'todo'
        Upstream = $up
        Notes = Get-Prop $Entry 'notes' ''
        Held = $hold.Held; HoldReason = $hold.Reason
        SelfManaged = Test-SelfManaged $Entry
    }
}

function Write-Row {
    param($Row, [int]$Width)
    $inst = if ($Row.Installed) { $Row.Installed } else { '-' }
    if ($Row.Heuristic) { $inst += '*' }
    if ($inst.Length -gt 24) { $inst = $inst.Substring(0, 21) + '...' }
    $late = if ($Row.Latest) { $Row.Latest } else { '-' }

    Write-Host ("  {0}  " -f $Row.App.PadRight($Width)) -NoNewline
    Write-Host ("{0}  ->  {1}  " -f $inst.PadRight(24), $late.PadRight(16)) -NoNewline -ForegroundColor Gray
    Write-Host $Row.Status -NoNewline -ForegroundColor $script:StatusColor[$Row.Status]
    if ($Row.Held) {
        Write-Host '  HELD' -NoNewline -ForegroundColor Cyan
        if ($Row.HoldReason) { Write-Host " ($($Row.HoldReason))" -NoNewline -ForegroundColor DarkCyan }
    }
    if ($Row.SelfManaged) { Write-Host '  SELF-MANAGED' -NoNewline -ForegroundColor Blue }
    if ($Row.Detail) { Write-Host "  ($($Row.Detail))" -NoNewline -ForegroundColor DarkGray }
    Write-Host ''
}

function Get-PreserveList {
    # The unary comma is load-bearing: PowerShell unrolls a one-element array on return, which
    # would hand the caller a bare string and break .Count under Set-StrictMode.
    # Precedence: the apps.json entry, then its recipe (merged in by Get-EffectiveEntry), then the
    # upstream's own list, such as a Scoop manifest's persist.
    param($Entry, $Upstream)
    $Entry = Get-EffectiveEntry $Entry
    $explicit = @(Get-Prop $Entry 'preserve' $null) | Where-Object { $_ }
    if (@($explicit).Count -gt 0) { return , ([string[]]@($explicit)) }
    if ($Upstream) {
        $persist = @(Get-Prop $Upstream 'Persist' $null) | Where-Object { $_ }
        return , ([string[]]@($persist))
    }
    return , ([string[]]@())
}

function Invoke-AppInstall {
    <#
        Shared by `install` and `update`. Downloads, verifies, extracts, backs up, swaps,
        then records the version in .sideload.json.
    #>
    param($Entry, $Upstream, [string]$Root, [switch]$IsUpdate, [string]$PreparedPayload)

    $Entry  = Get-EffectiveEntry $Entry
    $id     = $Entry.id
    $appDir = Get-AppFolder -Entry $Entry -Root $Root

    # The Platform keys categories, renames and hidden flags by "folder\exe.exe", so an update
    # that renames the executable silently drops all three back to default.
    $exeBefore = $null
    if ($IsUpdate) {
        $found = Get-MainExecutable -AppDir $appDir -Name (Get-Prop $Entry 'name' $id) -Exe (Get-Prop $Entry 'exe')
        if ($found) { $exeBefore = $found.Name }
    }

    $payload = $PreparedPayload
    $stagingDir = $null
    if (-not $payload) {
        if (-not $Upstream.Url) {
            throw "No download URL resolved for '$id' (provider $($Entry.provider)). Version detection works, but the source has no usable asset."
        }
        $sevenZip = Find-SevenZip -PortableAppsRoot $Root -SearchPaths $sevenZipPaths
        $archive = Invoke-PackageDownload -Url $Upstream.Url -CacheDir $CacheDir `
            -ExpectedSha256 $Upstream.Hash -TimeoutSec $dlTimeoutSec
        $stagingDir = Join-Path $CacheDir "staging\$id"
        Write-Host '    preparing installation files...' -ForegroundColor DarkGray
        $extracted = Expand-Package -ArchivePath $archive -DestinationDir $stagingDir -SevenZip $sevenZip
        $payload = Resolve-PayloadRoot -Dir $extracted
    }

    # Updating ourselves cannot swap in place: this process holds App\*.ps1 and the launcher holds
    # the .exe. Stage the payload instead and let the launcher apply it before anything loads.
    if (Test-SelfEntry $Entry) {
        $updateDir = Join-Path $DataDir 'update'
        if (Test-Path -LiteralPath $updateDir) { Remove-Item -LiteralPath $updateDir -Recurse -Force }
        New-Item -ItemType Directory -Path $updateDir -Force | Out-Null
        Copy-DirectoryContent -Source $payload -Destination $updateDir
        if ($stagingDir) { Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue }
        return [pscustomobject]@{
            Version = $Upstream.Version; Backup = $null; Preserved = @()
            RenamedExe = $null; Staged = $updateDir
        }
    }

    $backup = $null
    if ($IsUpdate -and -not $NoBackup) {
        Write-Host '    backing up...' -ForegroundColor DarkGray
        $backup = Backup-App -AppDir $appDir -BackupRoot $BackupRoot -Id $id
        if ($backup) { Write-Host "    backup saved to $backup" -ForegroundColor DarkGray }
    }

    # No @() wrap here - Get-PreserveList already returns an array, and re-wrapping would nest it.
    $preserve = Get-PreserveList -Entry $Entry -Upstream $Upstream
    if ($preserve.Count -gt 0) {
        Write-Host "    preserving: $($preserve -join ', ')" -ForegroundColor DarkGray
    }

    $kept = @()
    if ($IsUpdate) {
        Write-Host '    updating program files...' -ForegroundColor DarkGray
        $kept = Install-Payload -PayloadDir $payload -AppDir $appDir -Preserve $preserve
    } else {
        # A fresh install must claim an empty destination even if it appeared during download.
        New-Item -ItemType Directory -Path $appDir -ErrorAction Stop | Out-Null
        Copy-DirectoryContent -Source $payload -Destination $appDir
    }

    # Some apps only switch to portable mode when their data folder exists, so a fresh install
    # creates missing preserved folders. Entries with an extension are skipped: manifests also
    # persist files such as config.xml, and a folder by that name would break the app. Updates
    # never create them, so an existing install keeps whatever data location it already uses.
    if (-not $IsUpdate) {
        foreach ($rel in $preserve) {
            if ([IO.Path]::GetExtension($rel)) { continue }
            $dataPath = Join-Path $appDir $rel
            if (-not (Test-Path -LiteralPath $dataPath)) {
                New-Item -ItemType Directory -Path $dataPath -Force | Out-Null
                Write-Host "    created data folder: $rel" -ForegroundColor DarkGray
            }
        }
    }

    Set-SideloadMarker -AppDir $appDir -Id $id -Version $Upstream.Version `
        -Provider (Get-Prop $Entry 'provider') -Url $Upstream.Url -Sha256 $Upstream.Hash -Preserve $preserve

    if ($stagingDir) { Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue }

    $renamedExe = $null
    if ($exeBefore) {
        $after = Get-MainExecutable -AppDir $appDir -Name (Get-Prop $Entry 'name' $id) -Exe (Get-Prop $Entry 'exe')
        if ($after -and $after.Name -ne $exeBefore) { $renamedExe = "$exeBefore -> $($after.Name)" }
    }

    return [pscustomobject]@{
        Version = $Upstream.Version; Backup = $backup; Preserved = $kept
        RenamedExe = $renamedExe; Staged = $null
    }
}

#endregion

#region commands --------------------------------------------------------------

function Get-AppInventory {
    param($Manifest, [string]$Root)
    $registered = @{}
    foreach ($entry in $Manifest.apps) {
        $registered[$entry.id] = $true
        [pscustomobject]@{ Id = $entry.id; Manager = 'PortableSideloader'; Entry = $entry; Directory = $null }
    }
    foreach ($folder in Get-ChildItem -LiteralPath $Root -Directory) {
        if ($folder.Name -eq 'CommonFiles' -or $registered.ContainsKey($folder.Name)) { continue }
        $manager = if ($folder.Name -eq 'PortableApps.com' -or
            (Test-Path -LiteralPath (Join-Path $folder.FullName 'App\AppInfo\appinfo.ini') -PathType Leaf)) {
            'PortableApps.com'
        } else {
            'Unmanaged'
        }
        [pscustomobject]@{ Id = $folder.Name; Manager = $manager; Entry = $null; Directory = $folder.FullName }
    }
}

function Invoke-Ls {
    param($Manifest, [string]$Root)
    $apps = @(Get-AppInventory -Manifest $Manifest -Root $Root | Where-Object {
        -not $Name -or $Name -contains $_.Id
    } | Sort-Object Id)
    if ($apps.Count -eq 0) { Write-Head "No matching apps in $Root"; return }

    Write-Head "$($apps.Count) app(s) in $Root"
    $width = ($apps | ForEach-Object { $_.Id.Length } | Measure-Object -Maximum).Maximum
    $heuristic = $false
    $ignored = @(Get-Prop $Manifest 'ignoredUnmanaged')
    Write-Host ('  {0}  {1}  {2}' -f 'App'.PadRight($width), 'Version'.PadRight(24), 'Managed by')
    foreach ($app in $apps) {
        $provider = ''
        $detail = ''
        if ($app.Entry) {
            $row = Get-AppRow -Entry $app.Entry -Root $Root
            $version = $row.Installed
            $estimated = $row.Heuristic
            $provider = " ($($row.Provider))"
            if (-not $version) { $detail = "  ($($row.InstalledFrom))" }
        } else {
            $found = Get-InstalledVersion -AppDir $app.Directory -Name $app.Id
            $version = Get-Prop $found 'Version'
            $estimated = Get-Prop $found 'Heuristic' $false
            if ($app.Manager -eq 'Unmanaged' -and $ignored -contains $app.Id) {
                $detail = '  (ignored in update)'
            }
        }
        $inst = if ($version) { [string]$version } else { '-' }
        if ($estimated) { $inst += '*'; $heuristic = $true }
        if ($inst.Length -gt 24) { $inst = $inst.Substring(0, 21) + '...' }
        Write-Host ('  {0}  {1}  {2}{3}{4}' -f $app.Id.PadRight($width), $inst.PadRight(24),
            $app.Manager, $provider, $detail)
    }
    Write-Host ''
    if ($heuristic) { Write-Host '  * estimated from the executable version' -ForegroundColor DarkGray }
    Write-Host "  Run '$script:CommandName update' to review unmanaged apps and check for updates." -ForegroundColor DarkGray
    Write-Host ''
}

function Get-AppDirectoryCatalog {
    Get-PortableAppsCatalog -CachePath (Join-Path $CacheDir 'portableapps-directory.html') `
        -MaxAgeHours $bucketCacheHrs -TimeoutSec $TimeoutSec -Force:$Refresh
}

function Find-PortableAppsPackages {
    param([string]$Term)

    $catalog = @(Get-AppDirectoryCatalog)
    $normalized = $Term -replace '[^a-zA-Z0-9]', ''
    $catalog | Where-Object {
        $_.Name.IndexOf($Term, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $_.Slug.IndexOf($Term, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        ($normalized -and ($_.Slug -replace '[-_]', '').IndexOf($normalized, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    } | Sort-Object Name, Url
}

function Get-SearchResults {
    param([string]$Term)

    $manifests = @()
    $manifestIds = @{}
    if (-not $PortableApps) {
        try {
            $index = Get-BucketIndex -CachePath (Join-Path $CacheDir 'buckets.json') -Config $script:Cfg `
                         -MaxAgeHours $bucketCacheHrs -Force:$Refresh -TimeoutSec $TimeoutSec
            $manifests = Find-BucketManifest -Index $index -Term $Term -Bucket $Bucket
            foreach ($manifest in $manifests) { $manifestIds["$($manifest.Bucket)/$($manifest.Name)"] = $true }
        } catch {
            if ($Bucket) { throw }
            Write-Warning "Could not search Scoop manifests: $($_.Exception.Message)"
        }
    }

    if (-not ($PortableApps -or $Bucket)) {
        $recipes = Get-AllRecipes
        foreach ($key in ($recipes.Keys | Sort-Object)) {
            $recipe = $recipes[$key]
            $title = Get-Prop $recipe.Data 'name' $key
            if ($key -like "*$Term*" -or $title -like "*$Term*") {
                $sourceId = Get-RecipeScoopId -Recipe $recipe
                if ($sourceId -and $manifestIds.ContainsKey($sourceId)) { continue }
                [pscustomobject]@{ Name = $title; Source = 'Recipe'; SourceLabel = 'Recipe'; Id = "recipe/$key"; Data = $recipe }
            }
        }
    }

    if (-not $Bucket) {
        try {
            foreach ($app in (Find-PortableAppsPackages -Term $Term)) {
                [pscustomobject]@{ Name = $app.Name; Source = 'PortableApps.com'; SourceLabel = 'PortableApps.com'; Id = "portableapps/$($app.Slug)"; Data = $app }
            }
        } catch {
            if ($PortableApps) { throw }
            Write-Warning "Could not search the PortableApps.com App Directory: $($_.Exception.Message)"
        }
    }

    if (-not $manifests.Count) { return }
    $recipeIndex = Get-ScoopRecipeIndex
    foreach ($manifest in $manifests) {
        $id = "$($manifest.Bucket)/$($manifest.Name)"
        $matching = $recipeIndex[$id]
        $title = if ($matching -and $matching.Count -eq 1) { Get-Prop $matching[0].Data 'name' $manifest.Name }
                 else { $manifest.Name }
        $label = if ($matching) { 'Scoop*' } else { 'Scoop' }
        [pscustomobject]@{
            Name = $title; Source = 'Scoop'; SourceLabel = $label; Id = $id; Data = $manifest
            MatchingRecipes = $matching
        }
    }
}

function Invoke-Search {
    param($Manifest, [string]$Root)

    if (-not $Name -or -not $Name[0].Trim()) { throw "search needs a term, e.g. $script:CommandName search slicer" }
    if ($PortableApps -and $Bucket) { throw 'Choose either -PortableApps or -Bucket.' }

    $term = $Name[0].Trim()
    $results = @(Get-SearchResults -Term $term)
    $recipeLegend = if ($results.Count -and $results.SourceLabel -contains 'Scoop*') { '* Recipe available' }
    if ($Interactive -and $results.Count) {
        $items = @(foreach ($result in $results) {
            $color = switch ($result.Source) {
                'Recipe'           { 'Green' }
                'PortableApps.com' { 'Cyan' }
                'Scoop'            { 'Yellow' }
            }
            [pscustomobject]@{
                Text   = "[$($result.SourceLabel)] $($result.Name)  $($result.Id)"
                Color  = $color
                Result = $result
                Actions = @(Get-SearchActions -Result $result -Manifest $Manifest -Root $Root)
            }
        })
        $title = "Search: $term"
        if ($recipeLegend) { $title += " | $recipeLegend" }
        $browsed = Invoke-ConsolePicker -Title $title -Items $items -GetDetails {
            param($Item)
            Get-SearchResultDetails -Result $Item.Result
        }
        if ($browsed) { return }
    }

    Write-Head "$($results.Count) result(s) for '$term'"
    if (-not $results.Count) { return }
    $hint = 'Use show <package ID> for details, or rerun with -Interactive to browse.'
    if ($recipeLegend) { $hint = "$recipeLegend. $hint" }
    Write-Host "  $hint" -ForegroundColor DarkGray
    $width = [Math]::Max(4, ($results | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum)
    Write-Host ('  {0}  {1,-16}  {2}' -f 'Name'.PadRight($width), 'Source', 'Package ID')
    foreach ($result in $results) {
        Write-Host ('  {0}  {1,-16}  {2}' -f $result.Name.PadRight($width), $result.SourceLabel, $result.Id)
    }
    Write-Host ''
}

function Get-SearchResultDetails {
    param($Result)

    $details = switch ($Result.Source) {
        'Recipe'           { Get-RecipeDetails -Recipe $Result.Data }
        'PortableApps.com' { Get-AppDirectoryPackageDetails -Package $Result.Data }
        'Scoop'            { Get-ScoopPackageDetails -ManifestMatch $Result.Data }
    }
    # Show the full ID here even when the terminal clips the result row.
    $details.Fields.Insert(0, 'Package ID', $Result.Id)
    return $details
}

function Get-SearchActions {
    param($Result, $Manifest, [string]$Root)

    if ($Result.Source -in 'Recipe', 'Scoop', 'PortableApps.com') {
        $recipe = if ($Result.Source -eq 'Recipe') { $Result.Data }
                  elseif ($Result.Source -eq 'Scoop' -and $Result.MatchingRecipes -and $Result.MatchingRecipes.Count -eq 1) {
                      $Result.MatchingRecipes[0]
                  }
        $label = if ($Result.Source -eq 'PortableApps.com') { 'Install' }
                 elseif (-not $recipe) { 'Install manifest' }
                 elseif ((Get-Prop $recipe.Data 'provider') -eq 'guided') { 'Install instructions' }
                 else { 'Install with recipe' }
        @{
            Key        = 'I'
            Label      = $label
            ExitPicker = $true
            Source     = $Result.Source
            Recipe     = $recipe
            Package    = $Result.Data
            Manifest   = $Manifest
            Root       = $Root
            Invoke     = {
                param($Action)
                if ($Action.Recipe) {
                    Invoke-InstallFromRecipe -Manifest $Action.Manifest -Root $Action.Root -Recipe $Action.Recipe
                } elseif ($Action.Source -eq 'PortableApps.com') {
                    Invoke-InstallPortableAppsPackage -Root $Action.Root -Listing $Action.Package
                } else {
                    Invoke-InstallFromManifest -Manifest $Action.Manifest -Root $Action.Root -Chosen $Action.Package
                }
            }
        }
    }

    @{
        Key        = 'B'
        Label      = 'Browse'
        ExitPicker = $false
        Result     = $Result
        Invoke     = {
            param($Action, $Details)
            if (-not $Details) { $Details = Get-SearchResultDetails -Result $Action.Result }
            foreach ($label in 'Homepage', 'App page', 'Guide') {
                $uri = $null
                if ([uri]::TryCreate([string]$Details.Fields[$label], [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -in 'http', 'https') {
                    $null = Start-Process -FilePath $uri.AbsoluteUri
                    return "Opened $($label.ToLowerInvariant())."
                }
            }
            throw 'No homepage, app page, or guide is available for this result.'
        }
    }
    @{
        Key        = 'C'
        Label      = 'Copy ID'
        ExitPicker = $false
        PackageId  = $Result.Id
        Invoke     = {
            param($Action)
            $null = Set-Clipboard -Value $Action.PackageId
            "Copied $($Action.PackageId)"
        }
    }
}

function Write-PackageDetails {
    param($Details)

    Write-Head $Details.Title
    foreach ($key in $Details.Fields.Keys) {
        if ($Details.Fields[$key]) { Write-Host ('    {0}  {1}' -f $key.PadRight(11), $Details.Fields[$key]) }
    }
    Write-Host ''
}

function Write-InstalledPortableAppsDetails {
    param($Package)

    Write-PackageDetails -Details @{
        Title  = $Package.Name
        Fields = [ordered]@{
            'Format'      = 'PortableApps.com'
            'AppID'       = $Package.AppId
            'Folder'      = $Package.Folder
            'Installed'   = $Package.DisplayVersion
            'Package ver' = $Package.PackageVersion
            'Launcher'    = $Package.Launcher
            'Category'    = $Package.Category
            'Publisher'   = $Package.Publisher
            'Homepage'    = $Package.Homepage
            'Description' = $Package.Description
        }
    }
}

function Get-RecipeDetails {
    param($Recipe)

    $data = $Recipe.Data
    $upstream = Resolve-Upstream -Entry $data
    @{
        Title  = Get-Prop $data 'name' $Recipe.Key
        Fields = [ordered]@{
            'Recipe'    = "$($Recipe.Key)  [$($Recipe.Origin)]"
            'Provider'  = Get-Prop $data 'provider'
            'Version'   = $upstream.Version
            'Download'  = $upstream.Url
            'Homepage'  = $upstream.Homepage
            'Guide'     = Get-Prop (Get-Prop $data 'source') 'guideUrl'
            'SHA256'    = $upstream.Hash
            'Preserves' = (Get-PreserveList -Entry $data -Upstream $upstream) -join ', '
            'Category'  = Get-Prop $data 'category'
            'Notes'     = Get-Prop $data 'notes'
            'Problem'   = $upstream.Error
        }
    }
}

function Get-ScoopPackageDetails {
    param($ManifestMatch)

    $source = @{ bucket = $ManifestMatch.Bucket; manifest = $ManifestMatch.Name }
    $package = Get-LatestFromScoop -Source $source -TimeoutSec $TimeoutSec
    $id = "$($ManifestMatch.Bucket)/$($ManifestMatch.Name)"
    $recipeIndex = Get-ScoopRecipeIndex
    $matching = @($recipeIndex[$id] | Where-Object { $_ })
    @{
        Title  = $ManifestMatch.Name
        Fields = [ordered]@{
            'Source'      = "Scoop ($($ManifestMatch.Bucket)/$($ManifestMatch.Name))"
            'Recipes'     = ($matching | ForEach-Object { "recipe/$($_.Key)" }) -join ', '
            'Description' = $package.Description
            'Version'     = $package.Version
            'Homepage'    = $package.Homepage
            'License'     = $package.License
            'Download'    = $package.Url
            'SHA256'      = $package.Hash
            'Persist'     = $package.Persist -join ', '
        }
    }
}

function Get-AppDirectoryPackageDetails {
    param($Package)

    @{
        Title  = $Package.Name
        Fields = [ordered]@{
            'Source'      = 'PortableApps.com App Directory'
            'Description' = $Package.Description
            'App page'    = $Package.Url
        }
    }
}

function Find-AppDirectoryEntry {
    param([string]$Term)

    $query = $Term -replace '^portableapps/', ''
    Get-AppDirectoryCatalog | Where-Object { $_.Slug -eq $query -or $_.Name -eq $query }
}

function Show-AvailablePackage {
    param([string]$Term)

    if ($PortableApps -or $Term -match '^portableapps/') {
        $apps = @(Find-AppDirectoryEntry -Term $Term)
        if (-not $apps.Count) { Write-Warning "No PortableApps.com entry matches '$Term'. Use search -PortableApps to find the package."; return }
        foreach ($app in $apps) { Write-PackageDetails -Details (Get-AppDirectoryPackageDetails -Package $app) }
        return
    }
    if ($Term -match '^recipe/(?<key>[^/]+)$') {
        $recipe = Get-Recipe -Name $Matches.key
        if (-not $recipe) { throw "No recipe matches '$Term'." }
        Write-PackageDetails -Details (Get-RecipeDetails -Recipe $recipe)
        return
    }
    if ($Term.Contains('/') -or $Bucket) {
        $source = if ($Bucket -and -not $Term.Contains('/')) { "$Bucket/$Term" } else { $Term }
        Write-PackageDetails -Details (Get-ScoopPackageDetails -ManifestMatch (Select-ScoopManifest -Term $source))
        return
    }

    $recipe = Get-Recipe -Name $Term
    $manifests = @()
    $apps = @()
    try {
        $index = Get-BucketIndex -CachePath (Join-Path $CacheDir 'buckets.json') -Config $script:Cfg `
                     -MaxAgeHours $bucketCacheHrs -Force:$Refresh -TimeoutSec $TimeoutSec
        $manifests = @($index | Where-Object Name -eq $Term)
    } catch { Write-Warning "Could not look up Scoop manifests: $($_.Exception.Message)" }
    try {
        $apps = @(Get-AppDirectoryCatalog | Where-Object { $_.Slug -eq $Term -or $_.Name -eq $Term })
    } catch { Write-Warning "Could not look up the PortableApps.com App Directory: $($_.Exception.Message)" }

    $count = $manifests.Count + $apps.Count + [int][bool]$recipe
    if ($count -gt 1) {
        Write-Head "Several packages match '$Term'"
        if ($recipe) { Write-Host "  $script:CommandName show recipe/$($recipe.Key)" }
        foreach ($match in $manifests) { Write-Host "  $script:CommandName show $($match.Bucket)/$($match.Name)" }
        foreach ($app in $apps) { Write-Host "  $script:CommandName show $($app.Slug) -PortableApps" }
    } elseif ($recipe) { Write-PackageDetails -Details (Get-RecipeDetails -Recipe $recipe) }
    elseif ($manifests.Count) { Write-PackageDetails -Details (Get-ScoopPackageDetails -ManifestMatch $manifests[0]) }
    elseif ($apps.Count) { Write-PackageDetails -Details (Get-AppDirectoryPackageDetails -Package $apps[0]) }
    else { Write-Warning "No installed app or exact package match for '$Term'. Use search '$Term'." }
}

function Invoke-Show {
    param($Manifest, [string]$Root)
    if (-not $Name) { throw "show needs an app or package name, e.g. $script:CommandName show Main/git" }
    if ($PortableApps -and $Bucket) { throw 'Choose either -PortableApps or -Bucket.' }

    $portableFolders = $null
    foreach ($n in $Name) {
        if ($PortableApps -or $Bucket -or $n.Contains('/')) {
            Show-AvailablePackage -Term $n
            continue
        }
        $entry = Get-ManagedApp -Manifest $Manifest -Id $n
        if (-not $entry) {
            if ($null -eq $portableFolders) {
                $portableFolders = @(Get-AppInventory -Manifest $Manifest -Root $Root |
                    Where-Object Manager -eq 'PortableApps.com')
            }
            $folders = @($portableFolders | Where-Object Id -eq $n)
            $packages = if ($folders.Count) {
                $folders | ForEach-Object { Get-InstalledPortableAppsPackage -Folder $_.Directory }
            } else {
                $portableFolders | ForEach-Object { Get-InstalledPortableAppsPackage -Folder $_.Directory } |
                    Where-Object AppId -eq $n
            }
            if ($packages) {
                foreach ($packageInfo in $packages) { Write-InstalledPortableAppsDetails -Package $packageInfo }
            } else {
                Show-AvailablePackage -Term $n
            }
            continue
        }

        $row = Get-AppRow -Entry $entry -Root $Root -Online
        Write-Head $row.Name

        $recipe = Get-LinkedRecipe -Entry $entry
        $keeps = (Get-PreserveList -Entry $entry -Upstream $row.Upstream) -join ', '
        $keepsFrom = Get-SettingOrigin -Entry $entry -Field 'preserve'
        if (-not $keepsFrom -and $keeps) { $keepsFrom = 'upstream persist' }

        $pairs = [ordered]@{
            'Id'        = $row.App
            'Folder'    = $row.AppDir
            'Recipe'    = if ($recipe) { "$($recipe.Key)  [$($recipe.Origin)]" }
                          elseif (Get-Prop $entry 'recipe') { "$(Get-Prop $entry 'recipe')  [missing]" }
                          else { '(none)' }
            'Installed' = "$(if ($row.Installed) { $row.Installed } else { '(unknown)' })  [$($row.InstalledFrom)]"
            'Upstream'  = "$(if ($row.Latest) { $row.Latest } else { '(unresolved)' })  [$($row.Upstream.Origin)]"
            'Status'    = $row.Status
            'Provider'  = $row.Provider
            'Download'  = if ($row.Upstream.Url) { $row.Upstream.Url } else { '(none)' }
            'SHA256'    = if ($row.Upstream.Hash) { $row.Upstream.Hash } else { '(not published)' }
            'Preserves' = if ($keeps) { "$keeps  [$keepsFrom]" } else { '(nothing)' }
        }
        foreach ($k in $pairs.Keys) {
            Write-Host ("    {0}  " -f $k.PadRight(11)) -NoNewline -ForegroundColor DarkGray
            Write-Host $pairs[$k]
        }
        if ($row.Detail) {
            Write-Host '    Problem      ' -NoNewline -ForegroundColor DarkGray
            Write-Host $row.Detail -ForegroundColor Yellow
        }
        if ($row.Notes) {
            Write-Host ''
            Write-Host "    $($row.Notes)" -ForegroundColor DarkGray
        }
        if (-not (Get-Prop $entry 'recipe') -and -not (Test-SelfEntry $entry)) {
            $available = Find-RecipeForEntry -Entry $entry
            if ($available) {
                Write-Host ''
                Write-Host "    a recommended portable setup is available: $script:CommandName adopt '$($row.App)'" -ForegroundColor Cyan
            }
        }
        Write-Host ''
    }
}

function Show-Inference {
    param($Inferred, [string]$Url)
    Write-Host "    url        $Url" -ForegroundColor DarkGray
    Write-Host "    rule       $($Inferred.Rule)"
    Write-Host "    provider   $($Inferred.Provider)"
    if ($Inferred.DetectedVersion) {
        Write-Host "    version    $($Inferred.DetectedVersion)  (matched '$($Inferred.VersionPattern)')"
    }
    Write-Host '    source'
    foreach ($p in $Inferred.Source.PSObject.Properties) {
        Write-Host ("      {0}  " -f $p.Name.PadRight(16)) -NoNewline -ForegroundColor DarkGray
        Write-Host $p.Value
    }
    foreach ($w in @($Inferred.Warnings)) {
        Write-Host "    ! $w" -ForegroundColor Yellow
    }
}

function Invoke-Explain {
    if (-not $Name) { throw "explain needs a download URL, e.g. $script:CommandName explain https://example.com/app-1.2.3.zip" }
    $url = $Name[0]

    Write-Head 'inferred source'
    $inferred = Resolve-SourceFromUrl -Url $url -Config $script:Cfg -WatchUrl $WatchUrl
    if ($VersionPattern) {
        $inferred.Source | Add-Member -NotePropertyName 'versionPattern' -NotePropertyValue $VersionPattern -Force
        $inferred.Warnings = @()
    }
    Show-Inference -Inferred $inferred -Url $url

    Write-Host ''
    Write-Host '    live check:' -ForegroundColor DarkGray
    $probe = Resolve-Upstream -Entry ([pscustomobject]@{ provider = $inferred.Provider; source = $inferred.Source })
    if ($probe.Version) {
        Write-Host "      resolves to $($probe.Version)" -ForegroundColor Green
        Write-Host "      $($probe.Url)" -ForegroundColor DarkGray
    } else {
        Write-Host "      failed: $($probe.Error)" -ForegroundColor Red
        Write-Host '      supply -WatchUrl and/or -VersionPattern, or add a host rule to config.json' -ForegroundColor DarkGray
    }
    Write-Host ''
}

function Test-InstallDestination {
    param($Manifest, [string]$Root, [string]$AppId, [string]$Source, $Recipe, $PackageMatch)

    $destination = Join-Path $Root $AppId
    if (-not (Test-Path -LiteralPath $destination)) {
        if (Get-ManagedApp -Manifest $Manifest -Id $AppId) {
            throw "'$AppId' is already managed. Run $script:CommandName update '$AppId'."
        }
        return $true
    }
    Write-Warning "The destination already exists: $destination. Reviewing it for adoption."
    if ($Package -or $PackageVersion) {
        Write-Host "    After adoption, use update '$AppId' -Package <path> to import a guided package."
    }
    Invoke-Adopt -Manifest $Manifest -Root $Root -AppId $AppId -Source $Source -Recipe $Recipe -PackageMatch $PackageMatch
    return $false
}

function Invoke-InstallFromUrl {
    param($Manifest, [string]$Root, [string]$Url)

    $appId = if ($Id) { $Id } else {
        # Strip the version and extension off the filename for a reasonable default folder name.
        $base = [IO.Path]::GetFileNameWithoutExtension((Get-DownloadFileName $Url))
        ($base -replace '[-_.]?\d+([._-]\d+)*.*$', '') -replace '[^A-Za-z0-9._-]', ''
    }
    if (-not $appId) { throw 'Could not derive a folder name from the URL; pass -Id.' }
    if (-not (Test-InstallDestination -Manifest $Manifest -Root $Root -AppId $appId -Source $Url)) { return }

    $built = New-AppEntryFromUrl -Url $Url -Id $appId -Config $script:Cfg -DisplayName $DisplayName `
                 -WatchUrl $WatchUrl -VersionPattern $VersionPattern -Preserve $Preserve
    if ($Category) { $built.Entry | Add-Member -NotePropertyName 'category' -NotePropertyValue $Category -Force }
    if ($SelfManaged) { $built.Entry | Add-Member -NotePropertyName 'selfManaged' -NotePropertyValue $true -Force }

    Write-Head "install $appId (from url)"
    Show-Inference -Inferred $built.Inferred -Url $Url
    Write-Host ''

    $up = Resolve-Upstream -Entry $built.Entry
    if (-not $up.Version) {
        Write-Host "    update detection failed: $($up.Error)" -ForegroundColor Yellow
        Write-Host '    the app can still be installed from this exact URL, but updates will not be tracked.' -ForegroundColor DarkGray
        $up = [pscustomobject]@{
            Version = if ($built.Inferred.DetectedVersion) { $built.Inferred.DetectedVersion } else { '0' }
            Url = $Url; Hash = $null; Persist = @(); Origin = 'literal url'; Error = ''
        }
    } else {
        Write-Host "    resolves to $($up.Version)" -ForegroundColor Green
    }
    Write-Host "    into  $(Join-Path $Root $appId)"
    Write-Host ''

    if ($DryRun) { Write-Host '    -DryRun: nothing written.' -ForegroundColor DarkGray; Write-Host ''; return }
    if (-not (Confirm-Action 'Proceed?' -DefaultYes)) { return }

    $result = Invoke-AppInstall -Entry $built.Entry -Upstream $up -Root $Root
    $null = Add-ManagedApp -Manifest $Manifest -Entry $built.Entry
    Save-AppManifest -Manifest $Manifest -Path $ManifestPath

    Write-Host ''
    Write-Host "    installed $appId $($result.Version)" -ForegroundColor Green
    Write-Host "    registered in $ManifestPath" -ForegroundColor DarkGray
    Write-MenuRefreshHint
    try { Add-AppExecutableToPath -Entry $built.Entry -Root $Root -Prompt }
    catch { Write-Warning "Could not add $appId to PATH: $($_.Exception.Message)" }
    Write-Host ''
}

function Write-PreserveSummary {
    <#
        Says what an install will keep across updates, and where that rule came from. Scoop's
        persist list describes a Scoop install, so it's reported as something to check.
    #>
    param($Entry, $Upstream)
    # No @() wrap - Get-PreserveList already returns an array, and re-wrapping would nest it.
    $keep = Get-PreserveList -Entry $Entry -Upstream $Upstream
    $origin = Get-SettingOrigin -Entry $Entry -Field 'preserve'
    if ($keep.Count -eq 0 -and (Get-LinkedRecipe -Entry $Entry)) {
        Write-Host '    keeps nothing across updates; its recipe has nothing to keep in the app folder.'
    } elseif ($keep.Count -eq 0) {
        Write-Host '    keeps nothing across updates. If the app stores settings in its folder, pass -Preserve <folder>.' -ForegroundColor Yellow
    } elseif ($origin -eq 'apps.json') {
        Write-Host "    keeps  $($keep -join ', ')  (from app settings)"
    } elseif ($origin) {
        Write-Host "    keeps  $($keep -join ', ')  (from the $origin)"
    } else {
        Write-Host "    keeps  $($keep -join ', ')  (from the Scoop manifest's persist list)"
        Write-Host '    that list describes a Scoop install; check it covers where the app keeps its settings.' -ForegroundColor DarkGray
    }
}

function Write-GuidedInstructions {
    param($Entry, [string]$InstallRecipe)
    $effective = Get-EffectiveEntry $Entry
    $source = Get-Prop $effective 'source'
    $url = Get-Prop $source 'guideUrl'
    if ($url) { Write-Host "    Download page: $url" -ForegroundColor Cyan }
    $action = if ($InstallRecipe) { "install $InstallRecipe" } else { "update $($Entry.id)" }
    Write-Host "    To import a portable package: $script:CommandName $action -Package <path> [-PackageVersion <version>]" -ForegroundColor Gray
}

function Get-GuidedPackage {
    param($Entry, [string]$AppDir, [string]$PackagePath, [string]$Version, [string]$StagingDir, [string]$SevenZip)
    if (-not $PackagePath) { throw 'Pass -Package <path>.' }
    if ($Version -and $Version -notmatch '^\d+(\.\d+)+$') { throw 'PackageVersion must be a numeric dotted version.' }
    $path = (Get-Item -LiteralPath $PackagePath -ErrorAction Stop).FullName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Pass a package file to -Package.' }
    if ($path.StartsWith(([IO.Path]::GetFullPath($AppDir).TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The package must be outside the app folder being replaced.'
    }

    $extracted = Expand-Package -ArchivePath $path -DestinationDir $StagingDir -SevenZip $SevenZip -StrictExtraction
    $payload = Resolve-PayloadRoot -Dir $extracted
    $exe = Get-Prop $Entry 'exe'
    $required = [string](Get-Prop (Get-Prop $Entry 'source') 'requiredFiles' '')
    $files = @(@($exe) + ($required -split '\|') | Where-Object { $_ } | Select-Object -Unique)
    if ($files.Count -eq 0) { throw 'A guided package needs an exe or source.requiredFiles to identify its payload.' }
    $rootPrefix = [IO.Path]::GetFullPath($payload).TrimEnd('\') + '\'
    foreach ($file in $files) {
        $target = [IO.Path]::GetFullPath((Join-Path $payload $file))
        if ([IO.Path]::IsPathRooted($file) -or -not $target.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Expected file '$file' must be relative to the payload root."
        }
        if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
            throw "The package is missing '$file' in its payload root."
        }
    }

    $versionSource = 'provided by you'
    if (-not $Version) {
        if ($exe) {
            $Version = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $payload $exe)).ProductVersion
        }
        if ($Version -notmatch '^\d+(\.\d+)+$') { throw 'No numeric product version found. Supply -PackageVersion <version>.' }
        $versionSource = 'executable product version'
    }
    return [pscustomobject]@{
        Path = $path; Payload = $payload; Version = $Version; VersionSource = $versionSource
        Url = $null; Hash = $null; Persist = @(); Origin = 'guided'
    }
}

function Write-LostPreserveWarning {
    param($Entry, $Upstream, [string]$AppDir)
    $lost = @(Get-LostPreservePaths -Entry $Entry -Upstream $Upstream -AppDir $AppDir)
    if ($lost.Count -gt 0) {
        Write-Host "    ! no longer kept across updates: $($lost -join ', ')" -ForegroundColor Yellow
        if ($NoBackup) {
            Write-Host '      updating will replace these paths without a backup.' -ForegroundColor Yellow
        } else {
            Write-Host '      the pre-update backup will keep a copy.' -ForegroundColor DarkGray
        }
    }
}

function Invoke-GuidedPackageInstall {
    param($Entry, [string]$Root, [string]$PackagePath, [string]$Version, [switch]$IsUpdate)
    $effective = Get-EffectiveEntry $Entry
    if ((Get-Prop $effective 'provider') -ne 'guided') { throw 'Local package import is only available for guided sources.' }
    $appDir = Get-AppFolder -Entry $Entry -Root $Root
    if (-not $IsUpdate -and (Test-Path -LiteralPath $appDir)) {
        throw "The destination already exists: $appDir. Use adopt to register the existing folder."
    }
    $replaceExisting = $IsUpdate -and (Test-Path -LiteralPath $appDir -PathType Container)
    $stagingDir = Join-Path ([IO.Path]::GetTempPath()) ('sideload-guided-' + [guid]::NewGuid())
    try {
        $sevenZip = Find-SevenZip -PortableAppsRoot $Root -SearchPaths $sevenZipPaths
        $prepared = Get-GuidedPackage -Entry $effective -AppDir $appDir -PackagePath $PackagePath -Version $Version -StagingDir $stagingDir -SevenZip $sevenZip
        Write-Host "    package  $($prepared.Path)"
        Write-Host "    version  $($prepared.Version) ($($prepared.VersionSource))"
        Write-PreserveSummary -Entry $Entry -Upstream $prepared
        if ($replaceExisting) {
            Write-LostPreserveWarning -Entry $Entry -Upstream $prepared -AppDir $appDir
            $backupNotice = if ($NoBackup) { 'no backup will be made' } else { 'the backup contains the old folder' }
            Write-Host "    All other existing app-folder files will be replaced; $backupNotice." -ForegroundColor Yellow
        }
        if ($DryRun) { Write-Host '    -DryRun: nothing installed.' -ForegroundColor DarkGray; return $null }
        if (-not (Confirm-Action "Install this package for $($Entry.id)?")) { return $null }
        if ($replaceExisting) {
            $process = Get-AppProcessName -Entry $effective -AppDir $appDir
            if (-not (Wait-AppClosed -ProcessName $process -Label $Entry.id)) { return $null }
        }
        return Invoke-AppInstall -Entry $Entry -Upstream $prepared -Root $Root -IsUpdate:$replaceExisting -PreparedPayload $prepared.Payload
    } finally {
        if (Test-Path -LiteralPath $stagingDir) {
            Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction Stop
        }
    }
}

function Invoke-InstallFromRecipe {
    param($Manifest, [string]$Root, $Recipe)

    $display = Get-Prop $Recipe.Data 'name' $Recipe.Key
    $appId = if ($Id) { $Id } else { $display -replace '[^A-Za-z0-9._-]', '' }
    if (-not $appId) { $appId = $Recipe.Key }
    if (-not (Test-InstallDestination -Manifest $Manifest -Root $Root -AppId $appId -Recipe $Recipe)) { return }

    # The entry keeps only the link and the user's own overrides; the recipe supplies the rest.
    $entry = [pscustomobject]@{ id = $appId; recipe = $Recipe.Key }
    if ($DisplayName) { $entry | Add-Member -NotePropertyName 'name' -NotePropertyValue $DisplayName }
    if ($Category)    { $entry | Add-Member -NotePropertyName 'category' -NotePropertyValue $Category }
    if ($SelfManaged) { $entry | Add-Member -NotePropertyName 'selfManaged' -NotePropertyValue $true }
    if ($Preserve)    { $entry | Add-Member -NotePropertyName 'preserve' -NotePropertyValue ([string[]]$Preserve) }

    $effective = Get-EffectiveEntry $entry
    if ((Get-Prop $effective 'provider') -eq 'guided') {
        Write-Head "install $appId"
        if (-not $Package -and -not $PackageVersion) {
            Write-GuidedInstructions -Entry $entry -InstallRecipe $Recipe.Key
            return
        }
        $result = Invoke-GuidedPackageInstall -Entry $entry -Root $Root -PackagePath $Package -Version $PackageVersion
        if (-not $result) { return }
    } else {
        if ($Package -or $PackageVersion) { throw 'Package options require a guided recipe.' }
        $up = Resolve-Upstream -Entry $effective
        if (-not $up.Version) { throw "Could not resolve a version for recipe '$($Recipe.Key)': $($up.Error)" }

        Write-Head "install $appId $($up.Version)"
        Write-Host "    recipe $($Recipe.Key)  ($($Recipe.Origin))"
        Write-Host "    from  $($up.Origin)"
        Write-Host "    into  $(Join-Path $Root $appId)"
        Write-Host "    url   $($up.Url)" -ForegroundColor DarkGray
        Write-PreserveSummary -Entry $entry -Upstream $up
        Write-Host ''

        if ($DryRun) { Write-Host '    -DryRun: nothing written.' -ForegroundColor DarkGray; Write-Host ''; return }
        if (-not (Confirm-Action 'Proceed?' -DefaultYes)) { return }

        $result = Invoke-AppInstall -Entry $entry -Upstream $up -Root $Root
    }
    $null = Add-ManagedApp -Manifest $Manifest -Entry $entry
    Save-AppManifest -Manifest $Manifest -Path $ManifestPath

    Write-Host ''
    Write-Host "    installed $appId $($result.Version)" -ForegroundColor Green
    Write-Host "    registered in $ManifestPath" -ForegroundColor DarkGray
    Write-MenuRefreshHint

    # A fresh install starts with empty data folders. Offer to bring in settings from a normal
    # install before the first launch.
    $null = Invoke-PendingMigrations -Entry $entry -Recipe $Recipe -Root $Root

    try { Add-AppExecutableToPath -Entry $effective -Root $Root -Prompt }
    catch { Write-Warning "Could not add $appId to PATH: $($_.Exception.Message)" }
    Write-Host ''
}

function Invoke-Install {
    param($Manifest, [string]$Root)
    if (-not $Name) { throw "install needs a name or URL, e.g. $script:CommandName install orcaslicer" }
    $term = $Name[0]

    if ($PortableApps -or $term -match '^portableapps/') {
        if ($Bucket) { throw 'Choose either PortableApps.com or a Scoop bucket.' }
        $apps = @(Find-AppDirectoryEntry -Term $term)
        if (-not $apps.Count) { throw "No PortableApps.com listing matches '$term'. Use search -PortableApps to find the package." }
        if ($apps.Count -gt 1) { throw "Several PortableApps.com listings match '$term'. Choose one from interactive search." }
        Invoke-InstallPortableAppsPackage -Root $Root -Listing $apps[0]
        return
    }

    if ($term -match '^https?://') {
        if ($Package -or $PackageVersion) { throw 'Package options require a guided recipe.' }
        Invoke-InstallFromUrl -Manifest $Manifest -Root $Root -Url $term
        return
    }

    # A recipe with this exact name wins over bucket search, unless -Bucket asks for a bucket.
    $recipe = if (-not $Bucket) { Get-Recipe -Name $term } else { $null }
    if ($recipe) {
        Invoke-InstallFromRecipe -Manifest $Manifest -Root $Root -Recipe $recipe
        return
    }
    if ($Package -or $PackageVersion) { throw 'Package options require a guided recipe.' }

    $chosen = Select-ScoopManifest -Term $term
    if (-not $chosen) { return }
    Invoke-InstallFromManifest -Manifest $Manifest -Root $Root -Chosen $chosen
}

function Invoke-InstallPortableAppsPackage {
    param([string]$Root, $Listing)

    if ($Id -or $PackageVersion) { throw 'The official installer supplies the app ID and version.' }
    $installer = Get-PortableAppsInstallerInfo -Package $Listing -TimeoutSec $TimeoutSec
    $existing = @(Get-ChildItem -LiteralPath $Root -Directory | ForEach-Object {
        Get-InstalledPortableAppsPackage -Folder $_.FullName
    } | Where-Object AppId -eq $installer.AppId)
    if ($existing.Count -or (Test-Path -LiteralPath (Join-Path $Root $installer.AppId))) {
        throw "'$($installer.AppId)' already has an app folder here. Use the PortableApps.com Platform to update installed packages."
    }

    Write-Head "install $($Listing.Name) $($installer.Version)"
    Write-Host "    installer  $($installer.FileName)"
    Write-Host "    into       $Root"
    Write-Host "    SHA256     $($installer.Sha256)"
    Write-Host "    app page   $($Listing.Url)"
    $localPath = if ($Package) {
        $localFile = Get-Item -LiteralPath $Package
        if ($localFile.PSIsContainer -or $localFile.Extension -ne '.exe') { throw 'Supply the downloaded .paf.exe with -Package.' }
        if ((Get-FileHash -LiteralPath $localFile.FullName -Algorithm SHA256).Hash -ne $installer.Sha256) {
            throw 'The supplied installer does not match the SHA-256 published for this listing.'
        }
        $localFile.FullName
    }
    if ($localPath) { Write-Host "    package    $localPath" }
    if ($DryRun) { Write-Host '    -DryRun: installer was not launched.' -ForegroundColor DarkGray; return }
    if (-not (Confirm-Action 'Run the official PortableApps installer?')) { return }

    if (-not $localPath) {
        $downloadUrl = Get-PortableAppsInstallerUrl -Installer $installer -TimeoutSec $TimeoutSec
        $localPath = Invoke-PackageDownload -Url $downloadUrl -CacheDir (Join-Path $CacheDir "portableapps\$($installer.Sha256)") `
                         -ExpectedSha256 $installer.Sha256 -TimeoutSec $dlTimeoutSec
    }

    # /DESTINATION accepts the parent directory with a trailing backslash. The PAF installer
    # appends its own package folder and presents the normal wizard.
    $destination = '/DESTINATION="{0}\"' -f $Root.TrimEnd('\')
    $process = Start-Process -FilePath $localPath -ArgumentList $destination -PassThru
    try {
        # The installer can launch the installed app when it exits.
        $process.WaitForExit()
        $exitCode = $process.ExitCode
    } finally {
        $process.Dispose()
    }
    if ($exitCode -ne 0) {
        Write-Warning "The installer exited with code $exitCode. Installation was not confirmed."
        return
    }

    $installed = Get-ChildItem -LiteralPath $Root -Directory | ForEach-Object {
        Get-InstalledPortableAppsPackage -Folder $_.FullName
    } | Where-Object AppId -eq $installer.AppId | Select-Object -First 1
    if ($installed) {
        Write-Host "    installed $($installed.Name) $($installed.DisplayVersion) in $($installed.Folder)" -ForegroundColor Green
        Write-MenuRefreshHint
    } else {
        Write-Warning "The installer finished, but '$($installer.AppId)' was not found in $Root. Check the destination shown by the installer."
    }
}

function Invoke-InstallFromManifest {
    param($Manifest, [string]$Root, $Chosen)

    if ($Package -or $PackageVersion) { throw 'Package options require a guided recipe.' }
    $appId = if ($Id) { $Id } else { $chosen.Name }
    if (-not (Test-InstallDestination -Manifest $Manifest -Root $Root -AppId $appId -PackageMatch $chosen)) { return }

    $entry = [pscustomobject]@{
        id       = $appId
        name     = $chosen.Name
        provider = 'scoop'
        source   = [pscustomobject]@{ bucket = $chosen.Bucket; manifest = $chosen.Name }
    }
    if ($Category) { $entry | Add-Member -NotePropertyName 'category' -NotePropertyValue $Category }
    if ($SelfManaged) { $entry | Add-Member -NotePropertyName 'selfManaged' -NotePropertyValue $true }
    if ($Preserve) { $entry | Add-Member -NotePropertyName 'preserve' -NotePropertyValue ([string[]]$Preserve) }

    $up = Resolve-Upstream -Entry $entry
    if (-not $up.Version) { throw "Could not resolve a version for '$($chosen.Name)': $($up.Error)" }

    Write-Head "install $appId $($up.Version)"
    Write-Host "    from  $($up.Origin)"
    Write-Host "    into  $(Join-Path $Root $appId)"
    Write-Host "    url   $($up.Url)" -ForegroundColor DarkGray
    Write-PreserveSummary -Entry $entry -Upstream $up
    Write-Host ''

    if ($DryRun) { Write-Host '    -DryRun: nothing written.' -ForegroundColor DarkGray; Write-Host ''; return }
    if (-not (Confirm-Action 'Proceed?' -DefaultYes)) { return }

    $result = Invoke-AppInstall -Entry $entry -Upstream $up -Root $Root
    $null = Add-ManagedApp -Manifest $Manifest -Entry $entry
    Save-AppManifest -Manifest $Manifest -Path $ManifestPath

    Write-Host ''
    Write-Host "    installed $appId $($result.Version)" -ForegroundColor Green
    Write-Host "    registered in $ManifestPath" -ForegroundColor DarkGray
    Write-MenuRefreshHint
    try { Add-AppExecutableToPath -Entry $entry -Root $Root -Prompt }
    catch { Write-Warning "Could not add $appId to PATH: $($_.Exception.Message)" }
    Write-Host ''
}

function Invoke-Path {
    param($Manifest, [string]$Root)
    if (-not $Name) { throw "path needs an installed app id, e.g. $script:CommandName path OrcaSlicer" }

    foreach ($id in $Name) {
        $entry = Get-ManagedApp -Manifest $Manifest -Id $id
        if (-not $entry) {
            $entry = [pscustomobject]@{ id = $id; name = $id; provider = 'portableapps' }
        }
        $entry = Get-EffectiveEntry $entry
        Write-Head "path $id"
        if ($Remove) {
            Remove-AppPathEntries -Entry $entry -Root $Root -Paths $Path
        } else {
            Add-AppPathEntries -Entry $entry -Root $Root -Paths $Path
        }
        Write-Host ''
    }
}

function Invoke-UnmanagedAppReview {
    param($Manifest, $Inventory)

    $ignored = @(Get-Prop $Manifest 'ignoredUnmanaged')
    $apps = @($Inventory | Where-Object {
        $_.Manager -eq 'Unmanaged' -and ($Name -or $ignored -notcontains $_.Id)
    } | Sort-Object Id)
    if ($apps.Count -eq 0) { return }

    Write-Head "Unmanaged apps ($($apps.Count))"
    if ($DryRun -or $Yes) {
        foreach ($app in $apps) { Write-Host "  $($app.Id)" }
        Write-Host "  Run '$script:CommandName update' interactively to review these apps." -ForegroundColor DarkGray
        return
    }

    Write-Host '  Adopt an app to let PortableSideloader manage its updates.' -ForegroundColor DarkGray
    Write-Host ''
    foreach ($app in $apps) {
        Write-Host "  $($app.Id)" -ForegroundColor Yellow
        Write-Host '    [A] Adopt app  [S] Skip for now  [I] Do not ask again  [Q] Skip remaining'
        $choice = ([string](Read-Host '    Choose an option [S]')).Trim()
        try {
            switch ($choice) {
                'Q' { return }
                'I' {
                    if ($ignored -notcontains $app.Id) {
                        $ignored = @($ignored | Where-Object { $_ }) + $app.Id
                        $Manifest | Add-Member -NotePropertyName ignoredUnmanaged -NotePropertyValue $ignored -Force
                        Save-AppManifest -Manifest $Manifest -Path $ManifestPath
                    }
                    Write-Host "    Ignored. Run update '$($app.Id)' to review it again." -ForegroundColor DarkGray
                }
                'A' { Invoke-UnmanagedAppSetup -Manifest $Manifest -App $app }
                { $_ -in '', 'S' } { }
                default { Write-Warning "Unknown option '$choice'. Skipping $($app.Id) for now." }
            }
        } catch {
            Write-Warning "Could not finish reviewing $($app.Id): $($_.Exception.Message)"
        }
        Write-Host ''
    }
}

function Invoke-UnmanagedAppSetup {
    param($Manifest, $App)

    $catalog = Get-AllRecipes
    $key = $App.Id -replace '[^a-zA-Z0-9]', ''
    $recipes = @($catalog.Values | Where-Object {
        $key -and (($_.Key -replace '[^a-zA-Z0-9]', '') -eq $key -or
            ((Get-Prop $_.Data 'name' '') -replace '[^a-zA-Z0-9]', '') -eq $key)
    } | Sort-Object Key)

    $recipe = $null
    $package = $null
    $index = $null
    $recommended = $null
    if ($recipes.Count -eq 1) {
        $recipe = $recipes[0]
        Write-Host "    Suggested setup: $(Get-Prop $recipe.Data 'name' $recipe.Key)"
        $recommended = 'R'
    } elseif ($recipes.Count -eq 0) {
        try {
            $index = Get-BucketIndex -CachePath (Join-Path $CacheDir 'buckets.json') -Config $script:Cfg `
                         -MaxAgeHours $bucketCacheHrs -Force:$Refresh -TimeoutSec $TimeoutSec
            $matchesByName = @($index | Where-Object { $_.Name -eq $App.Id -and (-not $Bucket -or $_.Bucket -eq $Bucket) })
            if ($matchesByName.Count -eq 1) {
                $package = $matchesByName[0]
                Write-Host "    Suggested download: $($package.Bucket)/$($package.Name)"
                $recommended = 'M'
            }
        } catch {
            Write-Verbose "Could not look up a suggested download: $_"
        }
    }

    if ($recommended) {
        $answer = ([string](Read-Host '    [Enter] Review this source  [C] Choose another source  [S] Skip')).Trim()
        if (-not $answer) {
            Register-UnmanagedApp -Manifest $Manifest -App $App -Choice $recommended -Recipe $recipe -PackageMatch $package
            return
        }
        if ($answer -ne 'C') { return }
    } else {
        Write-Host '    No single source found by folder name.'
    }

    if ($recipes.Count) { Write-Host "    Matching recipes: $($recipes.Key -join ', ')" }
    Write-Host '    [R] Recipe (known portable setup)  [M] Manifest (Scoop package)  [U] URL (direct download)'
    Write-Host '    Help: https://github.com/RubenFixit/portable-sideloader#apps-already-in-your-portableapps-folder' -ForegroundColor DarkGray
    $choice = ([string](Read-Host '    Choose a source or press Enter to skip')).Trim()
    if ($choice -in 'R', 'M', 'U') {
        Register-UnmanagedApp -Manifest $Manifest -App $App -Choice $choice -Index $index
    }
}

function Select-ScoopManifest {
    param([string]$Term, [string]$AppId, $Index)

    if (-not $Term) {
        $Term = ([string](Read-Host "    Manifest name or bucket/name [$AppId]")).Trim()
        if (-not $Term) { $Term = $AppId }
    }
    if ($Term.Contains('/')) {
        if ($Term -notmatch '^(?<bucket>[^/]+)/(?<name>[a-zA-Z0-9._-]+)$') {
            throw 'Enter a manifest in bucket/name form.'
        }
        if ($Bucket -and $Matches.bucket -ne $Bucket) { throw "The source '$Term' conflicts with -Bucket '$Bucket'." }
        return [pscustomobject]@{ Bucket = $Matches.bucket; Name = $Matches.name }
    }

    if ($null -eq $Index) {
        $Index = Get-BucketIndex -CachePath (Join-Path $CacheDir 'buckets.json') -Config $script:Cfg `
                     -MaxAgeHours $bucketCacheHrs -Force:$Refresh -TimeoutSec $TimeoutSec
    }
    $hits = Find-BucketManifest -Index $Index -Term ([WildcardPattern]::Escape($term)) -Bucket $Bucket
    $exact = @($hits | Where-Object Name -eq $term)
    if ($exact.Count) { $hits = $exact }
    if ($hits.Count -eq 0) { throw "No Scoop manifest matches '$term'. Try a manifest name or bucket/name." }
    if ($hits.Count -eq 1) { return $hits[0] }
    if ($DryRun -or $Yes) { throw "Multiple manifests match '$Term'. Specify bucket/name." }

    $shown = [Math]::Min($hits.Count, 10)
    for ($i = 0; $i -lt $shown; $i++) {
        Write-Host "    $($i + 1). $($hits[$i].Bucket)/$($hits[$i].Name)"
    }
    if ($hits.Count -gt $shown) { Write-Host '    Use bucket/name to select a match outside this list.' }
    $answer = Read-Host '    Choose a manifest number (blank to cancel)'
    if (-not $answer) { return }
    $number = 0
    if (-not [int]::TryParse($answer, [ref]$number) -or $number -lt 1 -or $number -gt $shown) {
        throw 'Choose one of the listed manifest numbers.'
    }
    return $hits[$number - 1]
}

function Read-UnmanagedPreservePaths {
    param([string]$Prompt)

    $paths = [string](Read-Host $Prompt)
    foreach ($path in $paths -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) {
        if ([IO.Path]::IsPathRooted($path) -or $path -match '(^|[\\/])\.\.?([\\/]|$)|[:*?]') {
            throw "Invalid relative preserve path: $path"
        }
        $path
    }
}

function Register-UnmanagedApp {
    param($Manifest, $App, [string]$Choice, $Recipe, $PackageMatch, $Index, [string]$Url)

    $upstream = $null
    $keep = @($Preserve | Where-Object { $_ })
    if ($Choice -eq 'R') {
        if (-not $Recipe) {
            $key = ([string](Read-Host '    Recipe name (blank to cancel)')).Trim()
            if (-not $key) { return }
            $Recipe = Get-Recipe -Name $key
            if (-not $Recipe) { throw "No recipe named '$key'." }
        }
        $entry = [pscustomobject]@{ id = $App.Id; recipe = $recipe.Key }
        Write-Host "    Recipe: $($recipe.Key) ($($recipe.Origin), $($recipe.Data.provider))"
    } elseif ($Choice -eq 'M') {
        $manifestMatch = if ($PackageMatch) { $PackageMatch } else { Select-ScoopManifest -AppId $App.Id -Index $Index }
        if (-not $manifestMatch) { return }
        $entry = [pscustomobject]@{
            id       = $App.Id
            name     = $manifestMatch.Name
            provider = 'scoop'
            source   = [pscustomobject]@{ bucket = $manifestMatch.Bucket; manifest = $manifestMatch.Name }
        }
        $upstream = Resolve-Upstream -Entry $entry
        if (-not $upstream.Version -or -not $upstream.Url) {
            $detail = if ($upstream.Error) { $upstream.Error } else { 'no download URL' }
            throw "Could not resolve $($manifestMatch.Bucket)/$($manifestMatch.Name): $detail"
        }
        Write-Host "    Manifest: $($manifestMatch.Bucket)/$($manifestMatch.Name) $($upstream.Version)"
        Write-Host "    Download: $($upstream.Url)"
        Write-PreserveSummary -Entry $entry -Upstream $upstream
        if (-not $keep.Count -and -not ($DryRun -or $Yes)) {
            $keep = @(Read-UnmanagedPreservePaths '    Additional paths to keep (relative, comma-separated, blank for none)')
        }
        if ($keep.Count) {
            $preserve = Get-PreserveList -Entry $entry -Upstream $upstream
            $keep = @($preserve + $keep | Select-Object -Unique)
        }
    } else {
        if (-not $Url) { $Url = ([string](Read-Host '    Direct portable download URL (blank to cancel)')).Trim() }
        if (-not $url) { return }
        $uri = $null
        if (-not [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -notin 'http', 'https') {
            throw 'Enter a direct HTTP or HTTPS download URL.'
        }
        if (-not $keep.Count -and -not ($DryRun -or $Yes)) {
            $keep = @(Read-UnmanagedPreservePaths '    Paths to keep (relative, comma-separated, blank for none)')
        }
        $built = New-AppEntryFromUrl -Url $url -Id $App.Id -Config $script:Cfg `
                     -WatchUrl $WatchUrl -VersionPattern $VersionPattern
        $entry = $built.Entry
        Show-Inference -Inferred $built.Inferred -Url $url
    }

    if ($DisplayName) { $entry | Add-Member -NotePropertyName name -NotePropertyValue $DisplayName -Force }
    if ($Category) { $entry | Add-Member -NotePropertyName category -NotePropertyValue $Category }
    if ($SelfManaged) { $entry | Add-Member -NotePropertyName selfManaged -NotePropertyValue $true }
    if ($keep.Count) { $entry | Add-Member -NotePropertyName preserve -NotePropertyValue $keep }
    if ($Choice -ne 'M' -or $keep.Count) {
        Write-PreserveSummary -Entry $entry -Upstream $upstream
    }
    if ($DryRun) { Write-Host '    -DryRun: nothing registered.' -ForegroundColor DarkGray; return }
    $action = if ($Command -eq 'update') { ' and check for updates' } else { '' }
    if (-not (Confirm-Action "Register '$($App.Id)'${action}?")) { return }
    $null = Add-ManagedApp -Manifest $Manifest -Entry $entry
    Save-AppManifest -Manifest $Manifest -Path $ManifestPath
    Write-Host '    Registered.' -ForegroundColor Green
}

function Invoke-Adopt {
    param($Manifest, [string]$Root, [string]$AppId, [string]$Source, $Recipe, $PackageMatch)

    if (-not $AppId -or $AppId -in '.', '..' -or $AppId -match '[\\/:]') {
        throw "Specify an existing folder name, e.g. $script:CommandName adopt git Main/git."
    }
    $path = Join-Path $Root $AppId
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        throw "Folder '$AppId' was not found. Use install to add a new app."
    }
    $folder = Get-Item -LiteralPath $path
    $app = [pscustomobject]@{ Id = $folder.Name }
    $entry = Get-ManagedApp -Manifest $Manifest -Id $app.Id
    if ($entry -and (Test-SelfEntry $entry)) { throw "'$AppId' is PortableSideloader itself." }
    if ($app.Id -in 'CommonFiles', 'PortableApps.com' -or
        (-not $entry -and (Test-Path -LiteralPath (Join-Path $path 'App\AppInfo\appinfo.ini') -PathType Leaf))) {
        throw "'$AppId' belongs to the PortableApps.com Platform."
    }

    $isUrl = $Source -match '^https?://'
    if ($Source -and -not ($isUrl -or $Source.Contains('/') -or $Bucket)) { $Recipe = Get-Recipe -Name $Source }
    Write-Head "adopt $($app.Id)"
    if ($entry) {
        if ($PackageMatch -or ($Source -and -not $Recipe)) {
            throw "'$AppId' is already managed. Run $script:CommandName update '$AppId', or specify a recipe to apply."
        }
        Invoke-AdoptRecipe -Manifest $Manifest -Root $Root -Entry $entry -Recipe $Recipe
    } elseif ($Recipe) {
        Register-UnmanagedApp -Manifest $Manifest -App $app -Choice R -Recipe $Recipe
    } elseif ($isUrl) {
        Register-UnmanagedApp -Manifest $Manifest -App $app -Choice U -Url $Source
    } elseif ($Source -or $PackageMatch) {
        if (-not $PackageMatch) { $PackageMatch = Select-ScoopManifest -Term $Source }
        if ($PackageMatch) { Register-UnmanagedApp -Manifest $Manifest -App $app -Choice M -PackageMatch $PackageMatch }
    } elseif ($DryRun -or $Yes) {
        throw 'Specify a source when using -DryRun or -Yes to adopt an unmanaged app.'
    } else {
        Invoke-UnmanagedAppSetup -Manifest $Manifest -App $app
    }
}

function Invoke-Update {
    param($Manifest, [string]$Root)

    if ($Package -or $PackageVersion) {
        if (-not $Name -or $Name.Count -ne 1) { throw 'Package import requires exactly one app id.' }
        $entry = Get-ManagedApp -Manifest $Manifest -Id $Name[0]
        if (-not $entry) { throw "'$($Name[0])' is not managed." }
        Write-Head "import package for $($Name[0])"
        $result = Invoke-GuidedPackageInstall -Entry $entry -Root $Root -PackagePath $Package -Version $PackageVersion -IsUpdate
        if ($result) {
            Write-Host "    updated to $($result.Version)" -ForegroundColor Green
            if ($result.RenamedExe) { Write-Warning "Executable renamed: $($result.RenamedExe). Re-run categorize." }
        }
        return
    }

    $inventory = @(Get-AppInventory -Manifest $Manifest -Root $Root | Where-Object {
        -not $Name -or $Name -contains $_.Id
    })
    if ($Name -and $inventory.Count -eq 0) { throw 'No matching apps.' }
    Invoke-UnmanagedAppReview -Manifest $Manifest -Inventory $inventory
    foreach ($app in $inventory | Where-Object { $Name -and $_.Manager -eq 'PortableApps.com' }) {
        Write-Host "  $($app.Id): check for updates in the PortableApps.com Platform."
    }
    $entries = @($Manifest.apps | Where-Object { -not $Name -or $Name -contains $_.id })
    if ($entries.Count -eq 0) {
        if ($inventory.Count -eq 0) { Write-Head "No apps found in $Root" }
        return
    }

    # Recipes first, so an app that takes one is checked with its new settings. Apps that don't
    # follow a recipe are offered a matching one; apps that do get any migration still pending.
    $offered = $false
    foreach ($e in $entries) {
        if (Test-SelfEntry $e) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $Root $e.id))) { continue }
        $linked = Get-LinkedRecipe -Entry $e
        if ($linked) {
            if (@(Get-PendingMigrations -Recipe $linked -AppDir (Join-Path $Root $e.id) -Id $e.id).Count -gt 0) {
                if (-not $offered) { Write-Head 'recommended portable setups'; $offered = $true }
                $null = Invoke-PendingMigrations -Entry $e -Recipe $linked -Root $Root
            }
            continue
        }
        if (Get-Prop $e 'recipe') { continue }   # follows a recipe that's missing; already warned
        $match = Find-RecipeForEntry -Entry $e
        if ($match) {
            if (-not $offered) { Write-Head 'recommended portable setups'; $offered = $true }
            $null = Invoke-RecipeOffer -Manifest $Manifest -Entry $e -Recipe $match -Root $Root
        }
    }
    if ($offered) { Write-Host '' }

    Write-Head "checking $($entries.Count) app(s) against upstream"

    $rows = New-Object System.Collections.Generic.List[object]
    $i = 0
    foreach ($e in $entries) {
        $i++
        Write-Progress -Activity 'Checking upstream versions' -Status $e.id `
            -PercentComplete ([int](100 * $i / $entries.Count))
        $rows.Add((Get-AppRow -Entry $e -Root $Root -Online))
    }
    Write-Progress -Activity 'Checking upstream versions' -Completed

    $state = @{}
    if (Test-Path -LiteralPath $StatePath) {
        try {
            (Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json).PSObject.Properties |
                ForEach-Object { $state[$_.Name] = $_.Value }
        } catch { Write-Warning "Ignoring unreadable state file: $StatePath" }
    }
    $now = (Get-Date).ToUniversalTime()

    $w = ($rows | ForEach-Object { $_.App.Length } | Measure-Object -Maximum).Maximum
    foreach ($r in $rows) {
        Write-Row -Row $r -Width $w
        if ($r.Latest) {
            $prior = Get-Prop $state $r.App
            $changed = if ($prior -and (Get-Prop $prior 'lastSeenVersion') -eq $r.Latest) {
                Get-Prop $prior 'lastChangedUtc' $now.ToString('o')
            } else { $now.ToString('o') }
            $state[$r.App] = [pscustomobject]@{
                lastSeenVersion = $r.Latest
                lastChangedUtc  = $changed
                lastCheckedUtc  = $now.ToString('o')
            }
            if ((New-TimeSpan -Start ([datetime]$changed) -End $now).TotalDays -gt $StaleDays) {
                Write-Host "      ^ upstream unchanged for over $StaleDays days - verify the rule still works" -ForegroundColor DarkYellow
            }
        }
    }

    try { $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $StatePath -Encoding UTF8 }
    catch { Write-Warning "Could not write state file: $($_.Exception.Message)" }

    Write-Host ''
    $summary = $rows | Group-Object Status | Sort-Object Name
    Write-Host '  ' -NoNewline
    foreach ($g in $summary) {
        Write-Host ("{0}: {1}   " -f $g.Name, $g.Count) -NoNewline -ForegroundColor $script:StatusColor[$g.Name]
    }
    Write-Host ''

    $missing = @($rows | Where-Object { $_.Status -eq 'MissingFolder' })
    $missingReinstalls = @()
    if ($missing.Count -gt 0) {
        Write-Host "  $($missing.Count) managed app folder(s) are missing." -ForegroundColor Yellow
        foreach ($r in $missing) {
            if ($r.Provider -eq 'guided') {
                Write-Host "    $($r.App) remains registered; restore its folder or import a portable package." -ForegroundColor Yellow
                Write-GuidedInstructions -Entry (Get-ManagedApp -Manifest $Manifest -Id $r.App)
                continue
            }
            if ($DryRun) {
                if ($r.Upstream.Url) {
                    Write-Host "    -DryRun: would ask to reinstall $($r.App); No would remove it from apps.json" -ForegroundColor DarkGray
                } else {
                    Write-Host "    -DryRun: would remove $($r.App) from apps.json (no download URL available)" -ForegroundColor DarkGray
                }
                continue
            }

            if (-not $confirmExternalRemoval) {
                $null = Remove-ManagedApp -Manifest $Manifest -Id $r.App
                Write-Host "    automatically removed $($r.App) from apps.json" -ForegroundColor DarkGray
            } elseif ($r.Upstream.Url -and (Confirm-Action "Reinstall missing $($r.App) and keep it in apps.json? (No removes it)" -DefaultYes)) {
                $missingReinstalls += $r
                Write-Host "    scheduled $($r.App) for reinstallation" -ForegroundColor DarkGray
            } else {
                $null = Remove-ManagedApp -Manifest $Manifest -Id $r.App
                Write-Host "    removed $($r.App) from apps.json" -ForegroundColor DarkGray
            }
        }

        if (-not $DryRun) {
            Save-AppManifest -Manifest $Manifest -Path $ManifestPath
            $entries = @($Manifest.apps)
        }
        Write-Host ''
    }

    $guidedUpdates = @($rows | Where-Object { $_.Provider -eq 'guided' -and $_.Status -eq 'UpdateAvailable' })
    foreach ($r in $guidedUpdates) {
        Write-Host ''
        Write-Host "  $($r.App): update available (version $($r.Latest))." -ForegroundColor Yellow
        Write-GuidedInstructions -Entry (Get-ManagedApp -Manifest $Manifest -Id $r.App)
    }
    $withUpdates = @($rows | Where-Object { $_.Status -eq 'UpdateAvailable' -and $_.Upstream.Url -and $_.Provider -ne 'guided' })
    $baselineOverwrites = @($rows | Where-Object {
        $_.Status -eq 'NoBaseline' -and $_.Provider -ne 'guided' -and $_.Upstream.Url -and
            ($Force -or (-not $_.Held -and -not $_.SelfManaged))
    })
    $heldBack        = @($withUpdates | Where-Object { $_.Held })
    $selfManagedBack = @($withUpdates | Where-Object { $_.SelfManaged -and -not $_.Held })
    if ($Force) {
        $actionable = @($withUpdates)
    } else {
        $actionable = @($withUpdates | Where-Object { -not $_.Held -and -not $_.SelfManaged })
    }
    $actionable = @($actionable) + @($baselineOverwrites)
    $actionable = @($actionable) + @($missingReinstalls)

    if ($heldBack.Count -gt 0 -and -not $Force) {
        Write-Host ''
        Write-Host "  $($heldBack.Count) held app(s) have updates and will be skipped: $(($heldBack | ForEach-Object { $_.App }) -join ', ')" -ForegroundColor Cyan
        Write-Host "  Use -Force to update them anyway, or 'unhold <app>' to stop holding." -ForegroundColor DarkGray
    }
    if ($selfManagedBack.Count -gt 0 -and -not $Force) {
        Write-Host ''
        Write-Host "  $($selfManagedBack.Count) self-managed app(s) have updates and will not be prompted: $(($selfManagedBack | ForEach-Object { $_.App }) -join ', ')" -ForegroundColor Cyan
        Write-Host "  These update themselves - once one has, run '$script:CommandName bump <app>' to record its new version, or -Force to let sideload.ps1 install it instead." -ForegroundColor DarkGray
    }
    if ($DryRun) {
        Write-Host ''
        Write-Host "  -DryRun: $($actionable.Count) app(s) could be updated. Nothing was modified." -ForegroundColor DarkGray
        Write-Host ''
        return
    }
    if ($actionable.Count -eq 0) {
        Write-Host ''
        if ($guidedUpdates.Count -gt 0) { Write-Host '  No automatic updates to apply.' -ForegroundColor DarkGray }
        else { Write-Host '  Nothing to update.' -ForegroundColor DarkGray }
        Write-Host ''
        return
    }

    Write-Host ''
    foreach ($r in $actionable) {
        $isBaselineOverwrite = $r.Status -eq 'NoBaseline'
        $isMissingReinstall = $r.Status -eq 'MissingFolder'
        Write-Host "  $($r.App)  $($r.Installed) -> $($r.Latest)" -ForegroundColor Yellow
        if (-not $isMissingReinstall) {
            Write-LostPreserveWarning -Entry (Get-ManagedApp -Manifest $Manifest -Id $r.App) -Upstream $r.Upstream -AppDir $r.AppDir
        }
        $prompt = if ($isMissingReinstall) {
            "Reinstall missing $($r.App)?"
        } elseif ($isBaselineOverwrite) {
            "No baseline for $($r.App). Replace its existing folder with $($r.Latest)?"
        } else {
            "Update $($r.App)?"
        }
        # Missing-folder entries were already confirmed in the reconciliation prompt.
        if (-not $isMissingReinstall -and -not (Confirm-Action $prompt -DefaultYes:$(-not $isBaselineOverwrite))) {
            Write-Host '    skipped' -ForegroundColor DarkGray
            continue
        }
        $entry = Get-ManagedApp -Manifest $Manifest -Id $r.App
        try {
            $result = Invoke-AppInstall -Entry $entry -Upstream $r.Upstream -Root $Root -IsUpdate
            if ($result.Staged) {
                Write-Host "    staged $($result.Version) - restart PortableSideloader to apply" -ForegroundColor Cyan
                Write-Host "    staged at: $($result.Staged)" -ForegroundColor DarkGray
                continue
            }
            Write-Host "    updated to $($result.Version)" -ForegroundColor Green
            if ($result.RenamedExe) {
                Write-Host "    ! executable renamed ($($result.RenamedExe))" -ForegroundColor Yellow
                Write-Host "      the Platform keys categories by exe name, so re-run 'categorize'" -ForegroundColor DarkGray
            }
        } catch {
            Write-Host "    FAILED: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
    Write-Host ''
}

function Invoke-Bump {
    <#
        Records a version in .sideload.json without downloading or touching a single program
        file. For an app that updates itself (mark it "selfManaged": true so `update` leaves it
        alone), this is how you tell sideload.ps1 the installed version has moved on - otherwise
        it keeps reporting the old baseline forever. With no version argument, it resolves the
        current upstream version and bumps to that.
    #>
    param($Manifest, [string]$Root)
    if (-not $Name) { throw "bump needs an app id, e.g. $script:CommandName bump OrcaSlicer 1.2.3" }

    $id = $Name[0]
    $entry = Get-ManagedApp -Manifest $Manifest -Id $id
    if (-not $entry) { throw "'$id' is not managed. Try: $script:CommandName ls" }
    if (Test-SelfEntry $entry) {
        throw "Cannot bump '$id' - portable-sideloader's own version comes from App\VERSION, not .sideload.json."
    }

    $appDir = Get-AppFolder -Entry $entry -Root $Root
    if (-not (Test-Path -LiteralPath $appDir)) { throw "'$id' folder not found: $appDir" }

    $version = if ($Name.Count -gt 1) { $Name[1] } else { $null }
    if (-not $version) {
        Write-Host '    no version given, checking upstream for the latest...' -ForegroundColor DarkGray
        $up = Resolve-Upstream -Entry $entry
        if (-not $up.Version) {
            throw "Could not resolve an upstream version to bump to: $($up.Error). Pass one explicitly: $script:CommandName bump $id <version>"
        }
        $version = $up.Version
    }

    $marker   = Get-SideloadMarker -AppDir $appDir
    $previous = if ($marker) { Get-Prop $marker 'version' } else { $null }

    Write-Head "bump $id"
    Write-Host "    $(if ($previous) { $previous } else { '(unknown)' })  ->  $version"
    Write-Host '    this only updates the local version record - no files are downloaded or changed' -ForegroundColor DarkGray
    Write-Host ''

    if ($DryRun) { Write-Host '    -DryRun: nothing written.' -ForegroundColor DarkGray; Write-Host ''; return }
    if (-not (Confirm-Action "Record $id as $version without installing anything?" -DefaultYes)) { return }

    $prevUrl = if ($marker) { Get-Prop $marker 'url' } else { $null }
    $prevSha = if ($marker) { Get-Prop $marker 'sha256' } else { $null }
    $prevKeep = if ($marker) { [string[]]@(Get-Prop $marker 'preserve' @()) } else { [string[]]@() }
    Set-SideloadMarker -AppDir $appDir -Id $id -Version $version `
        -Provider (Get-Prop (Get-EffectiveEntry $entry) 'provider') -Url $prevUrl -Sha256 $prevSha -Preserve $prevKeep

    Write-Host "    recorded $id as $version in $(Join-Path $appDir '.sideload.json')" -ForegroundColor Green
    Write-Host ''
}

function Invoke-SelfUpdate {
    param($Manifest, [string]$Root)

    $enabled = [bool](Get-Setting $script:Cfg 'autoUpdateSelf' $null $true)
    if (-not $enabled) {
        Write-Host '  self-update disabled by settings.autoUpdateSelf' -ForegroundColor DarkGray
        return 0
    }

    $entry = @($Manifest.apps | Where-Object { Test-SelfEntry $_ }) | Select-Object -First 1
    if (-not $entry) {
        Write-Host '  no self entry is registered; continuing without self-update' -ForegroundColor DarkGray
        return 0
    }

    Write-Head 'checking portable-sideloader itself'
    $row = Get-AppRow -Entry $entry -Root $Root -Online
    Write-Row -Row $row -Width $row.App.Length

    if ($row.Status -ne 'UpdateAvailable' -or -not $row.Upstream.Url) {
        if ($row.Status -eq 'Unknown') {
            Write-Host "  self-update check failed: $($row.Detail)" -ForegroundColor Yellow
        }
        return 0
    }

    if ($row.Held) {
        Write-Host '  self-update is held; continuing with the normal update pass' -ForegroundColor Yellow
        return 0
    }
    if ($DryRun) {
        Write-Host '  -DryRun: self-update would be staged, but nothing was modified.' -ForegroundColor DarkGray
        return 0
    }

    Write-Host "  staging portable-sideloader $($row.Installed) -> $($row.Latest)" -ForegroundColor Yellow
    try {
        $result = Invoke-AppInstall -Entry $entry -Upstream $row.Upstream -Root $Root -IsUpdate
        if ($result.Staged) {
            Write-Host '  self-update staged; the launcher will restart before other updates run' -ForegroundColor Cyan
            return 42
        }
        return 0
    }
    catch {
        Write-Host "  self-update failed: $($_.Exception.Message)" -ForegroundColor Red
        return 1
    }
}

function Invoke-Remove {
    param($Manifest, [string]$Root)
    if (-not $Name) { throw "remove needs an app id, e.g. $script:CommandName remove UserBenchMark" }

    foreach ($n in $Name) {
        $entry = Get-ManagedApp -Manifest $Manifest -Id $n
        if (-not $entry) { Write-Warning "'$n' is not managed."; continue }

        $appDir = Join-Path $Root $n
        $exists = Test-Path -LiteralPath $appDir

        Write-Head "remove $n"
        Write-Host "    folder     $appDir$(if (-not $exists) { '  (already gone)' })"
        Write-Host "    registry   $ManifestPath"
        if ($KeepData) { Write-Host '    keeping    Data\ and any preserved folders' -ForegroundColor DarkGray }
        Write-Host ''

        if ($DryRun) {
            Remove-AppPathEntries -Entry $entry -Root $Root
            Write-Host '    -DryRun: nothing deleted.' -ForegroundColor DarkGray
            Write-Host ''
            continue
        }
        if (-not (Confirm-Action "Delete $n permanently?")) { Write-Host '    cancelled' -ForegroundColor DarkGray; continue }

        Remove-AppPathEntries -Entry $entry -Root $Root

        if ($exists) {
            if ($KeepData) {
                $keep = @('Data') + (Get-PreserveList -Entry $entry -Upstream $null)
                Get-ChildItem -LiteralPath $appDir -Force |
                    Where-Object { $keep -notcontains $_.Name } |
                    Remove-Item -Recurse -Force
                Write-Host "    program files deleted, kept: $($keep -join ', ')" -ForegroundColor Green
            } else {
                Remove-Item -LiteralPath $appDir -Recurse -Force
                Write-Host '    folder deleted' -ForegroundColor Green
            }
        }

        $null = Remove-ManagedApp -Manifest $Manifest -Id $n
        Save-AppManifest -Manifest $Manifest -Path $ManifestPath
        Write-Host '    deregistered' -ForegroundColor Green
        Write-Host ''
    }
}

function Invoke-Categorize {
    <#
        Syncs the `category` field in apps.json with the Platform's [AppsRecategorized] section.
        -Import pulls the Platform's current choices into apps.json (read-only, always safe);
        without it, apps.json is pushed to the Platform.
    #>
    param($Manifest, [string]$Root)

    $iniPath = Resolve-MenuIniPath -Root $Root -Override (Get-Setting $script:Cfg 'platformMenuIni')
    $section = $script:MenuSections.Category
    $entries = @($Manifest.apps)
    if ($Name) { $entries = @($entries | Where-Object { $Name -contains $_.id }) }

    if ($Import) {
        Write-Head "import categories from $(Split-Path -Leaf $iniPath)"
        $current = Get-MenuEntries -Path $iniPath -Section $section
        $imported = 0
        foreach ($entry in $entries) {
            # Any of the app's executables may be the one that was categorised; take whichever
            # the Platform actually has an entry for.
            $keys = @(Get-AppMenuKeys -Root $Root -Id $entry.id -Name (Get-Prop (Get-EffectiveEntry $entry) 'name' $entry.id))
            $key  = $keys | Where-Object { $current.ContainsKey($_) } | Select-Object -First 1
            if ($key -and $current.ContainsKey($key)) {
                Write-Host ("  {0,-26} {1}" -f $entry.id, $current[$key]) -ForegroundColor Gray
                if (-not $DryRun) {
                    $entry | Add-Member -NotePropertyName 'category' -NotePropertyValue $current[$key] -Force
                }
                $imported++
            } else {
                Write-Host ("  {0,-26} (not categorised in the Platform)" -f $entry.id) -ForegroundColor DarkGray
            }
        }
        Write-Host ''
        if ($DryRun) { Write-Host "  -DryRun: $imported would be imported." -ForegroundColor DarkGray }
        else {
            Save-AppManifest -Manifest $Manifest -Path $ManifestPath
            Write-Host "  imported $imported into $ManifestPath" -ForegroundColor Green
        }
        Write-Host ''
        return
    }

    Write-Head "apply categories to $(Split-Path -Leaf $iniPath)"

    $valid = @(Get-Prop $script:Cfg 'categories')
    $wanted = @{}
    foreach ($raw in $entries) {
        $entry = Get-EffectiveEntry $raw
        $cat = Get-Prop $entry 'category'
        if (-not $cat) { continue }
        if ($valid.Count -gt 0 -and $valid -notcontains $cat) {
            Write-Host "  ! '$cat' on $($entry.id) is not a known category - the Platform may ignore it" -ForegroundColor Yellow
        }
        # Prefer the key the Platform already uses, so applying stays idempotent; otherwise take
        # the best guess. An explicit "exe" in apps.json always wins.
        $existing = Get-MenuEntries -Path $iniPath -Section $section
        $keys = @(Get-AppMenuKeys -Root $Root -Id $entry.id -Name (Get-Prop $entry 'name' $entry.id))
        $pinned = Get-Prop $entry 'exe'
        $key = if ($pinned) { "$($entry.id)\$pinned".ToLowerInvariant() }
               else { ($keys | Where-Object { $existing.ContainsKey($_) } | Select-Object -First 1) }
        if (-not $key) { $key = $keys | Select-Object -First 1 }
        if (-not $key) {
            Write-Host "  ! $($entry.id): no executable found, cannot build a menu key" -ForegroundColor Yellow
            continue
        }
        $wanted[$key] = $cat
    }

    if ($wanted.Count -eq 0) {
        Write-Host '  No apps have a category set. Add "category" to apps.json, pass -Category on install,' -ForegroundColor DarkGray
        Write-Host "  or run: $script:CommandName categorize -Import" -ForegroundColor DarkGray
        Write-Host ''
        return
    }

    # The Platform keeps this file in memory and rewrites it on exit, so anything written while
    # it is running would be silently discarded.
    if (-not $DryRun -and (Test-PlatformRunning)) {
        throw 'The PortableApps.com Platform is running. Close it first, or use -DryRun to preview.'
    }

    $changes = Set-MenuEntries -Path $iniPath -Section $section -Entries $wanted -WhatIf:$DryRun
    if ($changes.Count -eq 0) {
        Write-Host '  Already in sync.' -ForegroundColor Green
    } else {
        foreach ($c in $changes) {
            $verb = if ($c.From) { 'change' } else { 'add   ' }
            Write-Host "  $verb $($c.To)" -ForegroundColor $(if ($c.From) { 'Yellow' } else { 'Green' })
        }
        Write-Host ''
        if ($DryRun) { Write-Host "  -DryRun: $($changes.Count) change(s) not written." -ForegroundColor DarkGray }
        else { Write-Host "  wrote $($changes.Count) change(s); backup at $(Split-Path -Leaf $iniPath).sideload-backup" -ForegroundColor Green }
    }
    Write-Host ''
}

function Invoke-Hold {
    param($Manifest, [string]$Root, [switch]$Off)
    if (-not $Name) { throw "$(if ($Off) { 'unhold' } else { 'hold' }) needs an app id. Try: $script:CommandName ls" }

    Write-Head $(if ($Off) { 'release hold' } else { 'hold' })
    $changed = 0
    foreach ($n in $Name) {
        $entry = Get-ManagedApp -Manifest $Manifest -Id $n
        if (-not $entry) { Write-Warning "'$n' is not managed."; continue }

        if ($Off) {
            if (-not (Get-HoldInfo -Entry $entry).Held) {
                Write-Host "  $n was not held" -ForegroundColor DarkGray
                continue
            }
            $entry.PSObject.Properties.Remove('hold')
            Write-Host "  $n released - it will be offered for update again" -ForegroundColor Green
        } else {
            $value = if ($Reason) { $Reason } else { $true }
            $entry | Add-Member -NotePropertyName 'hold' -NotePropertyValue $value -Force
            Write-Host "  $n held$(if ($Reason) { " - $Reason" })" -ForegroundColor Cyan
        }
        $changed++
    }

    if ($changed -gt 0 -and -not $DryRun) {
        Save-AppManifest -Manifest $Manifest -Path $ManifestPath
        Write-Host ''
        Write-Host "  saved to $ManifestPath" -ForegroundColor DarkGray
    } elseif ($DryRun) {
        Write-Host ''
        Write-Host '  -DryRun: nothing written.' -ForegroundColor DarkGray
    }
    Write-Host ''
}

function Invoke-Restore {
    param($Manifest, [string]$Root)
    if (-not $Name) { throw "restore needs an app id, e.g. $script:CommandName restore OrcaSlicer" }

    $id = $Name[0]
    $entry = Get-ManagedApp -Manifest $Manifest -Id $id
    if (-not $entry) { throw "'$id' is not managed. Try: $script:CommandName ls" }
    if (Test-SelfEntry $entry) {
        throw "Cannot restore '$id' over itself while it is running. Install an older release instead, or unpack a backup by hand."
    }

    $backups = @(Get-AppBackups -BackupRoot $BackupRoot -Id $id)
    Write-Head "restore $id"

    if ($backups.Count -eq 0) {
        Write-Host "  No backups under $(Join-Path $BackupRoot $id)" -ForegroundColor DarkGray
        Write-Host '  Backups are written automatically before each update, unless -NoBackup.' -ForegroundColor DarkGray
        Write-Host ''
        return
    }

    foreach ($b in $backups) {
        $marker = if ($b.Timestamp -eq $backups[0].Timestamp) { ' <- newest' } else { '' }
        Write-Host ("  {0}  {1,7:N1} MB{2}" -f $b.Timestamp, $b.SizeMB, $marker) -ForegroundColor Gray
    }
    Write-Host ''

    if ($List) { Write-Host "  restore with: $script:CommandName restore $id $($backups[0].Timestamp)" -ForegroundColor DarkGray; Write-Host ''; return }

    $wanted = if ($Name.Count -gt 1) { $Name[1] } else { $backups[0].Timestamp }
    $chosen = $backups | Where-Object { $_.Timestamp -eq $wanted } | Select-Object -First 1
    if (-not $chosen) { throw "No backup '$wanted' for $id. Use -List to see what exists." }

    $appDir = Get-AppFolder -Entry $entry -Root $Root
    Write-Host "    from  $($chosen.Path)"
    Write-Host "    into  $appDir"
    Write-Host '    the whole folder is replaced, user data included - that is what a rollback means' -ForegroundColor DarkGray
    Write-Host ''

    if ($DryRun) { Write-Host '    -DryRun: nothing changed.' -ForegroundColor DarkGray; Write-Host ''; return }
    if (-not (Confirm-Action "Roll $id back to $($chosen.Timestamp)?")) {
        Write-Host '    cancelled' -ForegroundColor DarkGray; Write-Host ''; return
    }

    # Back up the current state first, so a restore is itself reversible.
    $safety = $null
    if (-not $NoBackup) {
        Write-Host '    backing up current state...' -ForegroundColor DarkGray
        $safety = Backup-App -AppDir $appDir -BackupRoot $BackupRoot -Id $id
    }

    Restore-AppBackup -BackupPath $chosen.Path -AppDir $appDir

    Write-Host "    restored $id from $($chosen.Timestamp)" -ForegroundColor Green
    if ($safety) { Write-Host "    previous state saved at: $safety" -ForegroundColor DarkGray }
    Write-Host ''
}

function Invoke-AdoptRecipe {
    <#
        Applies a recipe's recommended portable setup to an installed app: the same offer `update`
        makes, without waiting for an update. For an app that already follows a recipe, runs any
        migration still pending.
    #>
    param($Manifest, [string]$Root, $Entry, $Recipe)

    $id = $entry.id
    $linked = Get-Prop $entry 'recipe'
    if ($linked) {
        if ($Recipe -and $Recipe.Key -ne $linked) { throw "'$id' already follows '$linked'." }
        $recipe = Get-LinkedRecipe -Entry $entry
        if (-not $recipe) { throw "'$id' follows recipe '$linked', which no longer exists." }
        Write-Host "  $id already follows the recipe '$($recipe.Key)'."
        $pending = @(Get-PendingMigrations -Recipe $recipe -AppDir (Join-Path $Root $id) -Id $id)
        if ($pending.Count -eq 0) {
            Write-Host '  Nothing left to do.' -ForegroundColor DarkGray
        } else {
            $null = Invoke-PendingMigrations -Entry $entry -Recipe $recipe -Root $Root
        }
        Write-Host ''
        return
    }

    if (-not $Recipe) { $Recipe = Find-RecipeForEntry -Entry $entry }
    if (-not $recipe) {
        Write-Host "  No recipe matches $id's download source." -ForegroundColor DarkGray
        Write-Host "  Specify a recipe with $script:CommandName adopt '$id' <recipe>, or run $script:CommandName update '$id'." -ForegroundColor DarkGray
        Write-Host ''
        return
    }
    $null = Invoke-RecipeOffer -Manifest $Manifest -Entry $entry -Recipe $recipe -Root $Root
    Write-Host ''
}

function Invoke-Export {
    <#
        Writes an app's working settings out as a recipe in Data\recipes\, dropping the personal
        parts (its folder id and any hold). Review it before sharing: notes are copied as-is.
    #>
    param($Manifest, [string]$Root)
    if (-not $Name) { throw "export needs an app id, e.g. $script:CommandName export OrcaSlicer" }

    $id = $Name[0]
    $entry = Get-ManagedApp -Manifest $Manifest -Id $id
    if (-not $entry) { throw "'$id' is not managed. Try: $script:CommandName ls" }
    if (Test-SelfEntry $entry) { throw "'$id' is portable-sideloader itself; it can't be exported as a recipe." }

    $recipeName = if ($Name.Count -gt 1) { $Name[1] } else { $id }
    $recipeName = $recipeName.ToLowerInvariant() -replace '[^a-z0-9._-]', ''
    if (-not $recipeName) { throw 'Could not derive a recipe name; pass one: export <app> <recipe>' }

    $effective = Get-EffectiveEntry $entry
    $out = [ordered]@{}
    foreach ($field in $script:RecipeFields) {
        $value = Get-Prop $effective $field
        if ($null -eq $value) { continue }
        # Get-Prop unrolls a one-item list to a bare string; preserve must stay a list in JSON.
        if ($field -eq 'preserve') { $value = [string[]]@($value) }
        $out[$field] = $value
    }
    $linked = Get-LinkedRecipe -Entry $entry
    if ($linked -and @($linked.Migrations).Count -gt 0) {
        $out['migrate'] = @($linked.Migrations | ForEach-Object { [ordered]@{ from = $_.From; to = $_.To } })
    }
    $json = [pscustomobject]$out | ConvertTo-Json -Depth 8

    $target = Join-Path $script:PrivateRecipeDir "$recipeName.json"
    Write-Head "export $id as recipe '$recipeName'"
    Write-Host $json -ForegroundColor Gray
    Write-Host ''
    if (-not $out.Contains('preserve')) {
        Write-Host '    ! no preserve list: updates would keep nothing in the app folder. Add one if the app stores settings there.' -ForegroundColor Yellow
    }
    if (-not $out.Contains('migrate')) {
        Write-Host '    no migrate list. If the app keeps settings elsewhere when installed normally, add one so users can bring them in:' -ForegroundColor DarkGray
        Write-Host '      "migrate": [ { "from": "%APPDATA%\\AppName", "to": "<a preserved folder>" } ]' -ForegroundColor DarkGray
    }

    if ($DryRun) { Write-Host '    -DryRun: nothing written.' -ForegroundColor DarkGray; Write-Host ''; return }
    if ((Test-Path -LiteralPath $target) -and -not $Force) {
        throw "A recipe already exists at $target. Pass -Force to replace it."
    }
    if (-not (Test-Path -LiteralPath $script:PrivateRecipeDir)) {
        New-Item -ItemType Directory -Path $script:PrivateRecipeDir -Force | Out-Null
    }
    $json | Set-Content -LiteralPath $target -Encoding UTF8
    Write-Host "    saved to $target" -ForegroundColor Green
    Write-Host '    review it, especially notes, before sharing. To ship it, copy it into App\recipes\.' -ForegroundColor DarkGray
    Write-Host ''
}

function Invoke-Help {
    $versionPath = Join-Path $PSScriptRoot 'VERSION'
    $version = if (Test-Path -LiteralPath $versionPath) { (Get-Content -LiteralPath $versionPath -Raw).Trim() } else { 'unknown' }
    Write-Head "portable-sideloader $version"
    @(
        @('ls [app]',              'List app folders, their managers, and installed versions'),
        @('search <term>',         'Search recipes, Scoop, and the PortableApps.com App Directory'),
        @('find <term>',           'Alias for search'),
        @('show <app>',            'Show details for an installed app or an available package'),
        @('info <app>',            'Alias for show'),
        @('explain <url>',         'Show what would be inferred from a URL, and test it live'),
        @('adopt <app> [source]',  'Register an existing folder or apply a recipe to a managed app'),
        @('install <source>',     'Install from a recipe, Scoop manifest, URL, or portableapps/<name>'),
        @('path <app> [-Path <dir>]', 'Add or remove app directories from user PATH'),
        @('update [app]',          'Review unmanaged folders and check for updates, prompting per app'),
        @('remove <app>',          'Uninstall an app and stop managing it'),
        @('categorize [-Import]',  'Sync apps.json categories with the Platform menu'),
        @('hold <app> -Reason x',  'Report updates for an app but never apply them'),
        @('unhold <app>',          'Stop holding an app'),
        @('bump <app> [version]',  'Record a version without installing anything (self-updating apps)'),
        @('restore <app> [stamp]', 'Roll back to a backup (-List to see them)'),
        @('export <app> [recipe]', "Save an app's settings as a recipe in Data\recipes\")
    ) | ForEach-Object {
        Write-Host ("    {0}  " -f $_[0].PadRight(22)) -NoNewline -ForegroundColor White
        Write-Host $_[1] -ForegroundColor DarkGray
    }
    Write-Host ''
    Write-Host '    Options: -DryRun -Yes -AddToPath -Remove -Path <dir> -KeepData -NoBackup -Refresh -Bucket <b> -Id <folder>' -ForegroundColor DarkGray
    Write-Host '             -PortableApps limits search and show to the PortableApps.com App Directory' -ForegroundColor DarkGray
    Write-Host '             -Interactive opens the search result picker' -ForegroundColor DarkGray
    Write-Host '             -WatchUrl <page> -VersionPattern <regex> -Preserve a,b -DisplayName <s> -SelfManaged' -ForegroundColor DarkGray
    Write-Host '             -Package <path> (guided or PortableApps installer), -PackageVersion <version> (guided)' -ForegroundColor DarkGray
    Write-Host '             -PortableAppsRoot <path> -DataDir <path> -TimeoutSec <n> -StaleDays <n>' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '    Recipes and your settings:' -ForegroundColor White
    Write-Host '      A recipe can bring an app''s settings into PortableApps, for example from %APPDATA%.' -ForegroundColor DarkGray
    Write-Host '      You choose Move or Copy. Move leaves nothing behind, so a normal install of the same' -ForegroundColor DarkGray
    Write-Host '      app on this computer starts with no settings. Copy leaves two sets that change' -ForegroundColor DarkGray
    Write-Host '      separately. Moved or copied settings travel with the collection, including saved' -ForegroundColor DarkGray
    Write-Host '      sign-ins, to wherever it is synced or carried.' -ForegroundColor DarkGray
    Write-Host '      -Yes applies matching recipes without asking and always copies, leaving the' -ForegroundColor DarkGray
    Write-Host '      original in place to delete by hand. It keeps your settings where they differ.' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '    Defaults live in App\config.json; your overrides in Data\config.local.json.' -ForegroundColor DarkGray
    Write-Host '    Registry, state, cache and backups all live under Data\.' -ForegroundColor DarkGray
    Write-Host ''
}

#endregion

if ($Command -eq 'help') { Invoke-Help; return }

$manifest = Get-AppManifest -Path $ManifestPath -Config $script:Cfg
$rootHint = Get-Prop $manifest 'portableAppsRoot'
if (-not $rootHint) { $rootHint = Get-Setting $script:Cfg 'portableAppsRoot' }
$root = Resolve-PortableAppsRoot -Explicit $PortableAppsRoot -FromManifest $rootHint -PackageRoot $script:PackageRoot

try {
    switch ($Command) {
        { $_ -in 'ls', 'list' } { Invoke-Ls      -Manifest $manifest -Root $root }
        { $_ -in 'search', 'find' } { Invoke-Search -Manifest $manifest -Root $root }
        { $_ -in 'show', 'info' }   { Invoke-Show -Manifest $manifest -Root $root }
        'explain'               { Invoke-Explain }
        'adopt'                 {
            if (-not $Name -or $Name.Count -gt 2) { throw "Use $script:CommandName adopt <folder> [source]." }
            if ($Package -or $PackageVersion) { throw 'Use update <folder> -Package <path> after adoption to import a guided package.' }
            $source = if ($Name.Count -eq 2) { $Name[1] }
            Invoke-Adopt -Manifest $manifest -Root $root -AppId $Name[0] -Source $source
        }
        'install'               { Invoke-Install -Manifest $manifest -Root $root }
        'path'                  { Invoke-Path    -Manifest $manifest -Root $root }
        'update'                { Invoke-Update  -Manifest $manifest -Root $root }
        'self-update'           { exit (Invoke-SelfUpdate -Manifest $manifest -Root $root) }
        'bump'                  { Invoke-Bump    -Manifest $manifest -Root $root }
        'remove'                { Invoke-Remove  -Manifest $manifest -Root $root }
        'categorize'            { Invoke-Categorize -Manifest $manifest -Root $root }
        'hold'                  { Invoke-Hold    -Manifest $manifest -Root $root }
        'unhold'                { Invoke-Hold    -Manifest $manifest -Root $root -Off }
        'restore'               { Invoke-Restore -Manifest $manifest -Root $root }
        'export'                { Invoke-Export  -Manifest $manifest -Root $root }
    }
} catch {
    Write-Host "sideload.ps1: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
