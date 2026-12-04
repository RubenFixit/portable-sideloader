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

function Get-PortableAppsPageLinks {
    param([string]$Html, [string]$Path)

    $baseUri = [uri]'https://portableapps.com'
    $anchor = [regex]'(?is)<a\b[^>]*\bhref\s*=\s*(?<quote>["''])(?<href>.*?)\k<quote>'
    foreach ($link in $anchor.Matches($Html)) {
        $href = [Net.WebUtility]::HtmlDecode($link.Groups['href'].Value).Trim()
        $uri = $null
        if (-not [uri]::TryCreate($baseUri, $href, [ref]$uri) -or $uri.Scheme -ne 'https' -or
            $uri.Host -ne $baseUri.Host -or $uri.AbsolutePath.TrimEnd('/') -ne $Path) { continue }

        $parameters = @{}
        foreach ($part in ($uri.Query.TrimStart('?') -split '&')) {
            $pair = $part -split '=', 2
            if ($pair.Count -eq 2) {
                $parameters[$pair[0]] = [Net.WebUtility]::UrlDecode($pair[1])
            }
        }
        [pscustomobject]@{ Uri = $uri; Parameters = $parameters }
    }
}

function Get-PortableAppsInstallerInfo {
    param($Package, [int]$TimeoutSec)

    $page = [uri]$Package.Url
    if ($page.Scheme -ne 'https' -or $page.Host -ne 'portableapps.com' -or
        $page.AbsolutePath -notmatch '^/apps/[a-z0-9_-]+/[a-z0-9_-]+/?$') {
        throw "Invalid PortableApps package page: $page"
    }

    $html = (Invoke-WebRequest -Uri $page -UseBasicParsing -Headers (Get-RequestHeaders) -TimeoutSec $TimeoutSec).Content
    # The public Antivirus Scan link pairs the default installer with its exact SHA-256.
    # Match that filename to the public download button to avoid selecting a legacy build.
    $checksums = @(Get-PortableAppsPageLinks -Html $html -Path '/support/antivirus')
    $downloads = @(Get-PortableAppsPageLinks -Html $html -Path '/downloading')
    foreach ($download in $downloads) {
        $file = Get-Prop $download.Parameters 'f'
        $appId = Get-Prop $download.Parameters 'a'
        if ($file -notmatch '^[a-z0-9][a-z0-9._+ -]*\.paf\.exe$' -or
            $appId -notmatch '^[a-z0-9][a-z0-9._+-]*$' -or $appId -in 'CommonFiles', 'PortableApps.com') { continue }
        $checksum = $checksums | Where-Object {
            (Get-Prop $_.Parameters 'f') -eq $file -and (Get-Prop $_.Parameters 'a') -eq $appId -and
            (Get-Prop $_.Parameters 'h') -match '^[a-f0-9]{64}$'
        } | Select-Object -First 1
        if ($checksum) {
            return [pscustomobject]@{
                AppId       = $appId
                FileName    = $file
                Sha256      = $checksum.Parameters['h']
                Version     = Get-Prop $checksum.Parameters 'v'
                LandingPage = $download.Uri
            }
        }
    }
    throw "Could not verify the public installer and SHA-256 for $($Package.Name). See $($Package.Url)."
}

function Get-PortableAppsInstallerUrl {
    param($Installer, [int]$TimeoutSec)

    $html = (Invoke-WebRequest -Uri $Installer.LandingPage -UseBasicParsing -Headers (Get-RequestHeaders) -TimeoutSec $TimeoutSec).Content
    $link = Get-PortableAppsPageLinks -Html $html -Path '/redir2' | Where-Object {
        (Get-Prop $_.Parameters 'f') -eq $Installer.FileName -and (Get-Prop $_.Parameters 'a') -eq $Installer.AppId
    } | Select-Object -First 1
    if (-not $link) {
        throw "No verifiable direct link on $($Installer.LandingPage). Download the installer there and pass it with -Package."
    }
    # Pass the public link to the shared downloader with its published filename.
    return "$($link.Uri.AbsoluteUri)#/$($Installer.FileName)"
}
