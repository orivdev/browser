"""Fetch the pinned suites, verify their digests and inject the harness reporter."""
import hashlib
import shutil
import subprocess
import tarfile
import tempfile
from pathlib import Path

from .config import PACKAGE, ROOT, SUITES, SUITES_DIR

MARKER = '<script src="/harness/reporter.js"></script>'


def suite_root(name):
    spec = SUITES[name]
    return SUITES_DIR / f"{spec['repo']}-{spec['commit']}"


def prepare(names=None):
    """Return {name: directory}, downloading anything missing. Idempotent."""
    SUITES_DIR.mkdir(parents=True, exist_ok=True)
    harness = SUITES_DIR / "harness"
    harness.mkdir(exist_ok=True)
    shutil.copy2(PACKAGE / "reporter.js", harness / "reporter.js")
    fixtures = SUITES_DIR / "fixtures"
    if fixtures.exists():
        shutil.rmtree(fixtures)
    shutil.copytree(PACKAGE / "fixtures", fixtures)
    # Original H.264 test video made with Apple's encoders (no downloads).
    media = ROOT / "build/media-fixtures"
    if not (media / "silent.mp4").is_file():
        subprocess.run(["swift", str(ROOT / "scripts/generate-media-fixtures.swift"), str(media)], check=True)
    shutil.copy2(media / "silent.mp4", fixtures / "video.mp4")
    out = {}
    for name in names or SUITES:
        spec, root = SUITES[name], suite_root(name)
        if not (root / spec["index"]).is_file():
            _download(spec, root)
        _inject(root / spec["index"])
        out[name] = root
    return out


def _download(spec, root):
    url = f"https://codeload.github.com/WebKit/{spec['repo']}/tar.gz/{spec['commit']}"
    with tempfile.TemporaryDirectory(dir=SUITES_DIR) as staging:
        archive = Path(staging) / "suite.tgz"
        subprocess.run(["curl", "-fLsS", "--retry", "3", "-o", str(archive), url], check=True)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        if digest != spec["sha256"]:
            raise RuntimeError(f"{spec['repo']} archive digest {digest} != pinned {spec['sha256']}")
        with tarfile.open(archive) as tar:
            if hasattr(tarfile, "data_filter"):
                tar.extractall(staging, filter="data")
            else:  # Python < 3.12 (the system 3.9): refuse unsafe members by hand
                base = Path(staging).resolve()
                for m in tar.getmembers():
                    target = (base / m.name).resolve()
                    if not str(target).startswith(str(base)) or m.issym() or m.islnk() or m.isdev():
                        raise RuntimeError(f"unsafe archive member {m.name}")
                tar.extractall(staging)
        (Path(staging) / root.name).rename(root)


def _inject(index):
    html = index.read_text()
    if MARKER in html:
        return
    if "<head>" not in html:
        raise RuntimeError(f"No <head> in {index}")
    index.write_text(html.replace("<head>", "<head>" + MARKER, 1))


def path_for(name):
    """URL path of a suite's entry page, relative to the served SUITES_DIR."""
    return f"/{suite_root(name).name}/{SUITES[name]['index']}"
