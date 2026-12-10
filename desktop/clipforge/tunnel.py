"""A temporary https address for this PC (Cloudflare quick tunnel), needed only while connecting TikTok:
TikTok sends you back after sign-in only to an https address, and ClipForge runs on http://localhost.

cloudflared is downloaded into desktop/tools the first time. No Cloudflare account is needed."""
from __future__ import annotations

import atexit
import logging
import os
import platform
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

import requests

log = logging.getLogger(__name__)

TOOLS = Path(os.environ.get("CLIPFORGE_TOOLS", Path(__file__).resolve().parent.parent / "tools"))
RELEASES = "https://github.com/cloudflare/cloudflared/releases/latest/download/"
URL_RE = re.compile(r"https://[a-z0-9-]+\.trycloudflare\.com")

_lock = threading.Lock()
_proc: subprocess.Popen | None = None
_url: str | None = None
_status = "off"          # off | downloading | starting | ready | failed
_error = ""


def _asset() -> str:
    machine = platform.machine().lower()
    arch = "arm64" if machine in ("arm64", "aarch64") else "amd64"
    if sys.platform == "win32":
        return f"cloudflared-windows-{arch}.exe"
    if sys.platform == "darwin":
        return f"cloudflared-darwin-{arch}.tgz"
    return f"cloudflared-linux-{arch}"


def _binary() -> Path:
    found = shutil.which("cloudflared")
    if found:
        return Path(found)
    exe = TOOLS / ("cloudflared.exe" if sys.platform == "win32" else "cloudflared")
    if exe.exists():
        return exe
    global _status
    _status = "downloading"
    TOOLS.mkdir(parents=True, exist_ok=True)
    asset = _asset()
    tmp = exe.with_suffix(".part")
    with requests.get(RELEASES + asset, stream=True, timeout=60) as r:
        r.raise_for_status()
        with tmp.open("wb") as f:
            for chunk in r.iter_content(1 << 20):
                f.write(chunk)
    if asset.endswith(".tgz"):
        import tarfile

        with tarfile.open(tmp) as t:
            member = next(m for m in t.getmembers() if m.name.endswith("cloudflared"))
            exe.write_bytes(t.extractfile(member).read())
        tmp.unlink()
    else:
        tmp.replace(exe)
    exe.chmod(0o755)
    return exe


def _run(port: int) -> None:
    global _proc, _url, _status, _error
    try:
        exe = _binary()
        _status = "starting"
        flags = subprocess.CREATE_NO_WINDOW if sys.platform == "win32" else 0
        _proc = subprocess.Popen(
            [str(exe), "tunnel", "--no-autoupdate", "--url", f"http://localhost:{port}"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8",
            errors="replace", creationflags=flags,
        )
        for line in _proc.stdout:  # cloudflared prints the address in a box on its log output
            m = URL_RE.search(line)
            if m and not _url:
                _url = m.group(0)
                _status = "ready"
                log.info("Secure address for TikTok: %s", _url)
        if _status != "ready":
            raise RuntimeError("the secure-address tool stopped before giving an address")
        _status = "off"
        _url = None
    except Exception as e:  # noqa: BLE001
        _status, _error, _url = "failed", str(e), None
        log.warning("Could not make a secure address: %s", e)


def start(port: int) -> None:
    """Starts the tunnel in the background (idempotent)."""
    global _status, _error, _url
    with _lock:
        if _status in ("downloading", "starting", "ready") and (_proc is None or _proc.poll() is None):
            return
        _status, _error, _url = "starting", "", None
        threading.Thread(target=_run, args=(port,), daemon=True).start()


def wait(timeout: float = 45) -> str | None:
    end = time.time() + timeout
    while time.time() < end and _status in ("downloading", "starting"):
        time.sleep(0.25)
    return _url


def state() -> dict:
    return {"status": _status, "url": _url, "error": _error}


def stop() -> None:
    global _proc, _url, _status
    if _proc and _proc.poll() is None:
        _proc.terminate()
    _proc, _url, _status = None, None, "off"


atexit.register(stop)
