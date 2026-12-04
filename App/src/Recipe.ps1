#Requires -Version 5.1

# Recipes: vetted, shareable PortableSideloader settings for one app, layered over an upstream
# source without copying its manifest. Shipped recipes live in App\recipes\; private ones in
# Data\recipes\ override a shipped recipe with the same name. The README's Recipes section
# describes the behavior; AGENTS.md describes the recipe format.
#
# Callers set $script:ShippedRecipeDir and $script:PrivateRecipeDir before using these.

# Fields a recipe may supply to an apps.json entry. 'migrate' is read from the recipe directly
# and never merged into an entry; 'id' and 'hold' are personal and never come from a recipe.
$script:RecipeFields  = @('name', 'provider', 'source', 'exe', 'preserve', 'category', 'selfManaged', 'notes')
# Fields compared when offering a recipe to an existing entry. Notes are free text and stay with
# the entry. Name isn't compared: installs fill it in automatically, so nearly every entry would
# "differ", and a display name doesn't change behavior. The entry keeps its own.
$script:CompareFields = @('provider', 'source', 'exe', 'preserve', 'category', 'selfManaged')
$script:RecipeCache   = $null
$script:RecipeWarned  = @{}

function Get-RemoteRecipeCatalog {
    $path = Join-Path $CacheDir 'recipes.json'
    if (-not $Refresh -and (Test-Path -LiteralPath $path)) {
        try {
            $file = Get-Item -LiteralPath $path
            if (([datetime]::UtcNow - $file.LastWriteTimeUtc).TotalHours -lt $bucketCacheHrs) {
                $catalog = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($catalog -isnot [pscustomobject]) { throw 'Invalid recipe catalog' }
                return $catalog
            }
        } catch { Write-Verbose "Refetching unreadable recipe catalog: $_" }
    }

    $repo = 'RubenFixit/portable-sideloader'
    $api = "https://api.github.com/repos/$repo"
    try {
        $request = @{ Headers = Get-RequestHeaders -GitHubApi; TimeoutSec = $TimeoutSec; ErrorAction = 'Stop' }
        $tree = Invoke-RestMethod "$api/git/trees/main?recursive=1" @request
        if ($tree.truncated) { throw 'Incomplete GitHub tree' }
        $entries = [ordered]@{}
        foreach ($node in $tree.tree) {
            if ($node.type -ne 'blob' -or $node.path -notmatch '^App/recipes/([^/]+)\.json$') { continue }
            $key = $Matches[1].ToLowerInvariant()
            $blob = Invoke-RestMethod "$api/git/blobs/$($node.sha)" @request
            $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($blob.content))
            $entries[$key] = $json.TrimStart([char]0xfeff) | ConvertFrom-Json -ErrorAction Stop
            if ($entries[$key] -isnot [pscustomobject]) { throw "Invalid recipe '$key'" }
        }
    } catch {
        Write-Warning "Using bundled recipes because the GitHub catalog could not be loaded: $_"
        return $null
    }

    $temp = Join-Path $CacheDir ([IO.Path]::GetRandomFileName())
    try {
        [IO.Directory]::CreateDirectory($CacheDir) | Out-Null
        $entries | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $temp -Encoding UTF8 -ErrorAction Stop
        Move-Item -LiteralPath $temp -Destination $path -Force -ErrorAction Stop
    } catch { Write-Warning "Could not cache shipped recipes: $_" }
    finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp } }
    return [pscustomobject]$entries
}

function Add-RecipeRecord {
    param($Catalog, $Key, $Data, $Origin, $Path, [version]$ClientVersion)
    $requirement = $Data.PSObject.Properties['minVersion']
    if ($requirement) {
        $minimum = $null
        if (-not [version]::TryParse([string]$requirement.Value, [ref]$minimum) -or $minimum -gt $ClientVersion) {
            Write-Warning "Skipping $Origin recipe '$Key' (minVersion '$($requirement.Value)', running $ClientVersion)."
            return
        }
    }
    $Catalog[$Key] = [pscustomobject]@{
        Key = $Key
        Origin = $Origin
        Path = $Path
        Data = $Data
        Migrations = Get-RecipeMigrationList -Data $Data -Key $Key
    }
}

