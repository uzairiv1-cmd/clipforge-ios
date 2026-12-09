"""Download, probe and audio-extraction helpers (ffmpeg / yt-dlp)."""
from __future__ import annotations

import json
import logging
import os
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path


@dataclass
class VideoInfo:
    width: int
    height: int
    fps: float
    duration: float
    has_audio: bool


log = logging.getLogger(__name__)


def require_ffmpeg() -> None:
    for tool in ("ffmpeg", "ffprobe"):
        if not shutil.which(tool):
            raise RuntimeError(f"{tool} not found on PATH. Install ffmpeg (with libass) first.")


def probe(path: str | Path) -> VideoInfo:
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-print_format", "json", "-show_streams", "-show_format", str(path)],
        check=True, capture_output=True, text=True,
    ).stdout
    data = json.loads(out)
    video = next((s for s in data["streams"] if s["codec_type"] == "video"), None)
    if video is None:
        raise ValueError(f"{path} has no video stream")
    num, den = (video.get("avg_frame_rate") or video.get("r_frame_rate") or "30/1").split("/")
    fps = float(num) / float(den) if float(den) else 30.0
    if not fps or fps > 240:
        fps = 30.0
    w, h = int(video["width"]), int(video["height"])
    # Respect rotation metadata (phone footage).
    rot = 0
    for sd in video.get("side_data_list", []) or []:
        if "rotation" in sd:
            rot = abs(int(sd["rotation"]))
    if rot in (90, 270):
        w, h = h, w
    duration = float(data["format"].get("duration") or video.get("duration") or 0)
    has_audio = any(s["codec_type"] == "audio" for s in data["streams"])
    return VideoInfo(w, h, fps, duration, has_audio)


BROWSERS = ("firefox", "edge", "chrome", "brave")


def _needs_sign_in(err: Exception) -> bool:
    text = str(err).lower()
    return any(k in text for k in ("sign in to confirm", "not a bot", "login required", "age-restricted",
                                   "use --cookies", "confirm your age"))


def download(url: str, out_dir: Path) -> Path:
    """Download a video from YouTube (or any yt-dlp supported site) as mp4.

    If YouTube asks for a sign-in (its bot check, age-restricted videos), it retries with the YouTube
    sign-in of a browser on this PC, so a video you can watch in your browser also downloads here."""
    import yt_dlp

    out_dir.mkdir(parents=True, exist_ok=True)
    base = {
        "format": "bv*[height<=1080][ext=mp4]+ba[ext=m4a]/b[height<=1080][ext=mp4]/bv*[height<=1080]+ba/b",
        "merge_output_format": "mp4",
        "outtmpl": str(out_dir / "source.%(ext)s"),
        "quiet": True,
        "noprogress": True,
        "noplaylist": True,
    }
    cookie_file = os.environ.get("CLIPFORGE_COOKIES")
    if cookie_file and Path(cookie_file).exists():
        base["cookiefile"] = cookie_file

    def attempt(extra: dict) -> Path:
        with yt_dlp.YoutubeDL({**base, **extra}) as ydl:
            info = ydl.extract_info(url, download=True)
            path = Path(ydl.prepare_filename(info))
        return path if path.exists() else path.with_suffix(".mp4")

    try:
        return attempt({})
    except Exception as first:  # noqa: BLE001
        if not _needs_sign_in(first) or "cookiefile" in base:
            raise
        log.info("YouTube asked for a sign-in; trying the browsers' sign-in")
        for browser in BROWSERS:
            try:
                return attempt({"cookiesfrombrowser": (browser,)})
            except Exception as e:  # noqa: BLE001 - browser not installed, locked, or not signed in
                log.info("Download with %s's sign-in failed: %s", browser, e)
        raise RuntimeError(
            "YouTube wants you to sign in before this video can be downloaded. Sign in to YouTube in "
            "Firefox and try again (Chrome and Edge keep their sign-in locked while they're open, so close "
            "them first if you use those). Or download the video yourself and drop the file into ClipForge."
        ) from first


def extract_audio(src: Path, dst: Path) -> Path:
    """16 kHz mono WAV, which is what Whisper wants."""
    subprocess.run(
        ["ffmpeg", "-y", "-v", "error", "-i", str(src), "-vn", "-ac", "1", "-ar", "16000", str(dst)],
        check=True,
    )
    return dst


def thumbnail(src: Path, dst: Path, at: float = 1.0) -> Path:
    subprocess.run(
        ["ffmpeg", "-y", "-v", "error", "-ss", f"{at:.2f}", "-i", str(src), "-frames:v", "1",
         "-vf", "scale=360:-2", str(dst)],
        check=True,
    )
    return dst
