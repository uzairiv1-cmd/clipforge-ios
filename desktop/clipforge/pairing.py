"""Pairing with the ClipForge iPhone app over the home Wi-Fi.

The iPhone gets the PC's address and a secret code from a QR code (clipforge://pair?...). Every request from
another device must carry that code; requests from this PC itself don't need it."""
from __future__ import annotations

import hmac
import json
import secrets
import socket
from pathlib import Path
from urllib.parse import urlencode

from .publish import WORKSPACE

FILE = WORKSPACE / "pairing.json"


def token() -> str:
    try:
        return json.loads(FILE.read_text(encoding="utf-8"))["token"]
    except (OSError, ValueError, KeyError):
        return reset()


def reset() -> str:
    """A new code: phones paired with the old one are disconnected."""
    new = secrets.token_urlsafe(18)
    FILE.parent.mkdir(parents=True, exist_ok=True)
    FILE.write_text(json.dumps({"token": new}), encoding="utf-8")
    return new


def check(given: str | None) -> bool:
    return bool(given) and hmac.compare_digest(given, token())


def lan_ip() -> str | None:
    """This PC's address on the home network (no traffic is sent)."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.168.0.1", 9))
            ip = s.getsockname()[0]
        return None if ip.startswith("127.") else ip
    except OSError:
        return None


def computer_name() -> str:
    """The PC's short name (e.g. DESKTOP-4F2K9), without network suffixes like .local."""
    name = (socket.gethostname() or "PC").split(".")[0]
    return name[:24] or "PC"


def pair_link(port: int) -> dict:
    ip = lan_ip()
    host = f"{ip}:{port}" if ip else None
    url = "clipforge://pair?" + urlencode({"host": host or "", "token": token(), "name": computer_name()})
    return {"host": host, "token": token(), "name": computer_name(), "url": url, "qr": _qr_svg(url) if host else None}


def cloud_link(public_url: str) -> dict:
    """The pairing link for a server in the cloud, reached through its https address."""
    url = "clipforge://pair?" + urlencode({"host": public_url.rstrip("/"), "token": token(), "name": "Cloud"})
    return {"host": public_url, "token": token(), "name": "Cloud", "url": url, "qr": _qr_svg(url)}


def _qr_svg(text: str) -> str | None:
    try:
        import qrcode
        import qrcode.image.svg
    except ImportError:
        return None
    img = qrcode.make(text, image_factory=qrcode.image.svg.SvgPathImage, box_size=10, border=2)
    return img.to_string(encoding="unicode")


__all__ = ["token", "reset", "check", "lan_ip", "pair_link", "cloud_link", "computer_name", "Path"]
