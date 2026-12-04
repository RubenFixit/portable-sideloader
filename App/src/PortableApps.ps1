#Requires -Version 5.1

function ConvertFrom-PortableAppsDirectory {
    param([string]$Html)

    # The public directory links to app pages. The updater feed is reserved for the Platform.
    $lists = [regex]::Matches($Html, '(?is)<ul\b[^>]*\bclass\s*=\s*["''][^"'']*\bappdirectory\b[^"'']*["''][^>]*>(?<items>.*?)</ul\s*>')
    $anchor = [regex]'(?is)<a\b[^>]*\bhref\s*=\s*(?<quote>["''])(?<href>.*?)\k<quote>[^>]*>(?<name>.*?)</a\s*>(?:\s*(?:\([^<>]*\)\s*)?-\s*(?<description>[^<]+))?'
    $apps = @{}
    foreach ($list in $lists) {
        foreach ($link in $anchor.Matches($list.Groups['items'].Value)) {
            # HTML browsers ignore tabs and newlines inside URLs. The directory wraps some links.
            $href = [Net.WebUtility]::HtmlDecode($link.Groups['href'].Value).Trim() -replace '[\t\r\n]', ''
            if ($href -notmatch '^(?:https://portableapps\.com)?(?<path>/apps/[a-z0-9_-]+/(?<slug>[a-z0-9_-]+))/?$') {
                continue
            }
            $path = $Matches.path
            $slug = $Matches.slug
            $name = [Net.WebUtility]::HtmlDecode(($link.Groups['name'].Value -replace '<[^>]*>', ''))
            $name = ($name -replace '\s+', ' ').Trim()
            if ($name) {
                $description = [Net.WebUtility]::HtmlDecode($link.Groups['description'].Value)
                $apps[$path] = [pscustomobject]@{
                    Name        = $name
                    Slug        = $slug
                    Url         = "https://portableapps.com$path"
                    Description = ($description -replace '\s+', ' ').Trim()
                }
            }
        }
    }
    if ($apps.Count -eq 0) { throw 'The public App Directory returned no recognizable package links.' }
    return $apps.Values
}

function Get-PortableAppsCatalog {
    param([string]$CachePath, [int]$MaxAgeHours, [int]$TimeoutSec, [switch]$Force)

    $cached = $null
    if (Test-Path -LiteralPath $CachePath -PathType Leaf) {
        try {
            $cached = @(ConvertFrom-PortableAppsDirectory (Get-Content -LiteralPath $CachePath -Raw -Encoding UTF8))
            $age = [datetime]::UtcNow - (Get-Item -LiteralPath $CachePath).LastWriteTimeUtc
            if (-not $Force -and $age.TotalHours -lt $MaxAgeHours) { return $cached }
        } catch {
            Write-Verbose "Ignoring unreadable PortableApps catalog cache: $_"
        }
    }

    try {
        $response = Invoke-WebRequest -Uri 'https://portableapps.com/apps' -UseBasicParsing -Headers (Get-RequestHeaders) -TimeoutSec $TimeoutSec
        $apps = @(ConvertFrom-PortableAppsDirectory $response.Content)
    } catch {
        if (-not $cached) { throw }
        Write-Warning "Using the cached PortableApps catalog because refresh failed: $($_.Exception.Message)"
        return $cached
    }

    $dir = Split-Path -Parent $CachePath
    $temp = Join-Path $dir ([IO.Path]::GetRandomFileName())
    try {
        $null = [IO.Directory]::CreateDirectory($dir)
        [IO.File]::WriteAllText($temp, $response.Content)
        Move-Item -LiteralPath $temp -Destination $CachePath -Force
    } catch {
        Write-Warning "Could not cache the PortableApps catalog: $($_.Exception.Message)"
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue }
    }
    return $apps
}

function Get-InstalledPortableAppsPackage {
    param([string]$Folder)

    $path = Join-Path $Folder 'App\AppInfo\appinfo.ini'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    try {
        $ini = Read-IniFile -Path $path
    } catch {
        Write-Warning "Could not read '$path': $($_.Exception.Message)"
        return
    }

    $details = Get-Prop $ini 'Details'
    $version = Get-Prop $ini 'Version'
    $folderName = Split-Path -Leaf $Folder
    [pscustomobject]@{
        Folder         = $Folder
        Name           = Get-Prop $details 'Name' $folderName
        AppId          = Get-Prop $details 'AppID'
        DisplayVersion = Get-Prop $version 'DisplayVersion'
        PackageVersion = Get-Prop $version 'PackageVersion'
        Launcher       = Get-Prop (Get-Prop $ini 'Control') 'Start'
        Category       = Get-Prop $details 'Category'
        Publisher      = Get-Prop $details 'Publisher'
        Homepage       = Get-Prop $details 'Homepage'
        Description    = Get-Prop $details 'Description'
    }
}
