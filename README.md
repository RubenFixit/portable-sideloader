# portable-sideloader

Package and auto-update manually added apps in your PortableApps.com menu — the ones the official updater skips.

The PortableApps.com Platform checks for updates by reading `PackageVersion` from each app's `appinfo.ini` and comparing it against a central database at a hardcoded `portableapps.com/updater/` URL, keyed by `AppID`. There is no supported way to add your own entries, so apps you dropped into the directory yourself are silently skipped forever.

This tool maintains those apps in parallel, without touching the Platform.

## Before you sideload

- **Check the [PortableApps catalog](https://portableapps.com/apps) first.** An official package has a launcher that handles portability for you; use it whenever one exists.
- **Sideloading doesn't make an app portable.** It installs and updates the vendor's portable build. If the app writes settings to the registry or `%APPDATA%`, they stay on that computer.
- **Prefer a recipe.** A [recipe](#recipes) records where an app keeps its settings in a portable install. Without one, Scoop manifests describe a Scoop install, not a PortableApps one, so check where the app stores its settings and pass `-Preserve` to keep that folder across updates.

## Initial installation

Download the latest release ZIP from the [GitHub Releases page](https://github.com/RubenFixit/portable-sideloader/releases), then extract its `PortableSideloader\` folder directly under the PortableApps directory:

```text
C:\Users\<you>\PortableApps\PortableApps\PortableSideloader\
  PortableSideloader.exe
  App\
  Data\
  tools\
```

Run the launcher once from that folder:

```powershell
cd C:\Users\<you>\PortableApps\PortableApps\PortableSideloader
.\PortableSideloader.exe
```

On first launch it creates `Data\`, discovers the surrounding PortableApps directory, and registers PortableSideloader in its local app registry. It is a sideloaded utility, not a PAF installer, so launch it directly or create a shortcut to `PortableSideloader.exe` in the PortableApps menu. Your personal registry and settings remain in `Data\` and are not included in release packages.

When no PortableApps root is configured, sideloader infers it from this layout: the installed `PortableSideloader\` folder is under `PortableApps\PortableApps\`, and the app root is the `PortableApps` directory two levels above it. It confirms the directory is named `PortableApps` and that its parent contains `Start.exe`. If the collection uses a different layout, pass `-PortableAppsRoot` or set `portableAppsRoot` in `Data\apps.json`.

## Usage

One entry point for every command. `find` is an alias for `search`, and `info` is an alias for `show`.

```powershell
cd App
.\sideload.ps1 ls                    # app folders, installed versions, and who manages them
.\sideload.ps1 search slicer         # search recipes, Scoop, and the PortableApps.com App Directory
.\sideload.ps1 find 7-zip -Interactive  # browse search results with the arrow keys
.\sideload.ps1 search 7-zip -PortableApps  # search only the PortableApps.com App Directory
.\sideload.ps1 show OrcaSlicer       # managed app details, including the upstream version
.\sideload.ps1 show 7-ZipPortable    # local PortableApps package details
.\sideload.ps1 show portableapps/7-zip_portable  # available PortableApps package
.\sideload.ps1 show Main/git         # available Scoop package
.\sideload.ps1 show recipe/orcaslicer # portable setup and available version
.\sideload.ps1 explain <url>         # show what a URL infers to, and test it live
.\sideload.ps1 adopt git Main/git     # register an existing folder using a Scoop manifest
.\sideload.ps1 adopt OrcaSlicer       # review a source or apply a recipe
.\sideload.ps1 install orcaslicer     # install from a recipe, Scoop manifest, or URL
.\sideload.ps1 path OrcaSlicer       # add its executable directory to the user PATH
.\sideload.ps1 path git -Path Git\cmd,Git  # add explicit PortableApps-root paths
.\sideload.ps1 path git -Remove         # remove all PATH entries under the app folder
.\sideload.ps1 update                # review unmanaged apps and check for updates
.\sideload.ps1 remove UserBenchMark -KeepData
.\sideload.ps1 categorize -Import    # pull Platform categories into apps.json
.\sideload.ps1 categorize            # push apps.json categories to the Platform
.\sideload.ps1 hold MyApp -Reason "licensed edition"
.\sideload.ps1 bump OrcaSlicer 2.4.2  # record a version without installing anything
.\sideload.ps1 restore OrcaSlicer -List
.\sideload.ps1 export OrcaSlicer     # save an app's settings as a recipe in Data\recipes\
```

Useful flags: `-DryRun`, `-Yes`, `-AddToPath`, `-Remove`, `-KeepData`, `-NoBackup`, `-Refresh`, `-Bucket`, `-Id`, `-DisplayName`, `-WatchUrl`, `-VersionPattern`, `-Preserve`, `-Category`, `-SelfManaged`, `-Package`, `-PackageVersion`, `-PortableAppsRoot`, `-DataDir`, `-ConfigPath`, `-LocalConfigPath`.

### Apps already in your PortableApps folder

`ls` labels apps as **PortableSideloader**, **PortableApps.com**, or **Unmanaged**. It uses the local registry for PortableSideloader apps and `App\AppInfo\appinfo.ini` to recognize PortableApps-format folders. Discovery skips the Platform's shared `CommonFiles` folder. Update official packages from the PortableApps.com Platform.

`search <name> -PortableApps` searches the public [PortableApps.com App Directory](https://portableapps.com/apps). Package details include the official app page, where you can get the installer. Use `-Refresh` to refresh the cached directory. For a package already on disk, `show <folder>` reads its details without an internet lookup. You can also use the package's AppID. If multiple copies share that ID, use their folder names to select a specific copy.

`search` and `find` list each app's name, source, and package ID. A `Scoop*` result has a recipe for the same bucket and manifest, and appears once when both match the search. Pass the ID to `show` or `info` to see package details and any matching recipes. With an unqualified name, `show` checks installed apps first and lists the source choices if several available packages match exactly.

Add `-Interactive` to `search` or `find` to browse the same results in the same order. Use **Up/Down** to move, **Right** to open details, and **Left** to go back or exit from the results. **Enter**, **Esc**, and **Q** also work. The details view shows the full package ID if the result row is clipped. The picker uses a terminal that supports virtual terminal output. Redirected input or output uses the plain list.

From either the result list or details, **C** copies the selected package ID and **B** opens the homepage, official app page, or install guide when available. **I** opens the install flow for the selected package. A Scoop package with one matching recipe uses that recipe.

Install an official PortableApps.com listing with `install portableapps/<directory-name>`, for example `install portableapps/7-zip_portable`. PortableSideloader downloads the default `.paf.exe` from the public app page, verifies the published SHA-256, and opens the official wizard with your PortableApps folder selected. You can also supply the matching downloaded installer with `-Package <path>`. If you choose to launch the app at the end of setup, it can stay open after the CLI returns. The Platform owns the installed package and handles its updates.

`adopt <folder> [source]` registers a folder you already have. The source can be a recipe name, a Scoop manifest such as `Main/git`, or a direct download URL. Omit it to review a suggested source or choose one yourself. For a Scoop manifest, PortableSideloader shows the download and the paths the manifest keeps before you register. If you add paths, it saves the combined list in your app settings. When `install` finds an existing folder, it warns you and opens the adoption workflow with the selected source.

`update` also discovers unmanaged folders. Choose **Adopt app** at the prompt to review an update source for one of them.

You can also skip a folder for now or ignore it in future scans. Ignore is useful for apps you manage yourself or through another tool such as Scoop. Use `update '<folder name>'` to review an ignored folder again. Newly registered apps are checked in the same run. Replacing the app files still requires a separate confirmation, so review what the app needs to keep when you register it. `-DryRun` and `-Yes` list unmanaged folders without registering or prompting for them.

`path <app>` adds the detected executable directory by default. Use one or more `-Path` values to add explicit directories instead; relative values resolve from the PortableApps root and absolute values are accepted as-is. Use `path <app> -Remove` to remove all PATH entries under that app's folder, or combine `-Remove` with `-Path` to remove only specific entries. Removing an app also removes its PATH entries automatically. For example, Git may need both `Git\cmd` for command-line tools and `Git` for `git-bash.exe` (pass multiple values as a comma-separated list):

```powershell
.\sideload.ps1 path git -Path Git\cmd,Git
```

For Git and similar shell-heavy tools, Scoop is usually the better choice. Scoop's shims and user-context PATH management are part of its normal installation model. A portable Git install can still be useful when Git needs to travel with the PortableApps collection, but direct PATH entries into that collection need to be removed or refreshed when the collection moves.

If the PortableApps Platform removes an app outside sideloader, the next `update` reports its missing folder and asks whether to reinstall it; answering No removes the stale entry from `Data\apps.json`. Set `settings.confirmExternalRemoval` to `false` in `App\config.json` or `Data\config.local.json` to remove those entries automatically.

After a successful install, sideloader asks whether the installed app's executable directory should be added to the current user's PATH. Use `-AddToPath` on `install` to add it without a prompt. `path <app>` adds an existing managed app, or an app folder already present directly under the PortableApps root, including standard PortableApps packages. Sideloader invokes Chocolatey's `refreshenv` helper when available, refreshing the sideloader process itself. Windows does not allow an executable to modify the environment of the PowerShell process that launched it, so the invoking terminal still needs to be reopened (or run its own `refreshenv`) to see the change.

## Adding an app that isn't in PortableApps

There are five options, from least to most effort:

| Option | Effort | Best for |
|---|---|---|
| Add a private entry to `Data\apps.json` | Lowest | Personal or licensed apps, experiments, or quick local fixes |
| Contribute a [recipe](#recipes) to `App\recipes\` | Low | Scoop apps whose portable setup you've worked out, such as which folders to keep |
| Contribute a manifest to the [PortableSideloader bucket](bucket/), plus a recipe | Low | Apps with no manifest anywhere that other users would want |
| Contribute a manifest to a Scoop bucket, plus a recipe | Medium | Apps that fit Scoop's model and are useful to its wider community |
| Build and contribute a PAF package | Highest | Truly portable, redistributable apps that deserve full PortableApps integration |

- **A private `apps.json` entry** is fastest because there's no review process.
- **A recipe** shares what you've worked out about running the app portably, on top of an existing download source. `export <app>` writes one from a working entry.
- **The PortableSideloader bucket** makes an app with no upstream manifest searchable and reusable. The manifest stays a plain Scoop manifest, and its portable setup goes in a recipe that points at it. That keeps the manifest ready to move to an official Scoop bucket as-is; only the recipe's `bucket` changes.
- **A Scoop bucket** makes sense when the app is useful beyond PortableApps. Scoop already has conventions for [`checkver`, `autoupdate`, hashes, architectures, dependencies, shims, and `persist`](https://github.com/ScoopInstaller/Scoop/wiki/App-Manifests). The manifest describes a Scoop install, so add a recipe that points at it to give PortableSideloader users the portable setup, such as which folders to keep.
- **A PAF package** gives the deepest PortableApps integration but takes much more work: launcher configuration, `AppInfo` metadata, icons, installer setup, default data, portability testing, packaging, and ongoing maintenance. PortableApps.com provides [development resources](https://portableapps.com/development) for this.

You can move through these in stages. Start with a private entry, export it as a recipe once it works, and contribute it to Scoop or package it for PortableApps later if the extra effort is worth it.

## Recipes

A recipe is a vetted portable setup for one app: where to download it, which folders to keep across updates, and where the app keeps its settings when it isn't installed portably. It layers on top of a download source, such as a Scoop manifest, without copying it. PortableSideloader fetches shipped recipes from `App\recipes\` on GitHub and caches them for `bucketCacheHours` (24 hours by default). Use `-Refresh` to fetch them again immediately. If a fetch fails, it uses the recipes bundled with your installation. Your own recipes in `Data\recipes\` take precedence.

A recipe can specify `minVersion`, the earliest PortableSideloader version that supports its settings. The script skips recipes that require a newer version or specify an invalid minimum. Recipes without this field work with any version that supports recipe discovery.

See the [recipes README](App/recipes/README.md) for app-specific setup and preservation notes.

- **`install <recipe>`** checks recipes before buckets. Your `apps.json` entry stores the recipe name and any settings you override.
- **Recipes are read on every run**, so fixes to a recipe reach apps that already follow it.
- **`update` offers a matching recipe** to an app that doesn't follow one, when both download from the same source. It shows what would change, and asks before changing anything. Where your settings differ, you choose to keep yours, use the recipe's, or skip. A skipped offer comes back on the next update. Run `adopt <app> [recipe]` to apply a recipe to a managed app.
- **`export <app>`** writes an app's working settings out as a recipe in `Data\recipes\`.

### Bringing settings into PortableApps

When a recipe has a `migrate` list and the app's settings exist in the old location, the install or the offer asks:

```
ExampleApp stores its settings outside PortableApps, in %APPDATA%\ExampleApp (3.6 MB).
  Bring them into PortableApps so they travel with the collection?
    [M]ove  - only the portable ExampleApp uses them
    [C]opy  - ExampleApp is also installed normally on this computer
    [S]kip
```

The data is copied to a temporary folder and checked against the original before it's put in place, so a failure leaves the original untouched. It only happens while the app is closed, and never into a folder that already has data.

Know the risks before choosing:

- **Move leaves nothing in the old location.** A normal install of the same app on that computer reads the old location, so after a move it starts with no settings. Backups taken before each update cover the app folder, but not the old location.
- **Copy leaves two sets of settings**, which change separately from then on. The original stays until you delete it.
- **`-Yes` applies matching recipes without asking.** It always copies, and keeps your own settings where they differ from the recipe. On a computer without a normal install, that leaves the original behind for you to delete. If the app is running, it skips the copy and tries again on the next run.
- **Settings go wherever the collection goes.** If PortableApps is in a synced folder or on a USB drive, the settings are uploaded or carried with it, including saved sign-ins and tokens.

## Using an AI agent to add apps

[`AGENTS.md`](AGENTS.md) tells AI coding agents, such as Claude Code or Codex, how to add apps to this repository. Most agents read it automatically when they work here. It covers choosing between a recipe and a bucket manifest, researching how an app runs portably, the recipe format, and testing in a sandbox.

Open an agent in a clone of this repository and ask for what you want:

```text
Add a recipe for OrcaSlicer.
Add MyApp to the bucket with a recipe. Its releases are at https://github.com/owner/myapp.
Check whether Obsidian can be added, and tell me what you'd add before changing anything.
```

The agent checks the PortableApps catalog first, and stops if an official package exists or the app can't run portably. Before accepting its work, review:

- **The folders in `preserve` and `migrate`**, and the source the agent cites for them. These decide what survives updates and where your settings are moved from.
- **How the agent verified it.** It should test on a copy and ask before launching a downloaded program. Trust a recipe less if it was only taken from documentation.
- **The changed files.** Expect only `App\recipes\`, `bucket\`, and occasionally `bucket\README.md`. Nothing under `Data\` should change.

## Adding a source without touching the code

Point it at any download URL and it works out how to track updates:

```
> .\sideload.ps1 explain https://github.com/OrcaSlicer/OrcaSlicer/releases/download/v2.4.2/OrcaSlicer_Windows_V2.4.2_x64_portable.zip

    rule       github-release-asset
    provider   github
    version    2.4.2  (matched 'semver3')
    source
      repo              OrcaSlicer/OrcaSlicer
      assetPattern      ^OrcaSlicer_Windows_V\d+\.\d+\.\d+_x64_portable\.zip$

    live check:
      resolves to 2.4.2
```

It finds the version inside the filename, then rebuilds the filename as a regex with everything except the version escaped. That regex matches other releases of the same file and nothing else — much tighter than hunting for a bare `\d+\.\d+\.\d+` across a whole page.

For a non-API host, the same derivation produces a watch page and a URL template:

```
> .\sideload.ps1 explain https://files.openscad.org/OpenSCAD-2021.01-x86-64.zip

    rule       generic-url
    provider   url
    version    2021.01  (matched 'calver')
    source
      watchUrl          https://files.openscad.org/
      versionPattern    OpenSCAD-(?<version>20\d{2}[.-]\d{2}(?:[.-]\d+)?)-x86-64\.zip
      urlTemplate       https://files.openscad.org/OpenSCAD-{version}-x86-64.zip
```

When a URL carries no version at all, it says so rather than guessing:

```
    ! No version found in 'UsbTreeView_x64.zip'. Updates cannot be tracked from this URL alone -
      pass -WatchUrl and -VersionPattern, or edit the entry in apps.json.
```

`explain` never writes anything. `install <url>` and `adopt <folder> <url>` run the same inference and show it before asking to proceed.

## Layout

Code and data are separated so the tool can eventually update itself without destroying your setup — the same `App\` / `Data\` split the Platform uses, enforced by the same `preserve` mechanism this tool applies to every other app.

```
portable-sideloader\
  PortableSideloader.exe    launcher stub (tools\build.ps1)
  tools\                    build and release scripts
  App\                      replaced wholesale on update
    sideload.ps1
    config.json             shipped defaults
    VERSION                 what `update` compares against for itself
    src\*.ps1
    Launcher\Launcher.cs
  Data\                     yours, never touched
    apps.json               the registry (self entry comes from config on first run)
    config.local.json       your overrides
    state.json  cache\  backups\  update\
```

Run `App\sideload.ps1` from anywhere; it finds `Data\` as a sibling. `-DataDir` overrides that, which is also how you point two checkouts at one registry.

## The launcher stub

```powershell
.\tools\build.ps1
```

Compiles `PortableSideloader.exe` (~15 KB) using the `csc.exe` that ships with Windows — no SDK, no package manager, no admin. Drop the folder into your PortableApps directory and the Platform picks up the exe; right-click it and tick **Start Automatically** for prompt-on-launch.

It exists for three reasons, none of them cosmetic:

1. **The Platform launches executables, never `.ps1` files.** You need a stub regardless of how the code is organised, which is why keeping everything behind one script costs nothing.
2. **It applies a staged self-update before any script loads.** A running process can't overwrite its own files, so updates stage into `Data\update\` and get swapped in here — the one moment nothing holds them open. The stub can't overwrite *itself* either, so it renames itself to `.old` and drops the new one in; that takes effect on the next launch, and the `.old` is cleaned up then too.

If an older launcher reports access denied under `App.replaced`, rename that folder to `App.replaced.backup` and retry `update`. That folder is a backup from an earlier swap. Leave `App` and `Data` in place.

After a successful swap, the launcher removes its own old backups when Windows allows it. A later update retries cleanup for backups that are still locked.
3. **It starts PowerShell with `-ExecutionPolicy Bypass`**, so a `.ps1` carrying Mark-of-the-Web from a GitHub download can't be blocked.

With no arguments — how the Platform starts it — it runs `update`, then waits for a keypress so the summary is readable. With arguments it passes them straight through and doesn't pause, so `PortableSideloader.exe ls` behaves like the script. Exit codes propagate either way. `PortableSideloader.exe -V` and `--version` print the installed version without invoking PowerShell.

## Configuration

`App\config.json` holds the shipped defaults; `Data\config.local.json` layers your overrides on top. Adding a host, a version shape, a bucket, or changing a path should never mean editing a `.ps1` — or losing your edits when the code updates.

Merge rules: **scalars replace**, **nested objects merge key by key**, and **arrays put your entries first**, dropping shipped entries that share a `name`. So a local host rule wins, a local bucket named `Extras` replaces the shipped one, and anything you don't mention keeps the shipped default *and keeps receiving updates to it*. See `Data\config.local.example.json`.

- **`settings`** — paths, timeouts, `staleDays`, user agent, and the 7-Zip search list (supports `%ENVVAR%` and a `<root>` placeholder for the PortableApps directory). Command-line parameters override these.

  `autoUpdateSelf` defaults to `true`. When the launcher starts an `update` command, it checks this setting first, stages a newer portable-sideloader release if available, relaunches, and only then checks the rest of the registry. `update -DryRun` reports the self-update without staging it.
- **`buckets`** — name, `manifestUrl` template, `indexRepo`, optional `branch`, and a `rank` used to break search ties. Add your own bucket here and `search`/`install` pick it up.

The shipped `RubenFixit` bucket points at this repository's `bucket\` directory. Put manifests there for apps that are not in Scoop yet; they become available to `search` and `install` after the bucket index refreshes. Each manifest has a matching recipe for its portable setup, so the manifest itself can later be proposed to Scoop Main or Extras unchanged; only the recipe is then pointed at the new bucket.

The recommended flow is bucket-first: add the manifest, install by bucket name, and let the bucket be the update source. The sideloader does not rewrite bucket manifests during `update`; it only reads them. This keeps app updates separate from repository writes and credentials. GitHub Actions runs `tools\Update-Bucket.ps1 -Apply` daily and can also be started manually from the Actions tab, then commits changed manifests. Once that commit is visible, the next sideloader update sees it.

The updater reads each manifest's standard `checkver` and `autoupdate` fields, so manifests stay plain Scoop manifests. Preview changes with `tools\Update-Bucket.ps1`; add `-Apply` to write updated `version`, `url`, and `hash` values. GitHub asset digests are used when published; otherwise the updater downloads the artifact to calculate the SHA-256 before writing it.
- **`versionPatterns`** — the ordered regex library used to spot a version. First hit wins, so put your own at the top. Use `(?: )` for grouping; numbered groups would break the derived regexes.
- **`hosts`** — ordered rules matched against a download URL to pick a provider. Named captures are available as `${name}`, alongside derived tokens `${assetRegex}`, `${filenameRegex}`, `${urlTemplate}` and `${watchUrl}`.

`Data\apps.json` is the per-app registry — yours, untracked. On a fresh install, the built-in self entry from `App\config.json` is used until the registry is first written. See `Data\apps.example.json` for the shape and the optional `exe` / `preserve` / `category` / `hold` / `selfManaged` fields.

## Requirements

Windows PowerShell 5.1 or PowerShell 7+. No modules, no admin.

A deliberate choice, not an accident: at 1,888 lines this stays a script rather than a compiled binary because there's no performance case for the rewrite — a full 17-app upstream check runs in **1.7 seconds**. The trade is real, though. PowerShell's habit of unrolling single-element arrays on `return` caused three separate bugs during development, one of which would have silently wiped user data rather than crashing; a typed language turns those into compile errors. If this ever gets distributed to other people, Mark-of-the-Web and ExecutionPolicy friction on downloaded `.ps1` files becomes the stronger argument for shipping a binary instead.

## Providers

| Provider | Source | Notes |
|---|---|---|
| `scoop` | A bucket manifest's raw URL | Reads `version`, `url`, `hash`, `persist`. Community-maintained `checkver`/`autoupdate` keeps it current. No Scoop installation required — it's just a public JSON file. |
| `github` | `api.github.com/repos/<owner>/<repo>/releases/latest` | `assetPattern` picks the Windows asset; `prerelease: true` follows pre-releases. |
| `url` | A watch page + `versionPattern`, and a `urlTemplate` | Takes the **highest** version on the page, not the first — vendor pages routinely list the newest release below a banner or changelog. |
| `guided` | A watch page and customer download page | Reports releases, then imports a portable package supplied by the user; never downloads a package automatically. |
| `todo` | — | No rule written yet; reported so it stays visible. |

Harvesting Scoop's manifests rather than installing Scoop is intentional: it borrows the community's version tracking for most of the list while keeping this folder self-contained and copyable to a USB stick.

## Guided installs and updates

Run `install <recipe>` to see how to obtain the portable package. After you have the file, pass its path to the install or update command. For app-specific instructions, see the [recipes README](App/recipes/README.md).

```powershell
.\sideload.ps1 install <recipe> -Package 'C:\Downloads\portable.zip'
.\sideload.ps1 update <app-id> -Package 'C:\Downloads\portable.zip'
```

Supply a standalone portable EXE or an archive containing the portable program. A standalone EXE keeps its filename. ZIP files extract directly, and other archives such as `.7z` use 7-Zip. If the download is an installer or generator, use the portable output specified by the recipe. Both preview and install check for the configured executable and any required files under the same payload root.

The importer reads the product version from the packaged executable. If it has no usable version, supply `-PackageVersion <version>`. Use `-DryRun` to check the package and preview the import. A regular update checks the watch page and reports newer releases. For licensed packages, check your entitlement with the vendor. An explicit import works for a held app. It backs up the existing folder unless you pass `-NoBackup` and keeps the paths in your effective preserve list.

## Holding an app back

Use `hold` when an app needs manual review before an update, for example when the upstream source tracks a different edition. A regular update still reports available versions and skips installation.

```powershell
.\sideload.ps1 hold MyApp -Reason "review edition before updating"
.\sideload.ps1 unhold MyApp
```

`hold` with no `-Reason` sets `"hold": true`; with one it stores the string and prints it every time, so the reason survives longer than your memory of it.

## Apps that update themselves

Some apps carry their own updater (a self-patching launcher, a built-in "check for updates"), so sideload.ps1 should never try to replace their files - that would fight the app's own update mechanism, or clobber state it manages. Mark those entries `"selfManaged": true`, either by hand in `apps.json` or with `-SelfManaged` on `add` / `install`:

```powershell
.\sideload.ps1 install SomeSelfUpdatingApp -SelfManaged
```

`update` still checks and reports a self-managed app - you still want to know a release exists - but never prompts to install it, the same way a held app is skipped:

```
SomeSelfUpdatingApp  1.2.0  ->  1.4.0  UpdateAvailable  SELF-MANAGED

  1 self-managed app(s) have updates and will not be prompted: SomeSelfUpdatingApp
  These update themselves - once one has, run 'bump <app>' to record its new version, or -Force
  to let sideload.ps1 install it instead.
```

Once the app has updated itself, tell sideload.ps1 what version it's now on so `ls` and `update` stop reporting a stale baseline. `bump` only rewrites `.sideload.json` - nothing is downloaded or installed:

```powershell
.\sideload.ps1 bump SomeSelfUpdatingApp 1.4.0   # record an explicit version
.\sideload.ps1 bump SomeSelfUpdatingApp         # or resolve and record the current upstream version
```

`-Force` on `update` overrides `selfManaged` the same way it overrides `hold`, for the rare case where you'd rather let sideload.ps1 install a release directly.

## Rolling back

Every update writes the whole app folder to `Data\backups\<id>\<timestamp>\` first, unless `-NoBackup`.

```powershell
.\sideload.ps1 restore OrcaSlicer -List      # what's available
.\sideload.ps1 restore OrcaSlicer            # newest
.\sideload.ps1 restore OrcaSlicer 20260817-212338
```

The folder is replaced wholesale, user data included — that's what a rollback means. The current state is backed up first, so the restore is itself reversible. Restoring the tool over itself is refused, since it can't overwrite files it's running from.

## It manages itself

`App\config.json` contains the built-in self entry, so a fresh install tracks portable-sideloader's own releases through the same `github` provider as everything else, and there is nothing to set up.

The entry carries `"self": true`, which changes two things:

- **The installed version comes from `App\VERSION`**, not from sniffing a binary.
- **Updates are staged, not swapped.** This process holds `App\*.ps1` open and the launcher holds the `.exe`, so a normal in-place swap would fail or corrupt the install. Instead the payload lands in `Data\update\`, and the launcher applies it on next start — before anything is loaded.

```
PortableSideloader  0.0.1 -> 0.1.0  UpdateAvailable
    staged 0.1.0 - restart PortableSideloader to apply
```

On the next launch the stub swaps `App\`, refreshes the root files, renames itself aside for the new binary, and leaves `Data\` alone. Delete the entry from `apps.json` if you would rather update it by hand.

## Menu categories (and why PAF wrapping isn't worth it)

A sideloaded app shows up under **Other** after a menu refresh, and recategorising it is a one-time click. The Platform stores that choice in its own config, not in the app folder:

```ini
; PortableApps.com\Data\PortableAppsMenu.ini
[AppsRecategorized]
orcaslicer\orca-slicer.exe=Development
```

Two consequences:

- **Categories survive updates.** They live outside the app folder, so a payload swap can't touch them. No PAF wrapping needed to keep them.
- **The key includes the executable name.** An update that *renames* the exe silently drops the category — along with anything in `[AppsRenamed]` and `[AppsHidden]`. `update` detects a rename and tells you to re-run `categorize`.

PAF wrapping would make this worse, not better: it changes the launched executable to `<Folder>\<AppID>.exe`, which invalidates every existing key. You'd have to redo categorisation you already did, in exchange for a category field you can set from `apps.json` anyway.

`categorize -Import` reads the Platform's current choices into `apps.json` (read-only, always safe). `categorize` pushes them back. `-Category` on `install`/`add` sets one up front. That makes your categorisation reproducible if you ever rebuild the stick.

The Platform holds `PortableAppsMenu.ini` in memory and rewrites it on exit, so `categorize` refuses to write while it's running. `-DryRun` always works. A `.sideload-backup` is written alongside the file before any change.

Note the Platform spells these categories with "and", not "&" — `Music and Video`, not `Music & Video` as in the PAF spec. The accepted list is in `config.json`.

## How the installed version is determined

1. `.sideload.json` — written into the app folder on every install and update. Authoritative.
2. `App\AppInfo\appinfo.ini` → `DisplayVersion` / `PackageVersion`, if the app is PAF-format.
3. The `ProductVersion` of the app's main executable — a **heuristic**, marked with `*` in output.
4. Otherwise `NoBaseline`.

Tier 1 exists because several sideloaded apps ship executables with no version resource at all (OpenSCAD and OrcaSlicer among them), leaving nothing to compare against. It is deliberately *not* `appinfo.ini`: writing that would make the Platform treat a flat folder as a PAF app and expect a layout it doesn't have. When an upstream URL is available, `update` asks before replacing an existing `NoBaseline` folder and creates the normal backup first.

## What `update` actually does

1. Resolve the upstream version, download URL, and SHA256.
2. Download to `cache/`, then **verify the hash** — a mismatch discards the file and aborts.
3. Stage the payload in `cache/staging/`: copy standalone EXEs, extract ZIPs, or use 7-Zip for other archives.
4. Copy the whole app folder to `backups/<id>/<timestamp>/` unless `-NoBackup`.
5. Move the preserved paths aside, delete the old payload, move the new one in, restore them.
6. Write `.sideload.json`.

Preserved paths come from, in order: a `preserve` array on the app's entry in `apps.json`, the app's [recipe](#recipes), then the Scoop manifest's `persist` field. The first one found is used as a whole; lists aren't combined. That's how VS Code's `data` and Sublime's `Data` survive an update. A fresh install creates any preserved folder that doesn't exist yet.

If an update would stop keeping a folder that the last install or update kept, `update` names it before asking. The pre-update backup still has a copy.

If no hash is published for a source, you get a warning rather than silent trust.

## Staleness warnings

Silent failure is this design's main weakness: a broken regex looks exactly like "no update available." Any app whose upstream version hasn't moved in over `staleDays` (default 180) is called out so you go check the rule rather than assuming all is well. Needs a few runs of history in `state.json` before it can fire.

## Roadmap

- [x] `scoop` / `github` / `url` providers
- [x] `ls` / `search` / `show` / `explain` / `adopt` / `install` / `update` / `remove`
- [x] Download, hash verify, backup, atomic swap with data preservation
- [x] Config-driven hosts, version patterns, buckets and paths
- [x] Regex inference from a download URL
- [x] Menu category sync, both directions
- [x] `App\` / `Data\` split with layered config
- [x] Launcher stub + staged-update swap, for **Start Automatically**
- [x] Self-update — the tool is registered in its own registry and stages its own releases
- [x] `hold` for apps upstream tracks a different edition of
- [x] `restore` for rolling back from backups
- [x] `selfManaged` + `bump` for apps that update themselves
- [ ] `[AppsRenamed]` / `[AppsHidden]` sync, same mechanism as categories

### PortableApps.com support

1. **Search and show.** Search the public PortableApps.com App Directory alongside recipes and Scoop manifests, with links to the official app pages. Read installed package details from `App\AppInfo\appinfo.ini`. Use the folder to distinguish installed copies that share an AppID.
2. **Install, categorize, and remove.** Installation uses the official `.paf.exe` wizard. Next, use the Platform's menu settings for categories and add a removal preview that preserves the package's `Data` folder by default. Read app metadata directly from the package so there is no extra registry entry to maintain.
3. **Review updates.** Keep using the Platform to apply updates. Explore a read-only version check if the public metadata supports it. Consider CLI upgrades if they make batch maintenance easier or benchmarks show a worthwhile speed gain. Measure catalog lookup, download, and install time separately.

Keep PowerShell 5.1 and 7 support for this work. Revisit a compiled CLI if a standalone binary becomes a requirement or measurements show the runtime is limiting performance.

### On the launcher stub

The Platform launches an *executable*, never a `.ps1`, so autostart needs a small stub regardless of how the code is organized. Keeping everything behind one script costs nothing here.

### 7-Zip

7-Zip handles `.7z` and other supported archive formats. Search locations are configurable in `settings.sevenZipPaths`; the default list covers `PATH`, `Program Files`, and `<root>\7-ZipPortable` — add that last one to your stick if you want extraction to work on any machine.

Set `GITHUB_TOKEN` to raise the GitHub API rate limit (60/hr unauthenticated). Only the `github` provider and bucket indexing need it; manifest reads are raw files and aren't rate limited.

## License

MIT
