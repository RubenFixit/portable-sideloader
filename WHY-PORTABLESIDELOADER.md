# Why PortableSideloader?

[PortableSideloader](README.md) finds, installs, and updates portable apps that aren't in the [PortableApps](https://portableapps.com/) catalog.

Adding an app to a PortableApps collection can be as simple as dropping an executable into its own folder. The hard part is everything around that: finding the right portable build, downloading it, unpacking it, and later repeating all of that for every update without losing your settings.

PortableSideloader handles those steps by treating [Scoop](https://github.com/ScoopInstaller/Scoop)'s large collection of manifests as a searchable database of portable apps. If a manifest points to a portable build, PortableSideloader can install the app by name and use the same manifest to check for updates. Scoop itself doesn't need to be installed. Custom manifests add apps and portable editions that Scoop doesn't cover.

This guide explains when that approach makes sense and when Scoop on its own is the better choice. For installation and commands, see the [README](README.md).

## PortableSideloader vs Scoop?

Both tools manage Windows software without traditional installers, so it's reasonable to ask why you wouldn't just use Scoop. To summarize the difference:

- **PortableSideloader** keeps apps *and their data* inside a PortableApps collection that you can copy, sync, or carry on a USB drive.
- **Scoop** installs apps for one Windows user and connects them to that user's shell.

Here's a quick comparison of the two approaches:

| If you want... | Use |
|---|---|
| Apps and their settings to travel together as one folder | PortableApps with PortableSideloader |
| Clean, per-user installs with good command-line integration | Scoop |
| Some of each | Both, side by side |

The rest of this guide explains these choices in more detail.


### PortableApps with PortableSideloader

The [PortableApps.com Platform](https://portableapps.com/) provides a menu, a standard folder layout, portable launchers, and backups. It's built for use on a local drive, a USB drive, or a cloud-synced folder.

Apps packaged in the [PortableApps.com Format](https://portableapps.com/development/portableapps.com_format) (PAF) keep program files and user data apart. Settings and profiles live in a `Data\` folder, so they survive updates and moves. The format also covers metadata, icons, launchers, installers, and how to clean up changes an app makes to the host computer.

PortableSideloader brings apps that *aren't* PAF packages into the same collection: portable archives, standalone executables, GitHub releases, and other vendor downloads. For each app, it:

- records the update source in `Data\apps.json`
- compares the installed version with the latest upstream version
- verifies downloads when a hash is available
- preserves configured data folders during updates
- replaces the program files in the PortableApps directory

PortableSideloader can't make a non-portable app portable. It preserves the files and folders it's told about, but an app may still write to the registry, your user profile, the credential store, or other system locations. A full PortableApps launcher can handle that kind of app-specific cleanup. This general-purpose sideloader can't.

### Scoop

[Scoop](https://github.com/ScoopInstaller/Scoop) is a command-line installer for Windows. By default, it installs apps for the current user under `%USERPROFILE%\scoop`. It avoids most UAC prompts, resolves dependencies, and makes commands available through *shims* (small launcher files in one folder on PATH) instead of adding every app's folder to PATH.

Each app is described by a JSON manifest that defines downloads, hashes, dependencies, shortcuts, shims, update checks, and data to keep. Manifests are grouped into [buckets](https://github.com/ScoopInstaller/Scoop/wiki/Buckets), which are Git repositories. You can add official, community, or private buckets.

Scoop's [`persist`](https://github.com/ScoopInstaller/Scoop/wiki/Persistent-data) feature keeps selected files and folders across updates by linking them to a stable per-app data folder. It only protects the data the manifest declares, though. Apps can still store state elsewhere.

You can move Scoop to a custom location and copy or sync it, but the result isn't a self-contained collection. Apps, buckets, persisted data, cache, and shims live under the [Scoop root](https://github.com/ScoopInstaller/Scoop/wiki/Scoop-Folder-Layout), while Scoop's own configuration lives in your user profile. PATH, environment variables, and credentials may need to be set up again on each computer.

## Side-by-side comparison

| | PortableApps + PortableSideloader | Scoop |
|---|---|---|
| **Main goal** | Maintain an app collection that can move | Install software for a Windows user |
| **Default location** | `PortableApps\` inside the Platform folder | `%USERPROFILE%\scoop` |
| **Admin rights** | Usually not needed (some apps may still ask) | Not needed for user installs; needed for global installs |
| **Where apps come from** | Official PortableApps catalog, plus Scoop and custom buckets | Official, community, and private Scoop buckets |
| **Updates** | PortableApps updater for official apps; PortableSideloader for the rest | Scoop, driven by manifests |
| **App data** | Travels with the app when a PAF launcher or preservation rule covers it | Declared `persist` paths survive updates |
| **Command line** | Optional PATH entries, which may need refreshing after a move | Shims and manifest-defined environment settings |
| **Menu** | PortableApps menu | Start menu shortcuts only |
| **Moving to another PC** | Works well when apps and data are truly portable | Possible, but user config and shell setup may need repair |
| **USB and cloud sync** | A primary use case (close apps before syncing) | Possible with careful setup; not the default |
| **What it reproduces** | Your working setup, including settings and profiles | A clean, declared set of apps |

That last row is the key difference. Both approaches are reproducible, but they reproduce different things. PortableApps carries your environment along with its history: preferences, profiles, extensions, and templates. Scoop rebuilds a known list of apps from scratch, without previous settings unless you restore them yourself.

## When to use PortableApps with PortableSideloader

- **The collection needs to move.** You want a folder you can copy, sync, or carry on a USB drive and use right away on another computer. Common examples:
  - keeping the same GUI apps and settings on several computers
  - carrying a troubleshooting toolkit on a USB drive
  - syncing your apps through OneDrive, Nextcloud, or another sync service
  - using apps on a computer where installing software needs admin approval
- **You already have a PortableApps collection.** If your apps and data are already organized, switching to another package manager gains little. PortableSideloader adds updates to the layout you already have.
- **An app is portable but not in the official catalog.** The PortableApps updater only covers its own catalog. If a vendor ships a usable portable build but there's no PAF package, PortableSideloader handles version checks, downloads, data preservation, and replacement.
- **You want to pick up where you left off.** A synced collection carries your actual browser profile, editor settings, templates, and library state, so you don't have to set them up again on each computer.

## When to use Scoop

- **The app only needs to work for you on this computer.** Scoop installs, updates, and removes software quickly and without most installer prompts. It's a good default when you don't need to carry the app elsewhere.
- **Command-line integration matters most.** Shims put command-line tools on PATH without listing every app folder. Manifests can also set aliases, environment variables, and dependencies. That's cleaner than pointing PATH into a folder that might move.

  Git is a good example. Portable Git is useful in a toolkit that travels, but if you mostly use Git from terminals, editors, and build tools on one computer, Scoop is more convenient.
- **You want a clean, repeatable setup.** Scoop can rebuild your app list from manifests, buckets, scripts, or its [`export` and `import` commands](https://github.com/ScoopInstaller/Scoop/wiki/Commands). You restore app data separately, or let `persist` keep it.
- **A good Scoop manifest already exists.** Then you don't have to maintain your own version checks, download URLs, hashes, or extraction rules.

## Using both

PortableApps and Scoop work fine on the same computer. A practical split:

- **PortableApps with PortableSideloader** for GUI apps, portable utilities, and anything whose data should travel.
- **Scoop** for command-line tools and apps that benefit from shims, dependencies, and per-user integration.

This isn't a strict GUI-versus-command-line rule. Some GUI apps fit Scoop better, and a command-line tool may belong in a portable toolkit. Ask yourself whether the app should be set up on each computer or carried with the collection.

## When neither approach makes an app portable

Some software depends on drivers, services, shell extensions, machine certificates, hardware-specific settings, license activation, or files outside its own folder. Putting it in PortableApps or installing it with Scoop doesn't remove those dependencies.

For apps that need deep Windows integration, use the normal installer or the vendor's recommended deployment method. Only manage an app with PortableSideloader once you understand how it behaves and where it stores data.

Anything registered with Windows also reduces portability. PATH entries, file associations, shortcuts, protocol handlers, and credentials belong to the Windows user or computer, not to the collection. PortableSideloader can add and remove PATH entries, but you may need to refresh them if the collection moves to a different drive letter or folder.

## What about syncing a Scoop folder?

Syncing a Scoop installation can work, especially if every computer uses the same path, drive letter, architecture, and user settings. You'd sync `apps`, `buckets`, `persist`, and `shims`, and either sync or rebuild the download cache.

Each Windows user still needs the Scoop root, shim folder, and profile settings configured correctly. You also need to make sure Scoop and its apps never update on two computers at the same time. That's manageable for a carefully controlled personal setup, but it takes more per-computer setup than moving a PortableApps folder.

PortableSideloader is for people who already use the PortableApps layout and want an easier way to find, install, and update additional portable apps in it.

## Summary

Use **PortableApps with PortableSideloader** when apps and their data should travel together as a working collection.

Use **Scoop** when apps should be installed cleanly for each Windows user, especially when shims, dependencies, and a repeatable clean setup matter.

Neither is better in every case. The deciding question is: should the thing you keep be the app collection, or the Windows user's environment?

## Further reading

**PortableApps**

- [PortableApps.com Platform](https://portableapps.com/)
- [Platform support and backups](https://portableapps.com/support/platform)
- [What is a portable app?](https://portableapps.com/about/what_is_a_portable_app)
- [Development resources](https://portableapps.com/development)
- [PortableApps.com Format specification](https://portableapps.com/development/portableapps.com_format)
- [PortableApps.com Format directory layout](https://portableapps.com/manuals/PortableApps.comLauncher/ref/paf/layout.html)

**Scoop**

- [Project overview](https://github.com/ScoopInstaller/Scoop)
- [App manifests](https://github.com/ScoopInstaller/Scoop/wiki/App-Manifests)
- [Buckets](https://github.com/ScoopInstaller/Scoop/wiki/Buckets)
- [Persistent data](https://github.com/ScoopInstaller/Scoop/wiki/Persistent-data)
- [Folder layout](https://github.com/ScoopInstaller/Scoop/wiki/Scoop-Folder-Layout)
- [Commands, including export and import](https://github.com/ScoopInstaller/Scoop/wiki/Commands)
