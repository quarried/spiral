<div align="center">
  <img src="assets/spiral.svg" alt="Spiral logo" width="96">
  <h1>Spiral</h1>
  <p>A file manager and disk analyzer for macOS.</p>

  [![CI](https://github.com/computatorium/spiral/actions/workflows/ci.yml/badge.svg)](https://github.com/computatorium/spiral/actions/workflows/ci.yml)
  ![macOS 12+](https://img.shields.io/badge/macOS-12%2B-000000?logo=apple&logoColor=white)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue)](LICENSE)
</div>

## Usage

Run the installer from [disk.cesa.casa](https://disk.cesa.casa) in Terminal. It builds Spiral on your Mac using Xcode 26 or its Command Line Tools.

```sh
curl -qfsSL --proto '=https' --tlsv1.2 https://disk.cesa.casa | sh
```

Open Spiral from `~/Applications`. Double-click the folder title to type a path, or press ⇧⌘U to see what’s using space. Choose iTerm2 and other defaults in **Settings → Apps**.

### From source

```sh
git clone https://github.com/computatorium/spiral
cd spiral
sh site/install.sh
```

Update with `spiral update` or remove with `spiral uninstall`. For a local checkout, pull changes before updating.

## Screenshot

![Spiral’s disk map showing the space used by each folder](.github/images/disk-map.png)

## License

[MIT](LICENSE)
