# PortableSideloader recipe notes

Each JSON file in this directory is a shipped recipe. Use its filename without `.json` as the
install name. See the [main README](../../README.md#recipes) for recipe discovery, private
overrides, and migration behavior.

## MobaXterm Pro Portable

Download the Professional customer package from the [Mobatek customer area](https://ccc.mobatek.net/)
and use the included vendor tool to generate `MobaXterm_Pro_Portable.zip`. Import the generated
ZIP. The [recipe](mobaxterm-pro.json) checks for `MobaXterm.exe` and `Custom.mxtpro` together in
the payload. The customer download contains the generator and its data file.

```powershell
.\sideload.ps1 install mobaxterm-pro -Package 'C:\Downloads\MobaXterm_Pro_Portable.zip'
.\sideload.ps1 update MobaXtermProPortable -Package 'C:\Downloads\MobaXterm_Pro_Portable.zip'
```

For an existing managed Pro installation, run `recipe <app-id> mobaxterm-pro` and choose
**Use recipe** if the source differs. This switches version checks to the Pro changelog. The
Scoop MobaXterm manifest tracks the Home edition. You can keep an existing hold and use the
installed app's ID for explicit package updates.

MobaXterm writes `MobaXterm.ini` beside its executable. The recipe preserves that file,
`MobaXterm backup.zip`, and the entire `data` folder. A fresh install creates an empty `data`
folder. MobaXterm uses temporary directories until you change its settings. To keep both
directories with the app, set the persistent home to `.\data\home` and the persistent root
(`/`) to `.\data\slash`. Include any additional personal paths, such as user-installed plugins,
in your preserve list before updating.

## OrcaSlicer

The [OrcaSlicer recipe](orcaslicer.json) creates and preserves `data_dir` beside
`orca-slicer.exe` to enable portable mode. If you have an existing installation, the recipe
offers to bring settings and profiles from `%APPDATA%\OrcaSlicer` into that folder.
