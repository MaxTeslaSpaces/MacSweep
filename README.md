# MacSweep

A friendly Mac cleanup app: see what fills your disk, clean safely, find duplicates, uninstall apps completely, and tidy messy folders.

## Install (one time per Mac)

Open Terminal, paste this line, press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/MaxTeslaSpaces/MacSweep/main/scripts/install.sh | bash
```

Then in MacSweep click **Open Settings** on the orange banner, turn on MacSweep under Full Disk Access, and click **Restart MacSweep**.

After that, MacSweep updates itself: when a new version is out, a blue banner appears with an **Update Now** button.

## Safety

* Nothing is removed until you click a button and confirm.
* Everything goes to the Trash first, so you can put it back.
* System folders, iCloud Drive, keychains and the insides of apps and libraries are never touched.
* A history of every action is kept in `~/Library/Logs/MacSweep.log` (Help > Show Cleanup History).

## For development

* `swift test` runs the tests, `scripts/build_app.sh` builds `build/MacSweep.app`.
* Every push is built and tested on GitHub (Actions > Build and test), with screenshots of each screen.
* To ship an update: bump `VERSION`, add a section to `CHANGELOG.md`, push a tag `vX.Y.Z`. The Release workflow signs the app and publishes it; every installed copy offers the update.
