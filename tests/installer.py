from pathlib import Path
from tempfile import TemporaryDirectory
import os
import platform
import hashlib
import html as markup
import tarfile
import socket
import subprocess
import time


def verify(root, base):
    home = root.parent / "Test Home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), PATH=f"{home}/.local/bin:{os.environ['PATH']}")
    env.pop("MAKEFLAGS", None)
    env.pop("MAKELEVEL", None)

    def run(*args, stdin=None, ok=True):
        result = subprocess.run(args, input=stdin, text=True, capture_output=True, cwd=home, env=env, timeout=120)
        assert ok is None or (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
        return result.stderr if ok is False else result.stdout

    url = base + "apps/spiral/"
    for _ in range(100):
        if run("curl", "-fsS", "-H", "Accept: text/html", base, ok=None):
            break
        time.sleep(0.05)
    for page in [base, url]:
        html = run("curl", "-fsS", "-H", "Accept: text/html", page)
        assert f'script=$(curl -fsSL {page}) && sh -c "$script"' in markup.unescape(html)
        assert 'href="source.tar.gz"' in html
        script = run("curl", "-fsSL", page)
        assert script.startswith("#!/bin/sh") and f"origin='{page}'" in script
        assert f"checksum='{hashlib.sha256((root / 'source.tar.gz').read_bytes()).hexdigest()}'" in script
        run("sh", "-n", stdin=script)

    bin_dir = home / ".local/bin"
    bin_dir.mkdir(parents=True)
    cli = bin_dir / "spiral"
    cli.write_text("other program")
    run("sh", stdin=script, ok=False)
    assert cli.read_text() == "other program"
    cli.unlink()
    run("sh", "-c", f'script=$(curl -fsSL {url}) && sh -c "$script"')
    assert run("spiral", "--version").strip() == "Spiral " + version
    assert "update" in run("spiral", "--help")
    app = home / ".local/share/spiral-app"
    if platform.system() == "Darwin":
        run("codesign", "--verify", "--strict", str(home / "Applications/Spiral.app"))
    else:
        run("desktop-file-validate", str(home / ".local/share/applications/io.spiral.DiskUsage.desktop"))
        assert (app / "spiral").is_file()

    archive = root / "apps/spiral/source.tar.gz"
    source = archive.read_bytes()
    archive.unlink()
    assert "503" in run("curl", "-fsS", "-H", "Accept: text/html", url, ok=False)
    with tarfile.open(archive, "w:gz") as other:
        other.add("README.md")
    assert "checksum changed" in run("sh", stdin=script, ok=False)
    archive.write_bytes(b"broken")
    run("spiral", "update", ok=False)
    assert run("spiral", "--version").strip() == "Spiral " + version
    archive.write_bytes(source)
    link = (home / "Applications/Spiral.app" if platform.system() == "Darwin"
            else home / ".local/share/applications/io.spiral.DiskUsage.desktop")
    link.unlink()
    link.parent.rmdir()
    link.parent.touch()
    marker = app / "previous"
    marker.touch()
    run("spiral", "update", ok=False)
    assert marker.exists() and cli.is_file()
    link.parent.unlink()
    run("spiral", "update")
    assert link.exists() and not marker.exists()
    run("spiral", "uninstall", "extra", ok=False)
    run("spiral", "uninstall")
    assert not cli.is_symlink() and not app.exists()
    original = env["PATH"]
    env["PATH"] = os.environ["PATH"]
    assert "Run ~/.local/bin/spiral" in run("sh", str(Path("site/install.sh").resolve()))
    env["PATH"] = original
    assert run("spiral", "--version").strip() == "Spiral " + version
    assert (app / "source").read_text().strip() == str(Path.cwd().resolve())
    run("spiral", "uninstall")
    assert not cli.is_symlink() and not app.exists()
    print("Installer tests passed")


version = subprocess.check_output(["make", "-s", "version"], text=True).strip().splitlines()[-1]
with TemporaryDirectory(prefix="spiral-installer-") as tmp:
    root = Path(tmp) / "public"
    for folder in [root, root / "apps/spiral"]:
        folder.mkdir(parents=True)
        subprocess.run(["tar", "-xzf", f"dist/Spiral-{version}-site.tar.gz", "-C", str(folder)], check=True)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        host = f"127.0.0.1:{sock.getsockname()[1]}"
    server = subprocess.Popen(["php", "-S", host, "-t", str(root)], stderr=subprocess.DEVNULL)
    try:
        verify(root, "http://" + host + "/")
    finally:
        server.terminate()
        server.wait()
