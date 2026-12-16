<div align="center">
  <img src="assets/spiral.svg" alt="" width="96">
  <h1>Spiral</h1>
  <p>A disk usage analyzer for macOS and Linux.</p>
</div>

## Install

On macOS, install Xcode 26 or its Command Line Tools. On Linux, install a C++17 compiler, Make, `pkg-config`, and the GTK 4 development files.

```sh
git clone https://github.com/computatorium/spiral
cd spiral
sh site/install.sh
```

The installer puts `spiral` in `~/.local/bin`. Add that directory to your `PATH` or run `~/.local/bin/spiral` directly.

Keep the checkout. Run `git pull --ff-only` there, then `spiral update` to rebuild. Remove the app with `spiral uninstall`.

## Usage

Open a folder or run `spiral ~/Downloads`. Each rectangle represents space used on disk. Double-click a folder to look inside.

Choose **Largest** to find large files or **Types** to group them by extension. Search by name, `ext:zip`, or `>100M`. The palette menu changes what the colors mean. Review cleanup hints before moving anything to the Trash.

![Spiral showing a folder of sample files](docs/spiral.png)
