import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from urllib.parse import urlsplit

domain, logo, archive, source_path = sys.argv[1:]
default = "https://" + domain
url = os.environ.get("SITE_URL", default).rstrip("/")
if not re.fullmatch(r"(?:https://[a-zA-Z0-9.-]+|http://(?:localhost|127\.0\.0\.1):[0-9]+)(?:/[a-zA-Z0-9._~-]+)*", url):
    sys.exit("Set SITE_URL to an HTTPS site or a local preview URL.")
if any(part in (".", "..") for part in url.split("/")):
    sys.exit("Use an absolute site path without dot segments.")

page = Path("site/index.html").read_text()
if page.count(default + "/install.sh") != 1:
    sys.exit("Check the installer link in site/index.html.")
page = page.replace(default + "/install.sh", url + "/install.sh")
if url.startswith("http:"):
    page = page.replace("--proto '=https'", "--noproxy '*'")
script = Path("site/install.sh").read_text()
out = Path("dist/site")
out.parent.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
    stage = Path(tmp) / "site"
    stage.mkdir()
    for asset in ("site/style.css", "site/copy.js", logo):
        shutil.copyfile(asset, stage / Path(asset).name)
    (stage / ".nojekyll").touch()
    host = urlsplit(url)
    if not host.path and host.scheme == "https" and not host.hostname.endswith(".github.io"):
        (stage / "CNAME").write_text(host.hostname + "\n")
    source = stage / "source.tar.gz"
    shutil.copyfile(source_path, source)
    digest = hashlib.sha256(source.read_bytes()).hexdigest()
    if script.count("origin=''") != 1 or script.count("checksum=''") != 1:
        sys.exit("Check installer source settings.")
    script = script.replace("origin=''", f"origin='{url}/'").replace("checksum=''", f"checksum='{digest}'")
    (stage / "index.html").write_text(page)
    (stage / "install.sh").write_text(script)
    subprocess.run(["sh", "-n", stage / "install.sh"], check=True)
    package = Path(tmp) / "site.zip"
    with zipfile.ZipFile(package, "w", zipfile.ZIP_DEFLATED) as z:
        for asset in sorted(stage.iterdir()):
            z.write(asset, asset.name)
    if out.exists():
        shutil.rmtree(out)
    stage.rename(out)
    package.replace(archive)
print(archive)
