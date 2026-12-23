"""Opt-in download of the official Linux x64 dedicated server, never redistributed."""

import hashlib
from pathlib import Path
import platform
import subprocess
import tempfile


VERSION = "2.1.28"
SHA256 = "5f207455970c4cfb9eee40c258c08122c7544a2b1f2bcf9d02bb94d901c33cbb"
URL = f"https://factorio.com/get-download/{VERSION}/headless/linux64"
ROOT = Path(__file__).resolve().parent.parent / ".local-game" / ("headless-" + VERSION)
BINARY = ROOT / "bin/x64/factorio"


def fetch():
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        raise RuntimeError("Automatic download requires Linux x86-64")
    if BINARY.is_file():
        return BINARY
    ROOT.parent.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT.parent) as directory:
        target = Path(directory) / "server.tar.xz"
        digest = hashlib.sha256()
        subprocess.run(
            [
                "curl",
                "-q",
                "--fail",
                "--silent",
                "--show-error",
                "--location",
                "--proto",
                "=https",
                "--max-time",
                "300",
                "--max-filesize",
                "120000000",
                URL,
                "-o",
                str(target),
            ],
            check=True,
        )
        with target.open("rb") as f:
            while chunk := f.read(256 * 1024):
                digest.update(chunk)
        if digest.hexdigest() != SHA256:
            raise RuntimeError("Headless checksum mismatch; not extracting")
        subprocess.run(
            ["tar", "--no-same-owner", "-xJf", str(target), "-C", directory], check=True
        )
        (Path(directory) / "factorio").rename(ROOT)
    return BINARY
