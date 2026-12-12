"""A still image showing a caption look, rendered with the same ASS file and libass as real clips."""
from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path

from .captions import Look, build_ass

SAMPLE = "the truth is nobody tells you about cash flow until it is too late".split()
AT = 1.25          # seconds into the sample: the second word is being spoken, the hook title is showing


def preview_png(look: Look, captions: bool = True, scale: float = 0.5) -> bytes:
    width, height = look.size_px()
    words, t = [], 0.0
    for w in SAMPLE:
        words.append({"start": t, "end": t + 0.42, "word": w})
        t += 0.45
    with tempfile.TemporaryDirectory() as tmp:
        ass = build_ass(words, 0.0, 4.0, Path(tmp) / "look.ass", width=width, height=height, style=look,
                        captions=captions, title="Why do most startups fail?")
        pw, ph = int(width * scale) // 2 * 2, int(height * scale) // 2 * 2
        backgrounds = [f"gradients=s={width}x{height}:c0=0x2b5876:c1=0x4e4376:d=4:speed=0",
                       f"color=c=0x34506e:s={width}x{height}:d=4"]
        for bg in backgrounds:  # older ffmpeg builds don't have the gradients source
            r = subprocess.run(
                ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", bg, "-vf", f"subtitles={ass.name},scale={pw}:{ph}",
                 "-ss", f"{AT}", "-frames:v", "1", "-f", "image2pipe", "-vcodec", "png", "-"],
                capture_output=True, cwd=tmp)
            if r.returncode == 0 and r.stdout:
                return r.stdout
        raise RuntimeError(r.stderr.decode(errors="replace")[-300:])
