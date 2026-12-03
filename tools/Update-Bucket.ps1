#Requires -Version 5.1
<#
.SYNOPSIS
    Check or update manifests in the personal Scoop-compatible bucket.

.DESCRIPTION
    Reads each manifest's standard Scoop checkver and autoupdate fields and checks them with
    portable-sideloader's GitHub and URL providers, so manifests stay plain Scoop manifests.
    Supports the common subset: checkver "github" (string or object) or checkver url + regex,
    and an autoupdate url using $version. Without -Apply this is a report only; -Apply writes
    version, url and hash changes back to the manifest JSON.

.EXAMPLE
    .\tools\Update-Bucket.ps1

.EXAMPLE
    .\tools\Update-Bucket.ps1 -Manifest libation-chardonnay -Apply
#>
[CmdletBinding()]
param(
    [string] $PackageRoot = (Split-Path -Parent $PSScriptRoot),
    [string] $BucketPath  = (Join-Path (Split-Path -Parent $PSScriptRoot) 'bucket'),
    [string] $Manifest,
    [switch] $Apply,
    [int]    $TimeoutSec = 60
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

. (Join-Path $PackageRoot 'App\src\Common.ps1')
. (Join-Path $PackageRoot 'App\src\Providers.ps1')

$config = Get-Content -LiteralPath (Join-Path $PackageRoot 'App\config.json') -Raw | ConvertFrom-Json
Set-ProviderConfig -Config $config

if (-not (Test-Path -LiteralPath $BucketPath)) { throw "Bucket path not found: $BucketPath" }
$files = @(Get-ChildItem -LiteralPath $BucketPath -Filter '*.json' -File |
    Where-Object { -not $Manifest -or $_.BaseName -eq $Manifest } | Sort-Object Name)
if ($files.Count -eq 0) { throw "No bucket manifests found$(if ($Manifest) { " matching '$Manifest'" })." }

function Get-ArtifactSha256 {
    param([Parameter(Mandatory)][string]$Url)

    $target = Join-Path ([IO.Path]::GetTempPath()) ("sideload-bucket-" + [guid]::NewGuid().ToString('N') + '.download')
    try {
        Invoke-WebRequest -Uri $Url -OutFile $target -UseBasicParsing -Headers (Get-RequestHeaders) -TimeoutSec $TimeoutSec
        return (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    finally {
        Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
    }
}

function Get-UpdateSource {
    <#
        Translates a manifest's checkver and autoupdate into a provider and source. Returns $null
        when the manifest has no checkver, and throws for forms this tool doesn't support, rather
        than guessing.
    #>
    param([Parameter(Mandatory)]$Json)

    $checkver = Get-Prop $Json 'checkver'
    if (-not $checkver) { return $null }

    if (Get-Prop $Json 'architecture') {
        throw 'architecture-specific manifests are not supported by this tool yet'
    }
    $template = [string](Get-Prop (Get-Prop $Json 'autoupdate') 'url')
    if (-not $template) { throw 'checkver needs an autoupdate url to build the download URL' }
    if (($template -replace '\$version', '') -match '\$\w+') {
        throw "autoupdate url uses a variable other than `$version: $template"
    }

    # checkver: "github" uses the homepage; checkver.github names the repository URL.
    $github = if ($checkver -is [string]) {
        if ($checkver -ne 'github') { throw "unsupported checkver '$checkver'" }
        [string](Get-Prop $Json 'homepage')
    } else { [string](Get-Prop $checkver 'github') }

    if ($github) {
        if ($github -notmatch 'github\.com/(?<repo>[^/]+/[^/#?]+)') { throw "not a GitHub repository URL: $github" }
        $repo = $Matches['repo'] -replace '\.git$', ''
        # Match the release asset by the template's file name, so the provider can return the
        # digest GitHub publishes for it.
        $leaf = ($template -split '/')[-1]
        $assetPattern = '^' + ([regex]::Escape($leaf) -replace '\\\$version', '.+') + '$'
        return [pscustomobject]@{
            Provider = 'github'
            Source   = [pscustomobject]@{ repo = $repo; assetPattern = $assetPattern }
            Template = $template
        }
    }

    $watch = [string](Get-Prop $checkver 'url')
    $regex = [string](Get-Prop $checkver 'regex')
    if ($watch -and $regex) {
        return [pscustomobject]@{
            Provider = 'url'
            Source   = [pscustomobject]@{ watchUrl = $watch; versionPattern = $regex; urlTemplate = $template.Replace('$version', '{version}') }
            Template = $template
        }
    }
    throw 'unsupported checkver; expected "github", { "github": ... }, or { "url": ..., "regex": ... }'
}

$changed = 0
$skipped = 0
$failed = 0

foreach ($file in $files) {
    try {
        $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
        $update = Get-UpdateSource -Json $json
        if (-not $update) {
            Write-Host ("  {0,-34} skipped (no checkver)" -f $file.BaseName) -ForegroundColor DarkGray
            $skipped++
            continue
        }

        $latest = Get-LatestVersion -Provider $update.Provider -Source $update.Source -TimeoutSec $TimeoutSec
        if (-not $latest.Version) { throw 'no version found' }
        # The download URL always comes from autoupdate, as Scoop would build it.
        $latest | Add-Member -NotePropertyName Url -NotePropertyValue ($update.Template.Replace('$version', [string]$latest.Version)) -Force
        $current = [string](Get-Prop $json 'version')
        $sameVersion = $current -eq [string]$latest.Version
        $hash = if ($latest.Hash) { [string]$latest.Hash } else { [string](Get-Prop $json 'hash') }
        $hashNote = if ($latest.Hash) { 'hash from provider' } elseif ($latest.Url) { 'existing hash retained' } else { 'no hash' }

        if (-not $latest.Hash -and $latest.Url -and (-not $sameVersion -or -not $hash)) {
            $hash = Get-ArtifactSha256 -Url ([string]$latest.Url)
            $hashNote = 'hash downloaded and verified'
        }

        if ($sameVersion -and [string](Get-Prop $json 'url') -eq [string]$latest.Url) {
            Write-Host ("  {0,-34} {1} (up to date; {2})" -f $file.BaseName, $current, $hashNote) -ForegroundColor Green
            continue
        }

        Write-Host ("  {0,-34} {1} -> {2} ({3})" -f $file.BaseName, $current, $latest.Version, $hashNote) -ForegroundColor Yellow
        if (-not $Apply) { $changed++; continue }

        $json.version = [string]$latest.Version
        if ($latest.Url) { $json.url = [string]$latest.Url }
        if ($hash) { $json.hash = $hash }
        $json | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $file.FullName -Encoding UTF8
        $changed++
    }
    catch {
        Write-Host ("  {0,-34} ERROR: {1}" -f $file.BaseName, $_.Exception.Message) -ForegroundColor Red
        $failed++
    }
}

Write-Host ''
if ($Apply) {
    Write-Host ("  updated {0} manifest(s); skipped {1}; failed {2}" -f $changed, $skipped, $failed) -ForegroundColor Cyan
} else {
    Write-Host ("  {0} manifest(s) would change; skipped {1}; failed {2}" -f $changed, $skipped, $failed) -ForegroundColor Cyan
    Write-Host '  preview only - pass -Apply to write manifest changes' -ForegroundColor DarkGray
}
if ($failed -gt 0) { exit 1 }
