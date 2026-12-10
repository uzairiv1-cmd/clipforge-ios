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
# The address cloudflared prints in a box. Not "api.trycloudflare.com", which shows up in its error messages.
CLOUDFLARE_RE = re.compile(r"https://(?!api\.)[a-z0-9-]+\.trycloudflare\.com")

_lock = threading.Lock()
_proc: subprocess.Popen | None = None
_url: str | None = None
_status = "off"          # off | downloading | starting | ready | failed
_error = ""
_detail = ""             # download progress, shown in the Connect window
_started_at = 0.0
_lines: list[str] = []   # the tool's last messages, shown if something goes wrong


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
    global _detail
    print(f"  Downloading the secure-address tool ({asset})...", flush=True)
    with requests.get(RELEASES + asset, stream=True, timeout=60) as r:
        r.raise_for_status()
        total = int(r.headers.get("content-length") or 0)
        done = 0
        with tmp.open("wb") as f:
            for chunk in r.iter_content(1 << 20):
                f.write(chunk)
                done += len(chunk)
                _detail = f"{done >> 20} of {total >> 20} MB" if total else f"{done >> 20} MB"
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


def _launch(cmd: list[str], url_re: re.Pattern, name: str, timeout: float = 35) -> bool:
    """Runs a tunnel program and waits for it to print its https address. True once it's ready; the program
    keeps running (in the background) for as long as the address is needed."""
    global _proc, _url, _status
    flags = subprocess.CREATE_NO_WINDOW if sys.platform == "win32" else 0
    _proc = proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                                    errors="replace", creationflags=flags)
    watchdog = threading.Timer(timeout, proc.terminate)   # gives up if no address comes
    watchdog.start()
    found = threading.Event()

    def read():
        global _url, _status
        for line in proc.stdout:
            line = line.rstrip()
            if line:
                print(f"  [secure address, {name}] {line}", flush=True)
                _lines[:] = (_lines + [f"{name}: {line}"])[-8:]
            m = url_re.search(line)
            if m and not found.is_set():
                watchdog.cancel()
                _url, _status = m.group(0), "ready"
                found.set()
        if found.is_set() and _proc is proc:   # the address closed later
            _url, _status = None, "off"
        found.set()

    threading.Thread(target=read, daemon=True).start()
    found.wait()
    return _status == "ready" and _proc is proc


def _run(port: int) -> None:
    global _status, _error, _url
    attempts = []
    try:
        exe = _binary()
        _status = "starting"
        # http2 rather than QUIC: QUIC uses UDP, which some routers and firewalls block.
        attempts.append(([str(exe), "tunnel", "--no-autoupdate", "--protocol", "http2",
                          "--url", f"http://localhost:{port}"], CLOUDFLARE_RE, "Cloudflare"))
    except Exception as e:  # noqa: BLE001
        _lines.append(f"Cloudflare: download failed: {e}")
    _status = "starting"
    for cmd, url_re, name in attempts:
        try:
            if _launch(cmd, url_re, name):
                log.info("Secure address for TikTok: %s", _url)
                return
        except Exception as e:  # noqa: BLE001
            _lines[:] = (_lines + [f"{name}: {e}"])[-8:]
    last = " | ".join(_lines[-3:]) or "no messages"
    _status, _error, _url = "failed", f"Cloudflare gave no address ({last})", None
    log.warning("Could not make a secure address: %s", _error)


def start(port: int) -> None:
    """Starts the tunnel in the background (idempotent)."""
    global _status, _error, _url, _started_at, _detail
    with _lock:
        stuck = _status == "starting" and time.time() - _started_at > 100
        if not stuck and _status in ("downloading", "starting", "ready") and (_proc is None or _proc.poll() is None):
            return
        if _proc and _proc.poll() is None:
            _proc.terminate()
        _status, _error, _url, _detail, _started_at = "starting", "", None, "", time.time()
        _lines.clear()
        threading.Thread(target=_run, args=(port,), daemon=True).start()


def wait(timeout: float = 45) -> str | None:
    end = time.time() + timeout
    while time.time() < end and _status in ("downloading", "starting"):
        time.sleep(0.25)
    return _url


def state() -> dict:
    status, error = _status, _error
    if status == "starting" and _started_at and time.time() - _started_at > 100:
        status = "failed"
        error = "it's taking too long (" + (" | ".join(_lines[-3:]) or "no messages from the tool") + ")"
    return {"status": status, "url": _url, "error": error, "detail": _detail}


def stop() -> None:
    global _proc, _url, _status
    if _proc and _proc.poll() is None:
        _proc.terminate()
    _proc, _url, _status = None, None, "off"


atexit.register(stop)