function Get-AllRecipes {
    if ($null -ne $script:RecipeCache) { return $script:RecipeCache }

    $all = @{}
    $versionFile = Join-Path (Split-Path -Parent $script:ShippedRecipeDir) 'VERSION'
    $clientVersion = [version](Get-Content -LiteralPath $versionFile -Raw).Trim()
    $remote = Get-RemoteRecipeCatalog
    $dirs = @($script:PrivateRecipeDir)
    if ($null -eq $remote) {
        $dirs = @($script:ShippedRecipeDir) + $dirs
    } else {
        foreach ($recipe in $remote.PSObject.Properties) {
            Add-RecipeRecord $all $recipe.Name $recipe.Value 'shipped' "App/recipes/$($recipe.Name).json" $clientVersion
        }
    }
    foreach ($dir in $dirs) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $origin = if ($dir -eq $script:PrivateRecipeDir) { 'private' } else { 'shipped' }
        foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter *.json -File)) {
            try {
                $data = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                Add-RecipeRecord $all $file.BaseName.ToLowerInvariant() $data $origin $file.FullName $clientVersion
            } catch { Write-Warning "Ignoring unreadable recipe $($file.FullName): $_" }
        }
    }
    $script:RecipeCache = $all
    return $all
}

function Get-RecipeMigrationList {
    # Validates the recipe's migrate list. Every "to" must also be preserved, or the next update
    # would replace the data a migration just brought in.
    param($Data, [string]$Key)
    $preserve = @(Get-Prop $Data 'preserve' @())
    $valid = @()
    foreach ($m in @(Get-Prop $Data 'migrate' @())) {
        $from = Get-Prop $m 'from'
        $to   = Get-Prop $m 'to'
        if (-not $from -or -not $to) {
            Write-Warning "Recipe '$Key': a migrate item needs both 'from' and 'to'; ignoring it."
            continue
        }
        if (-not ($preserve | Where-Object { $_ -eq $to })) {
            Write-Warning "Recipe '$Key': migrate target '$to' is not in its preserve list; ignoring it."
            continue
        }
        $valid += [pscustomobject]@{ From = [string]$from; To = [string]$to }
    }
    return , ([object[]]$valid)
}

function Get-Recipe {
    param([string]$Name)
    if (-not $Name) { return $null }
    $all = Get-AllRecipes
    $key = $Name.ToLowerInvariant()
    if ($all.ContainsKey($key)) { return $all[$key] }
    return $null
}

function Get-RecipeScoopId {
    param($Recipe)

    if ((Get-Prop $Recipe.Data 'provider') -ne 'scoop') { return }
    $source = Get-Prop $Recipe.Data 'source'
    $bucket = Get-Prop $source 'bucket'
    $manifest = Get-Prop $source 'manifest'
    if ($bucket -and $manifest) { "$bucket/$manifest" }
}

function Get-ScoopRecipeIndex {
    $recipes = Get-AllRecipes
    $index = @{}
    foreach ($key in ($recipes.Keys | Sort-Object)) {
        $recipe = $recipes[$key]
        $id = Get-RecipeScoopId -Recipe $recipe
        if (-not $id) { continue }
        if (-not $index.ContainsKey($id)) { $index[$id] = @() }
        $index[$id] += $recipe
    }
    return $index
}

