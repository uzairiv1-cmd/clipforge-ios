"""Cut, reframe to 9:16, burn captions and encode a single clip."""
from __future__ import annotations

import subprocess
from pathlib import Path

import numpy as np

from .media import VideoInfo
from .reframe import camera_path, face_track

OUT_W, OUT_H = 1080, 1920
MAX_FPS = 30
ENCODE = ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-pix_fmt", "yuv420p",
          "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart"]

MODES = ("auto", "face", "center", "fit", "original")


def _subs_filter(ass: Path | None) -> str:
    # ffmpeg runs with cwd = clip folder, so a bare filename avoids path-escaping issues.
    return f",subtitles={ass.name}" if ass else ""


def render_clip(src: Path, info: VideoInfo, start: float, end: float, out: Path,
                ass: Path | None = None, mode: str = "auto", log=None) -> str:
    """Render one clip. Returns the reframing mode actually used."""
    if mode not in MODES:
        raise ValueError(f"mode must be one of {MODES}")
    src = src.resolve()
    out = out.resolve()
    dur = end - start
    is_wide = info.width / info.height > 9 / 16 + 0.01

    if mode in ("auto", "face") and is_wide:
        times, xs, coverage = face_track(src, start, end, info.width, info.height)
        if mode == "auto":
            mode = "face" if coverage >= 0.35 else "fit"
        if log:
            log(f"face coverage {coverage:.0%} -> {mode}")
    elif mode in ("auto", "face"):
        mode = "fit"

    if mode in ("fit", "original") or not is_wide:
        _render_filter(src, start, dur, out, ass, mode, info)
        return mode
    if mode == "center":
        times, xs = np.array([0.0]), np.array([info.width / 2])
    _render_tracked(src, info, start, dur, out, ass, times, xs)
    return mode


def _render_filter(src, start, dur, out, ass, mode, info: VideoInfo):
    subs = _subs_filter(ass)
    if mode == "original":
        vf = f"[0:v]null{subs}[v]"
    else:
        vf = (
            f"[0:v]split[a][b];"
            f"[a]scale={OUT_W}:{OUT_H}:force_original_aspect_ratio=increase,crop={OUT_W}:{OUT_H},"
            f"boxblur=24:2,eq=brightness=-0.08[bg];"
            f"[b]scale={OUT_W}:{OUT_H}:force_original_aspect_ratio=decrease[fg];"
            f"[bg][fg]overlay=(W-w)/2:(H-h)/2{subs},fps={min(info.fps, MAX_FPS):.3f}[v]"
        )
    cmd = ["ffmpeg", "-y", "-v", "error", "-ss", f"{start:.3f}", "-t", f"{dur:.3f}", "-i", str(src),
           "-filter_complex", vf, "-map", "[v]", "-map", "0:a?", *ENCODE, str(out)]
    subprocess.run(cmd, check=True, cwd=out.parent)


def _render_tracked(src, info: VideoInfo, start, dur, out, ass, times, xs):
    fps = min(info.fps, MAX_FPS)
    crop_w = int(info.height * 9 / 16) // 2 * 2
    crop_h = info.height // 2 * 2
    n_frames = int(round(dur * fps)) + 2
    x0 = camera_path(times, xs, n_frames, fps, info.width, crop_w)

    dec = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-ss", f"{start:.3f}", "-t", f"{dur:.3f}", "-i", str(src),
         "-vf", f"fps={fps:.3f}", "-f", "rawvideo", "-pix_fmt", "bgr24", "-"],
        stdout=subprocess.PIPE,
    )
    enc = subprocess.Popen(
        ["ffmpeg", "-y", "-v", "error",
         "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{crop_w}x{crop_h}", "-r", f"{fps:.3f}", "-i", "-",
         "-ss", f"{start:.3f}", "-t", f"{dur:.3f}", "-i", str(src),
         "-map", "0:v", "-map", "1:a?",
         "-vf", f"scale={OUT_W}:{OUT_H}:flags=lanczos{_subs_filter(ass)}",
         *ENCODE, "-shortest", str(out)],
        stdin=subprocess.PIPE, cwd=out.parent,
    )
    frame_bytes = info.width * info.height * 3
    i = 0
    try:
        while True:
            buf = dec.stdout.read(frame_bytes)
            if len(buf) < frame_bytes:
                break
            frame = np.frombuffer(buf, np.uint8).reshape(info.height, info.width, 3)
            x = int(x0[min(i, len(x0) - 1)])
            enc.stdin.write(np.ascontiguousarray(frame[:crop_h, x:x + crop_w]).tobytes())
            i += 1
    finally:
        enc.stdin.close()
        dec.wait()
        enc.wait()
    if enc.returncode != 0:
        raise RuntimeError(f"ffmpeg encode failed for {out.name}")
