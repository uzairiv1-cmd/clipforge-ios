"""Smart 16:9 -> 9:16 reframing: follow the speaker's face with a smoothed virtual camera."""
from __future__ import annotations

import subprocess
from pathlib import Path

import numpy as np

DETECT_FPS = 4
DETECT_WIDTH = 640


def _detector():
    import cv2

    return cv2.CascadeClassifier(cv2.data.haarcascades + "haarcascade_frontalface_default.xml")


def face_track(src: Path, start: float, end: float, src_w: int, src_h: int) -> tuple[np.ndarray, np.ndarray, float]:
    """Return (times, x_centers_in_source_px, face_coverage) sampled at DETECT_FPS."""
    import cv2

    dw = DETECT_WIDTH
    dh = int(round(src_h * dw / src_w / 2)) * 2
    proc = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-ss", f"{start:.3f}", "-t", f"{end - start:.3f}", "-i", str(src),
         "-vf", f"fps={DETECT_FPS},scale={dw}:{dh}", "-f", "rawvideo", "-pix_fmt", "gray", "-"],
        stdout=subprocess.PIPE,
    )
    det = _detector()
    frame_bytes = dw * dh
    times, xs = [], []
    prev_x: float | None = None
    i = 0
    hits = 0
    while True:
        buf = proc.stdout.read(frame_bytes)
        if len(buf) < frame_bytes:
            break
        gray = np.frombuffer(buf, np.uint8).reshape(dh, dw)
        faces = det.detectMultiScale(gray, scaleFactor=1.1, minNeighbors=5, minSize=(dh // 12, dh // 12))
        x = np.nan
        if len(faces):
            hits += 1
            # Prefer the biggest face; break ties toward the previous position (stickiness).
            def key(f):
                fx, fy, fw, fh = f
                cx = fx + fw / 2
                stick = -abs(cx - prev_x) * 0.5 if prev_x is not None else 0
                return fw * fh + stick
            fx, fy, fw, fh = max(faces, key=key)
            x = (fx + fw / 2) * src_w / dw
            prev_x = fx + fw / 2
        times.append(i / DETECT_FPS)
        xs.append(x)
        i += 1
    proc.wait()
    times_a, xs_a = np.array(times), np.array(xs, dtype=float)
    coverage = hits / max(len(xs), 1)
    return times_a, xs_a, coverage


def camera_path(times: np.ndarray, xs: np.ndarray, n_frames: int, fps: float,
                src_w: int, crop_w: int) -> np.ndarray:
    """Turn noisy detections into a steady per-frame crop x offset."""
    center = src_w / 2
    if len(xs) == 0 or np.all(np.isnan(xs)):
        return np.full(n_frames, int((src_w - crop_w) / 2))
    # Fill gaps by holding the last known position.
    filled = xs.copy()
    last = next(v for v in filled if not np.isnan(v))
    for k in range(len(filled)):
        if np.isnan(filled[k]):
            filled[k] = last
        else:
            last = filled[k]
    # Median filter removes single-frame false positives.
    k = 5
    padded = np.pad(filled, (k // 2, k // 2), mode="edge")
    med = np.array([np.median(padded[i:i + k]) for i in range(len(filled))])
    # Dead zone: only move the camera when the subject leaves the middle of the frame.
    dead = crop_w * 0.12
    cam = np.empty_like(med)
    cur = med[0]
    for i, v in enumerate(med):
        if abs(v - cur) > dead:
            cur = v - np.sign(v - cur) * dead * 0.5
        cam[i] = cur
    # Interpolate to video frame rate and ease with an exponential smoother.
    t_frames = np.arange(n_frames) / fps
    per_frame = np.interp(t_frames, times, cam) if len(times) > 1 else np.full(n_frames, cam[0])
    alpha = 1 - np.exp(-1 / (fps * 0.25))  # ~0.25s time constant
    smooth = np.empty_like(per_frame)
    s = per_frame[0]
    for i, v in enumerate(per_frame):
        s += alpha * (v - s)
        smooth[i] = s
    x0 = np.clip(smooth - crop_w / 2, 0, src_w - crop_w)
    if np.isnan(x0).any():
        x0 = np.full(n_frames, center - crop_w / 2)
    return x0.astype(int)