function Get-SourceKey {
    # A comparable form of a provider source. Sources are flat objects, so sorted name=value
    # pairs are enough. Case-insensitive, because bucket and manifest names are.
    param($Source)
    if ($null -eq $Source) { return '' }
    $pairs = @($Source.PSObject.Properties | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" })
    return ($pairs -join ';').ToLowerInvariant()
}

function Get-SettingKey {
    # A comparable form of any recipe field value. Lists compare regardless of order.
    param([string]$Field, $Value)
    if ($null -eq $Value) { return '' }
    if ($Field -eq 'source') { return Get-SourceKey $Value }
    if ($Value -is [array]) { return ((@($Value) | ForEach-Object { "$_" } | Sort-Object) -join '|').ToLowerInvariant() }
    return "$Value".ToLowerInvariant()
}

function Find-RecipeForEntry {
    # An entry matches a recipe when both download from the same provider and source.
    param($Entry)
    $provider = Get-Prop $Entry 'provider'
    if (-not $provider) { return $null }
    $sourceKey = Get-SourceKey (Get-Prop $Entry 'source')
    $all = Get-AllRecipes
    foreach ($key in @($all.Keys | Sort-Object)) {
        $r = $all[$key]
        if ((Get-Prop $r.Data 'provider') -ne $provider) { continue }
        if ((Get-SourceKey (Get-Prop $r.Data 'source')) -eq $sourceKey) { return $r }
    }
    return $null
}

function Get-LinkedRecipe {
    # The recipe an entry follows, or $null. Warns once per run when the recipe has gone missing.
    param($Entry)
    $name = Get-Prop $Entry 'recipe'
    if (-not $name) { return $null }
    $recipe = Get-Recipe -Name $name
    if (-not $recipe -and -not $script:RecipeWarned.ContainsKey("$name")) {
        $script:RecipeWarned["$name"] = $true
        Write-Warning "'$($Entry.id)' follows recipe '$name', which no longer exists. Restore it, or copy its settings into the app's apps.json entry."
    }
    return $recipe
}

function Get-EffectiveEntry {
    <#
        The entry with its recipe's settings filled in. Fields set in apps.json always win; the
        recipe only supplies what the entry leaves out. Returns the entry itself when it follows
        no recipe. Never save the result: apps.json must keep only the user's own fields.
    #>
    param($Entry)
    $recipe = Get-LinkedRecipe -Entry $Entry
    if (-not $recipe) { return $Entry }

    $merged = [ordered]@{}
    foreach ($p in $Entry.PSObject.Properties) { $merged[$p.Name] = $p.Value }
    foreach ($field in $script:RecipeFields) {
        $value = Get-Prop $recipe.Data $field
        if ($null -ne $value -and $null -eq (Get-Prop $Entry $field)) { $merged[$field] = $value }
    }
    return [pscustomobject]$merged
}

function Get-SettingOrigin {
    # Where an effective setting comes from, for `show`.
    param($Entry, [string]$Field)
    if ($null -ne (Get-Prop $Entry $Field)) { return 'apps.json' }
    $recipe = Get-LinkedRecipe -Entry $Entry
    if ($recipe -and $null -ne (Get-Prop $recipe.Data $Field)) { return "recipe $($recipe.Key)" }
    return $null
}

function Format-RecipeSetting {
    # Describes a setting in plain words, as an outcome rather than a field name.
    param([string]$Field, $Value)
    switch ($Field) {
        'preserve'    { return "keep $((@($Value)) -join ', ') across updates" }
        'exe'         { return "use $Value as the main program" }
        'category'    { return "menu category $Value" }
        'name'        { return "display name $Value" }
        'selfManaged' {
            if ($Value) { return 'the app updates itself; update only reports new versions' }
            return 'update installs new versions'
        }
        'provider'    { return "download from $Value" }
        'source'      { return "download source $(Format-SettingValue -Field 'source' -Value $Value)" }
        default       { return "$Field $Value" }
    }
}

function Format-SettingValue {
    param([string]$Field, $Value)
    if ($null -eq $Value) { return '(none)' }
    if ($Field -eq 'source') {
        return (@($Value.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ', ')
    }
    if ($Value -is [array]) { return (@($Value) -join ', ') }
    return "$Value"
}

function Compare-EntryToRecipe {
    <#
        Sorts the recipe's settings into what it would add to the entry, what the entry already
        has, and what the entry sets differently.
    #>
    param($Entry, $Recipe)
    $adds = @(); $same = @(); $differs = @()
    foreach ($field in $script:CompareFields) {
        $theirs = Get-Prop $Recipe.Data $field
        if ($null -eq $theirs) { continue }
        $yours = Get-Prop $Entry $field
        if ($null -eq $yours) {
            $adds += [pscustomobject]@{ Field = $field; Value = $theirs }
        } elseif ((Get-SettingKey $field $yours) -eq (Get-SettingKey $field $theirs)) {
            $same += $field
        } else {
            $differs += [pscustomobject]@{ Field = $field; Yours = $yours; Recipe = $theirs }
        }
    }
    return [pscustomobject]@{ Adds = $adds; Same = $same; Differs = $differs }
}

function Format-ByteSize {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:N0} KB' -f ($Bytes / 1KB) }
    return "$([int]$Bytes) bytes"
}

function Get-TreeSummary {
    param([string]$Path)
    $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue)
    $bytes = [long](($files | Measure-Object -Property Length -Sum).Sum)
    return [pscustomobject]@{ Count = $files.Count; Bytes = $bytes }
}

