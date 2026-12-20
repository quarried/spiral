<div align="center">
  <img src="assets/spiral.svg" alt="Spiral logo" width="96">
  <h1>Spiral</h1>
  <p>A disk usage analyzer for macOS.</p>

  [![CI](https://github.com/quarried/spiral/actions/workflows/ci.yml/badge.svg)](https://github.com/quarried/spiral/actions/workflows/ci.yml)
  ![macOS 12+](https://img.shields.io/badge/macOS-12%2B-000000?logo=apple&logoColor=white)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue)](LICENSE)
</div>

![Spiral’s disk map showing the space used by each folder](.github/images/disk-map.png)

## Scan

Open Spiral and choose **Scan Startup Disk**, **Home Folder** or **Scan Folder…** (⌘O). You can also drop a folder onto the map or run `spiral ~/Downloads`.

Startup Disk estimates progress from the volume’s item count. For a folder scan, the bar tracks folders already checked against all folders discovered so far. The total grows as Spiral finds more subfolders.

Each rectangle shows how much space an item uses. Double-click a folder to look inside. Use **Largest** to find large files across subfolders or **Types** to group them by extension. Press ⌘I to compare the size on disk with the logical file length.

Search with ⌘F. Try `ext:zip >100M older:90` for large archives last modified more than 90 days ago, `kind:cache` for caches or `kind:cloud` for cloud-only items. Save a search from **View → Filters**.

Use ⌘R to refresh changed folders or ⇧⌘R for a full rescan. **File → Export Disk Usage** saves a CSV for the current folder. Use **Compare with Report** after a later scan to see what grew or disappeared.

## Review

Press Space to preview a selection or ⇧⌘F to reveal it in Finder. **File → Find Duplicates** compares local files and lets you choose which copy to keep. Moving an item to Trash requires confirmation. Press ⌘Z to undo during the session.

Startup Disk scans the writable Data volume. Spiral stays on the selected volume, counts hard links once and leaves cloud-only items online. Use `kind:unread` to find folders the scan couldn’t fully read. Shared blocks and items still in Trash affect how much space becomes available.

## Install

Spiral runs on macOS 12 or later. The [installer](https://disk.cesa.casa) builds it locally and requires a Mac with Xcode 26 or its Command Line Tools.

```sh
curl -qfsSL --proto '=https' https://disk.cesa.casa/install.sh | sh
```

Open Spiral from `~/Applications`. The installer places the command in `~/.local/bin`.

### From source

```sh
git clone https://github.com/quarried/spiral
cd spiral
sh site/install.sh
```

Update an installation with `spiral update` or remove it with `spiral uninstall`. For a local checkout, pull changes before updating.

Use `make run` to try the checkout without installing it. Run `make test` for the scanner and AppKit tests on temporary files. The optional `make test-startup` times the actual Startup Disk button, Rescan and Full Rescan on your Mac.

## Static hosting

Run `make site` and upload the contents of `dist/site/` to the static host for `disk.cesa.casa`. To use another host or a project subdirectory, set `SITE_URL` when building, e.g. `make site SITE_URL=https://quarried.github.io/spiral/`.

`make pages` builds and publishes only the static files to the `gh-pages` branch of `origin`. In GitHub Pages, publish from the root of that branch. Set the custom domain before pointing its CNAME to `quarried.github.io`, then enable HTTPS.

## License

[MIT](LICENSE)
