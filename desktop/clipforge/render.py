"""Cut, reframe (9:16 by default), burn captions and encode a single clip."""
from __future__ import annotations

import subprocess
from pathlib import Path

import numpy as np

from .media import VideoInfo
from .reframe import camera_path, face_track

OUT_W, OUT_H = 1080, 1920
MAX_FPS = 30


def _encode(quality: str = "balanced") -> list[str]:
    from .captions import QUALITIES

    preset, crf = QUALITIES.get(quality, QUALITIES["balanced"])
    return ["-c:v", "libx264", "-preset", preset, "-crf", str(crf), "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart"]

MODES = ("auto", "face", "center", "fit", "original")


def _subs_filter(ass: Path | None) -> str:
    # ffmpeg runs with cwd = clip folder, so a bare filename avoids path-escaping issues.
    return f",subtitles={ass.name}" if ass else ""


def render_clip(src: Path, info: VideoInfo, start: float, end: float, out: Path,
                ass: Path | None = None, mode: str = "auto", log=None,
                size: tuple[int, int] = (OUT_W, OUT_H), quality: str = "balanced") -> str:
    """Render one clip at `size` (width, height). Returns the reframing mode actually used."""
    if mode not in MODES:
        raise ValueError(f"mode must be one of {MODES}")
    src = src.resolve()
    out = out.resolve()
    dur = end - start
    out_w, out_h = size
    target = out_w / out_h
    is_wide = info.width / info.height > target + 0.01

    if mode in ("auto", "face") and is_wide:
        times, xs, coverage = face_track(src, start, end, info.width, info.height)
        if mode == "auto":
            mode = "face" if coverage >= 0.35 else "fit"
        if log:
            log(f"face coverage {coverage:.0%} -> {mode}")
    elif mode in ("auto", "face"):
        mode = "fit"

    if mode in ("fit", "original") or not is_wide:
        _render_filter(src, start, dur, out, ass, mode, info, out_w, out_h, quality)
        return mode
    if mode == "center":
        times, xs = np.array([0.0]), np.array([info.width / 2])
    _render_tracked(src, info, start, dur, out, ass, times, xs, out_w, out_h, quality)
    return mode


def _render_filter(src, start, dur, out, ass, mode, info: VideoInfo, out_w=OUT_W, out_h=OUT_H,
                   quality="balanced"):
    subs = _subs_filter(ass)
    if mode == "original":
        vf = f"[0:v]null{subs}[v]"
    else:
        vf = (
            f"[0:v]split[a][b];"
            f"[a]scale={out_w}:{out_h}:force_original_aspect_ratio=increase,crop={out_w}:{out_h},"
            f"boxblur=24:2,eq=brightness=-0.08[bg];"
            f"[b]scale={out_w}:{out_h}:force_original_aspect_ratio=decrease[fg];"
            f"[bg][fg]overlay=(W-w)/2:(H-h)/2{subs},fps={min(info.fps, MAX_FPS):.3f}[v]"
        )
    cmd = ["ffmpeg", "-y", "-v", "error", "-ss", f"{start:.3f}", "-t", f"{dur:.3f}", "-i", str(src),
           "-filter_complex", vf, "-map", "[v]", "-map", "0:a?", *_encode(quality), str(out)]
    subprocess.run(cmd, check=True, cwd=out.parent)


def _render_tracked(src, info: VideoInfo, start, dur, out, ass, times, xs, out_w=OUT_W, out_h=OUT_H,
                    quality="balanced"):
    fps = min(info.fps, MAX_FPS)
    crop_w = int(info.height * out_w / out_h) // 2 * 2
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
         "-vf", f"scale={out_w}:{out_h}:flags=lanczos{_subs_filter(ass)}",
         *_encode(quality), "-shortest", str(out)],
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