function Test-FolderEmpty {
    param([string]$Path)
    return -not (Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Get-PendingMigrations {
    <#
        The recipe's migrations that can run now: the old location exists and has data, and the
        portable location doesn't exist yet or is empty, so existing portable data is never
        overwritten.
    #>
    param($Recipe, [string]$AppDir, [string]$Id)
    $pending = @()
    foreach ($m in @($Recipe.Migrations)) {
        $from = [Environment]::ExpandEnvironmentVariables($m.From)
        $to   = Join-Path $AppDir $m.To
        if (-not (Test-Path -LiteralPath $from -PathType Container)) { continue }
        if (Test-FolderEmpty $from) { continue }
        if (Test-Path -LiteralPath $to -PathType Leaf) { continue }
        if ((Test-Path -LiteralPath $to) -and -not (Test-FolderEmpty $to)) { continue }
        $summary = Get-TreeSummary $from
        $pending += [pscustomobject]@{
            From        = $from
            FromDisplay = $m.From
            To          = $to
            ToDisplay   = "$Id\$($m.To)"
            Bytes       = $summary.Bytes
            Files       = $summary.Count
        }
    }
    # Plain return: callers collect with @(), which a unary comma here would nest.
    return $pending
}

function Read-Choice {
    <#
        A single-letter choice. Enter takes the default; -Yes takes the unattended choice without
        asking. The default letter is shown in capitals.
    #>
    param([string]$Prompt, [string[]]$Letters, [string]$Default, [string]$Unattended)
    if ($Yes) { return $Unattended }
    $shown = @($Letters | ForEach-Object { if ($_ -eq $Default) { $_.ToUpperInvariant() } else { $_ } }) -join '/'
    while ($true) {
        $answer = Read-Host "    $Prompt [$shown]"
        if (-not $answer) { return $Default }
        $letter = $answer.Trim().Substring(0, 1).ToLowerInvariant()
        if ($Letters -contains $letter) { return $letter }
    }
}

function Get-AppProcessName {
    param($Entry, [string]$AppDir)
    $exe = Get-Prop $Entry 'exe'
    if (-not $exe -and (Test-Path -LiteralPath $AppDir)) {
        $found = Get-MainExecutable -AppDir $AppDir -Name (Get-Prop $Entry 'name' $Entry.id)
        if ($found) { $exe = $found.Name }
    }
    if (-not $exe) { return $null }
    return [IO.Path]::GetFileNameWithoutExtension($exe)
}

function Wait-AppClosed {
    <#
        Returns $true once no process with the app's name is running. Checks by name rather than
        path on purpose: a normal install of the same app reads the same settings, so it must be
        closed too. With -Yes it doesn't wait, and returns $false if the app is running.
    #>
    param([string]$ProcessName, [string]$Label)
    if (-not $ProcessName) { return $true }
    while (Get-Process -Name $ProcessName -ErrorAction SilentlyContinue) {
        if ($Yes) {
            Write-Host "    $Label is running, so its settings were not brought in. The next update will offer again." -ForegroundColor Yellow
            return $false
        }
        $answer = Read-Host "    $Label is running. Close it, then press Enter to retry (or type s to skip)"
        if ($answer -match '^\s*s') { return $false }
    }
    return $true
}

function Invoke-DataMigration {
    <#
        Copies the old data into a temporary folder next to its destination, checks the copy
        matches, renames it into place, and for a move deletes the original. If anything fails
        before the rename, the temporary folder is removed and the original is untouched.
    #>
    param([Parameter(Mandatory)]$Migration, [ValidateSet('Move', 'Copy')][string]$Mode)

    $to = $Migration.To
    $parent = Split-Path -Parent $to
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $temp = Join-Path $parent (".sideload-migrate-" + [guid]::NewGuid().ToString('N'))

    try {
        Copy-DirectoryContent -Source $Migration.From -Destination $temp -Activity 'Copying settings'
        $original = Get-TreeSummary $Migration.From
        $copy     = Get-TreeSummary $temp
        if ($original.Count -ne $copy.Count -or $original.Bytes -ne $copy.Bytes) {
            throw "the copy doesn't match the original ($($original.Count) files, $($original.Bytes) bytes vs $($copy.Count) files, $($copy.Bytes) bytes)"
        }
        # The destination is empty or missing - Get-PendingMigrations guarantees it.
        if (Test-Path -LiteralPath $to) { Remove-Item -LiteralPath $to -Recurse -Force }
        Rename-Item -LiteralPath $temp -NewName (Split-Path -Leaf $to)
    } catch {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    }

    $leftover = @()
    if ($Mode -eq 'Move') {
        try { Remove-Item -LiteralPath $Migration.From -Recurse -Force } catch { }
        if (Test-Path -LiteralPath $Migration.From) {
            $leftover = @(Get-ChildItem -LiteralPath $Migration.From -Recurse -File -Force -ErrorAction SilentlyContinue |
                ForEach-Object { $_.FullName })
            if ($leftover.Count -eq 0) { $leftover = @($Migration.From) }
        }
    }
    return [pscustomobject]@{ Leftover = $leftover }
}

function Write-MigrationQuestion {
    param([object[]]$Pending, [string]$Label)
    foreach ($m in $Pending) {
        Write-Host "  $Label stores its settings outside PortableApps, in $($m.FromDisplay) ($(Format-ByteSize $m.Bytes))."
    }
    Write-Host '    Bring them into PortableApps so they travel with the collection?'
    Write-Host "      [M]ove  - only the portable $Label uses them" -ForegroundColor Gray
    Write-Host "      [C]opy  - $Label is also installed normally on this computer" -ForegroundColor Gray
    Write-Host '      [S]kip' -ForegroundColor Gray
}

function Read-MigrationMode {
    # Returns 'Move', 'Copy', or $null for skip. -Yes copies: a copy can't lose anything.
    $choice = Read-Choice -Prompt 'Choice' -Letters @('m', 'c', 's') -Default 'm' -Unattended 'c'
    switch ($choice) {
        'm' { return 'Move' }
        'c' { return 'Copy' }
        default { return $null }
    }
}

function Invoke-PendingMigrations {
    <#
        Runs a recipe's pending migrations for one app. Asks move, copy or skip unless -Mode is
        given. Returns $true when nothing is left pending.
    #>
    param($Entry, $Recipe, [string]$Root, [string]$Mode)

    $id     = $Entry.id
    $appDir = Join-Path $Root $id
    $label  = Get-Prop (Get-EffectiveEntry $Entry) 'name' $id
    $pending = @(Get-PendingMigrations -Recipe $Recipe -AppDir $appDir -Id $id)
    if ($pending.Count -eq 0) { return $true }

    if (-not $Mode) {
        Write-Host ''
        Write-MigrationQuestion -Pending $pending -Label $label
        if ($DryRun) {
            Write-Host '    -DryRun: nothing moved or copied.' -ForegroundColor DarkGray
            return $false
        }
        $Mode = Read-MigrationMode
        if (-not $Mode) {
            Write-Host "    skipped. To do this later: $script:CommandName adopt '$id'" -ForegroundColor DarkGray
            return $false
        }
    }

    $process = Get-AppProcessName -Entry (Get-EffectiveEntry $Entry) -AppDir $appDir
    if (-not (Wait-AppClosed -ProcessName $process -Label $label)) {
        if (-not $Yes) { Write-Host "    skipped. To do this later: $script:CommandName adopt '$id'" -ForegroundColor DarkGray }
        return $false
    }

    $allDone = $true
    foreach ($m in $pending) {
        try {
            $result = Invoke-DataMigration -Migration $m -Mode $Mode
            if ($Mode -eq 'Move') {
                Write-Host "    moved settings into $($m.ToDisplay)" -ForegroundColor Green
                if ($result.Leftover.Count -gt 0) {
                    Write-Host "    ! some files in $($m.From) couldn't be deleted. Your settings are safe in $($m.ToDisplay); delete these by hand:" -ForegroundColor Yellow
                    foreach ($f in ($result.Leftover | Select-Object -First 5)) { Write-Host "      $f" -ForegroundColor DarkGray }
                    if ($result.Leftover.Count -gt 5) { Write-Host "      ... and $($result.Leftover.Count - 5) more" -ForegroundColor DarkGray }
                }
            } else {
                Write-Host "    copied settings into $($m.ToDisplay)" -ForegroundColor Green
                Write-Host "    the original in $($m.FromDisplay) is no longer used by the portable app; delete it if $label isn't also installed normally" -ForegroundColor DarkGray
            }
        } catch {
            $allDone = $false
            Write-Host "    could not bring in $($m.FromDisplay): $($_.Exception.Message)" -ForegroundColor Red
            Write-Host '    nothing was changed there.' -ForegroundColor DarkGray
        }
    }
    return $allDone
}

function Invoke-RecipeOffer {
    <#
        Offers a recipe to an entry that doesn't follow one yet. Asks every question first and
        changes nothing until all are answered, so Skip at any point leaves the entry as it was.
        Returns $true when the recipe was applied.
    #>
    param($Manifest, $Entry, $Recipe, [string]$Root)

    $id      = $Entry.id
    $label   = Get-Prop $Entry 'name' $id
    $appDir  = Join-Path $Root $id
    $cmp     = Compare-EntryToRecipe -Entry $Entry -Recipe $Recipe
    $pending = @(Get-PendingMigrations -Recipe $Recipe -AppDir $appDir -Id $id)
    $adds    = @($cmp.Adds)
    $differs = @($cmp.Differs)
    $skipLine = "    skipped. To do this later: $script:CommandName adopt '$id' $($Recipe.Key)"

    Write-Host ''
    $useRecipe = $false
    $mode = $null

    if ($differs.Count -gt 0) {
        Write-Host "  $label has a recommended portable setup."
        if ($adds.Count -gt 0) {
            Write-Host '    It adds:'
            foreach ($a in $adds) { Write-Host "      $(Format-RecipeSetting $a.Field $a.Value)" -ForegroundColor Gray }
        }
        Write-Host '    It differs from your settings:'
        $w  = ($differs | ForEach-Object { $_.Field.Length } | Measure-Object -Maximum).Maximum
        $yw = ($differs | ForEach-Object { (Format-SettingValue $_.Field $_.Yours).Length } | Measure-Object -Maximum).Maximum
        foreach ($d in $differs) {
            Write-Host ("      {0}   yours: {1}   recipe: {2}" -f $d.Field.PadRight($w),
                (Format-SettingValue $d.Field $d.Yours).PadRight($yw), (Format-SettingValue $d.Field $d.Recipe)) -ForegroundColor Gray
        }
        $what = (@($differs | ForEach-Object { $_.Field }) -join ', ')
        Write-Host "      [K]eep yours  - follow the recipe, but keep your $what" -ForegroundColor Gray
        Write-Host "      [U]se recipe  - follow the recipe and replace your $what" -ForegroundColor Gray
        Write-Host '      [S]kip        - change nothing for now' -ForegroundColor Gray
        if ($DryRun) {
            Write-Host '    -DryRun: nothing changed.' -ForegroundColor DarkGray
            return $false
        }
        $choice = Read-Choice -Prompt 'Choice' -Letters @('k', 'u', 's') -Default 'k' -Unattended 'k'
        if ($choice -eq 's') { Write-Host $skipLine -ForegroundColor DarkGray; return $false }
        $useRecipe = $choice -eq 'u'

        if ($pending.Count -gt 0) {
            Write-Host ''
            Write-MigrationQuestion -Pending $pending -Label $label
            $mode = Read-MigrationMode
            if (-not $mode) { Write-Host $skipLine -ForegroundColor DarkGray; return $false }
        }
    } elseif ($pending.Count -gt 0) {
        Write-MigrationQuestion -Pending $pending -Label $label
        $others = @($adds | Where-Object { $_.Field -notin @('preserve', 'provider', 'source') })
        if ($others.Count -gt 0) {
            Write-Host '    This also applies the recommended portable setup:'
            foreach ($a in $others) { Write-Host "      $(Format-RecipeSetting $a.Field $a.Value)" -ForegroundColor Gray }
        }
        if ($DryRun) {
            Write-Host '    -DryRun: nothing moved or copied.' -ForegroundColor DarkGray
            return $false
        }
        $mode = Read-MigrationMode
        if (-not $mode) { Write-Host $skipLine -ForegroundColor DarkGray; return $false }
    } elseif ($adds.Count -gt 0) {
        Write-Host "  $label has a recommended portable setup that adds:"
        foreach ($a in $adds) { Write-Host "      $(Format-RecipeSetting $a.Field $a.Value)" -ForegroundColor Gray }
        if ($DryRun) {
            Write-Host '    -DryRun: nothing changed.' -ForegroundColor DarkGray
            return $false
        }
        if (-not (Confirm-Action 'Use it?' -DefaultYes)) { Write-Host $skipLine -ForegroundColor DarkGray; return $false }
    } else {
        Write-Host "  $label's settings already match the recommended portable setup."
        if ($DryRun) {
            Write-Host '    -DryRun: nothing changed.' -ForegroundColor DarkGray
            return $false
        }
        if (-not (Confirm-Action 'Follow it from now on, so future fixes apply automatically?' -DefaultYes)) {
            Write-Host $skipLine -ForegroundColor DarkGray
            return $false
        }
    }

    # Record the recipe before migrating, so the preserve rule is active before the folder
    # exists and the update that follows can't replace it.
    $Entry | Add-Member -NotePropertyName 'recipe' -NotePropertyValue $Recipe.Key -Force
    foreach ($field in @($cmp.Same)) { $Entry.PSObject.Properties.Remove($field) }
    if ($useRecipe) { foreach ($d in $differs) { $Entry.PSObject.Properties.Remove($d.Field) } }
    Save-AppManifest -Manifest $Manifest -Path $ManifestPath
    Write-Host "    $label now follows the recipe '$($Recipe.Key)'" -ForegroundColor Green
    if (-not $useRecipe -and $differs.Count -gt 0) {
        Write-Host "    kept your $((@($differs | ForEach-Object { $_.Field })) -join ', ')" -ForegroundColor DarkGray
    }

    if ($mode) { $null = Invoke-PendingMigrations -Entry $Entry -Recipe $Recipe -Root $Root -Mode $mode }
    return $true
}

function Get-LostPreservePaths {
    <#
        Paths the last install or update kept that the current settings no longer keep, and that
        still exist in the app folder. An update would replace them.
    #>
    param($Entry, $Upstream, [string]$AppDir)
    $marker = Get-SideloadMarker -AppDir $AppDir
    # Plain returns: callers collect with @(), which a unary comma here would nest.
    if (-not $marker -or $null -eq $marker.PSObject.Properties['preserve']) { return }
    $before  = @(Get-Prop $marker 'preserve' @()) | Where-Object { $_ }
    # No @() wrap - Get-PreserveList already returns an array, and re-wrapping would nest it.
    $current = Get-PreserveList -Entry $Entry -Upstream $Upstream
    $lost = @($before | Where-Object {
        $path = $_
        -not ($current | Where-Object { $_ -eq $path }) -and (Test-Path -LiteralPath (Join-Path $AppDir $path))
    })
    return $lost
}
