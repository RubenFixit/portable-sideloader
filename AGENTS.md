# AGENTS.md

Instructions for AI coding agents working in this repository. The most common task is adding an app, either as a recipe, a bucket manifest, or both. Read the whole of this file before starting.

## Repository map

| Path | What it is |
|---|---|
| `App\sideload.ps1` | Entry point and commands. |
| `App\src\*.ps1` | Modules. `Recipe.ps1` handles recipes, `Providers.ps1` resolves versions and downloads. |
| `App\src\ConsolePicker.ps1` | Reusable arrow-key picker. Callers supply rows, optional actions, and a callback that returns detail fields. |
| `App\recipes\` | Shipped recipes, one JSON file per app. |
| `App\config.json` | Shipped defaults: buckets, host rules, version patterns, menu categories. |
| `bucket\` | Scoop-compatible manifests for apps that have no manifest anywhere else. |
| `tools\Update-Bucket.ps1` | Updates bucket manifests; run daily by `.github\workflows\update-bucket.yml`. |
| `Data\` | The user's own registry, settings, cache and backups. Never edit or commit these. |
| `README.md` | User documentation, including how recipes behave. |
| `WHY-PORTABLESIDELOADER.md` | Why to use PortableSideloader instead of Scoop. Reasoning only; no how-to content. |

## Choosing what to add

Work through these in order and stop at the first that applies.

1. **An official PortableApps package exists** at <https://portableapps.com/apps>. Don't add anything. Tell the user to install the official package, which handles portability with a launcher.
2. **The app can't run portably.** It needs a service, driver, shell extension, installer-only setup, or keeps its settings only in the registry with no portable mode. Don't add anything. Explain why.
3. **A Scoop manifest with a portable download already exists** in Main, Extras or Versions. Add a **recipe** only. Never copy an upstream manifest into `bucket\`.
4. **No manifest exists anywhere.** Add a **bucket manifest** and a **recipe** that points at it.

A bucket manifest only says where to download the app. Everything about running it portably, such as which folders to keep, belongs in the recipe.

## Researching how the app runs portably

Before writing a recipe, establish and cite these facts:

- **Where the app keeps its settings when installed normally**, for example `%APPDATA%\AppName`, `%LOCALAPPDATA%\AppName`, or `Documents`. Note any registry use.
- **What switches it to portable mode**, for example a folder or file next to the program, a setting in an `.ini` file, or a command-line flag. Prefer the vendor's documentation or source code over forum posts.
- **Which folders the portable mode writes to**, relative to the app folder.

Verify on a copy, never on the user's real install or data:

1. Copy the program into a new temporary folder.
2. Create the portable trigger, for example an empty `data_dir` folder.
3. **Ask the user before launching it.** It's a program downloaded from the internet.
4. Launch it briefly, then check that files appear in the portable folder and that nothing new was written to the normal settings location.
5. Close it and delete the temporary folder.

If you can't verify, say so in your summary and keep the recipe's `notes` factual.

## Writing a recipe

Create `App\recipes\<name>.json`. The file name, in lowercase, is what users type with `install <name>`. Use the app's common name, for example `orcaslicer.json`.

```json
{
  "name": "OrcaSlicer",
  "provider": "scoop",
  "source": { "bucket": "Extras", "manifest": "orcaslicer" },
  "exe": "orca-slicer.exe",
  "preserve": ["data_dir"],
  "migrate": [ { "from": "%APPDATA%\\OrcaSlicer", "to": "data_dir" } ],
  "category": "Development",
  "notes": "OrcaSlicer runs in portable mode when a data_dir folder exists next to orca-slicer.exe."
}
```

| Field | Rules |
|---|---|
| `name` | Display name. |
| `minVersion` | Optional numeric PortableSideloader version, for example `"0.2.0"`. Set it when a recipe depends on a newer script feature. Recipe-only changes can ship from main without a release. |
| `provider`, `source` | Where to download. For a Scoop manifest: `scoop` with `bucket` and `manifest`. `github` and `url` sources use the same shape as `Data\apps.example.json`. An installed app is offered the recipe when its provider and source match exactly. |
| `exe` | The main program, relative to the app folder. Used for version detection, the menu, and checking whether the app is running. |
| `preserve` | Paths inside the app folder that hold user data and must survive updates. A fresh install creates any missing entry that has no file extension, as an empty folder. |
| `migrate` | Optional. Each item moves or copies a folder from its normal location (`from`, environment variables allowed) into the app folder (`to`). Every `to` must also be in `preserve`. Folders only. |
| `category` | One of the categories listed in `App\config.json`. |
| `selfManaged` | `true` only if the app updates itself. |
| `notes` | One or two factual sentences about the portable trigger. No personal details. |

Never include `id` or `hold`; those are personal to each user.

## Writing a bucket manifest

Only for apps with no manifest elsewhere. Follow `bucket\README.md`.

- Use only standard Scoop fields: `version`, `description`, `homepage`, `license`, `url`, and `hash`, plus `checkver` and `autoupdate`. Never add custom fields; the manifest must be acceptable to an official Scoop bucket unchanged.
- The daily workflow updates manifests from their `checkver` and `autoupdate`, so both are required. `tools\Update-Bucket.ps1` supports `"checkver": "github"`, `{ "github": "<repo URL>" }`, or `{ "url": ..., "regex": ... }`, with an `autoupdate.url` that uses only `$version`. A download URL without a version is fine; the hash is recalculated. Manifests with `architecture` aren't supported by the tool yet. See the manifests in `bucket\` for examples.
- Check it with `.\tools\Update-Bucket.ps1 -Manifest <name>`. Don't pass `-Apply` unless the user asks; the workflow applies updates.
- If the manifest needs anything unusual, add a note under "Maintenance notes" in `bucket\README.md`.
- Then write a recipe that points at it: `"provider": "scoop"` with `"bucket": "RubenFixit"`.

Keeping the two apart is deliberate: the manifest stays a plain Scoop manifest that can move to an official Scoop bucket without stripping anything out.

### Moving a manifest to an official Scoop bucket

Once Scoop accepts the manifest:

1. Change the recipe's `source.bucket` to the official bucket, for example `Extras`, and `source.manifest` if Scoop renamed it.
2. Delete the manifest from `bucket\`, and any note about it in `bucket\README.md`.

Installed apps that follow the recipe pick up the new source on their next run, because recipes are read live. An installed app that doesn't follow the recipe still points at the old bucket, which no longer has the manifest. Tell the user to run `adopt <app> <recipe>` and choose **Use recipe**. **Keep yours** retains the old source.

## Testing

Test in a sandbox, never against the user's real PortableApps folder or `Data\`:

```powershell
$sb = Join-Path $env:TEMP 'sideload-agent-test'
New-Item -ItemType Directory "$sb\PortableApps", "$sb\data" -Force | Out-Null
New-Item -ItemType File "$sb\Start.exe" | Out-Null          # marks a PortableApps root
'{"apps":[]}' | Set-Content "$sb\data\apps.json"
$common = @('-PortableAppsRoot', "$sb\PortableApps", '-DataDir', "$sb\data")

