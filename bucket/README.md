# RubenFixit Scoop bucket

This directory is the personal Scoop-compatible bucket used by portable-sideloader.

Add one JSON manifest per app, for example `bucket/my-app.json`. The manifest should follow Scoop's
standard format and include at least `version`, `description`, `homepage`, `license`, and `url`.
Include `checkver` and `autoupdate`: the daily workflow uses them to keep the manifest current.
Use only standard Scoop fields, so the manifest can move to an official bucket unchanged.

Each manifest needs a matching recipe in `App\recipes\` that points at it. The manifest only says
where to download the app; how to run it portably, such as which folders to keep, goes in the
recipe. That keeps every manifest here a plain Scoop manifest.

The sideloader reads these manifests directly from GitHub; Scoop can consume the same directory as
a bucket:

```powershell
scoop bucket add rubenfixit https://github.com/RubenFixit/portable-sideloader
scoop install rubenfixit/my-app
```

When a manifest is broadly useful and meets Scoop's contribution criteria, submit it upstream as-is.
Once the upstream bucket carries it, point the app's recipe at that bucket and remove the
duplicate here.

Manifest updates are automated by `.github/workflows/update-bucket.yml`, which runs daily and can
also be dispatched manually. It commits only changed files under `bucket\`.

## Maintenance notes

`usb-tree-view.json` uses the vendor's rolling latest-download URL, because the vendor publishes
neither a versioned archive nor a checksum feed. Its `autoupdate.url` has no `$version`, so each
update downloads the file to recalculate the hash.