.\App\sideload.ps1 search <name> @common
.\App\sideload.ps1 install <name> -DryRun @common
```

- **Answer No to the PATH prompt.** `-Yes` accepts it and adds the sandbox to the user's PATH. If that happens, run `remove <id> -Yes @common`, which also removes the PATH entry.
- **To test a migration**, copy the recipe into `$sb\data\recipes\`, which overrides the shipped one, and point its `from` at a folder inside the sandbox through an environment variable. Never let a test read or move the user's real settings.
- **Running against the user's real setup**: use `-DryRun` only, and only with the user's agreement. It changes no apps, but records the check in `Data\state.json`.
- **Clean up**: delete the sandbox, and confirm the user PATH has no sandbox entries.

## Changing the scripts

- Target Windows PowerShell 5.1 and PowerShell 7. Scripts run under `Set-StrictMode -Version Latest`.
- **Array unrolling.** PowerShell unrolls arrays returned from functions. A function that returns with a unary comma (`return , $list`) must not be wrapped in `@()` by its caller, or the result nests. `Get-Prop` returns a one-item list as a bare value; wrap it in `@()` when you need a list.
- **`Get-EffectiveEntry`** merges a recipe into an entry for reading. Never save its result to `apps.json`, which must keep only the user's own fields.

## Documentation

- General how-to content goes in `README.md`. App-specific setup, import, and preservation instructions go in `App\recipes\README.md`. `WHY-PORTABLESIDELOADER.md` covers reasoning only.
- Keep each new or edited Markdown paragraph and list item on one source line. Preserve line breaks required by Markdown structure. Code blocks and tables may use line breaks for readability. Leave unrelated text as it is.
- When you add a recipe, no README change is needed unless the recipe needs behavior the README doesn't describe.

## Finishing

- Don't commit unless the user asks. Never commit anything under `Data\` except the example files.
- In your summary, separate what you verified from what you took from documentation.
