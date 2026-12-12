"""End-to-end: source -> transcript -> clip selection -> rendered shorts."""
from __future__ import annotations

import json
import re
import shutil
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

from . import media, subtitles, transcribe as stt
from .captions import Look, build_ass
from .render import render_clip
from .selector import select_clips


@dataclass
class Options:
    num_clips: int = 5
    min_len: float = 20
    max_len: float = 60
    mode: str = "auto"              # auto | face | center | fit | original
    captions: bool = True
    whisper_model: str = "small"
    language: str | None = None
    instructions: str = ""
    use_claude: bool | None = None  # legacy switch; prefer `engine`
    engine: str = "auto"            # auto | claude | local | heuristic
    look: Look = field(default_factory=Look)    # caption style, extras and output shape


Progress = Callable[[str, float], None]


def _slug(s: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")[:40] or "clip"


def run(source: str, work_dir: Path, opts: Options, progress: Progress | None = None) -> dict:
    """`source` is a local file path or a URL. Returns the result manifest."""
    media.require_ffmpeg()
    p = progress or (lambda msg, frac: print(f"[{frac:5.0%}] {msg}"))
    work_dir.mkdir(parents=True, exist_ok=True)

    # 1. Source video
    if re.match(r"^https?://", source):
        p("Downloading video", 0.02)
        video = media.download(source, work_dir)
    else:
        src = Path(source).expanduser().resolve()
        video = work_dir / f"source{src.suffix}"
        if src != video.resolve():
            p("Copying source", 0.02)
            shutil.copy2(src, video)
    info = media.probe(video)
    p(f"Video: {info.width}x{info.height} @ {info.fps:.0f}fps, {stt.fmt_ts(info.duration)}", 0.05)

    # 2. Transcript (cached)
    tpath = work_dir / "transcript.json"
    if tpath.exists():
        transcript = stt.load(tpath)
        p("Loaded cached transcript", 0.40)
    else:
        if not info.has_audio:
            raise ValueError("Video has no audio track to transcribe.")
        p("Extracting audio", 0.06)
        wav = media.extract_audio(video, work_dir / "audio.wav")
        p(f"Transcribing with Whisper ({opts.whisper_model})", 0.08)
        transcript = stt.transcribe(
            wav, opts.whisper_model, opts.language,
            progress=lambda f: p("Transcribing", 0.08 + 0.32 * f),
        )
        stt.save(transcript, tpath)
        wav.unlink(missing_ok=True)
        if transcript.get("device"):
            p(f"Transcribed on the {'graphics card' if transcript['device'] == 'cuda' else 'processor'}", 0.40)

    # Full-video transcript and subtitles
    (work_dir / "transcript.txt").write_text(subtitles.transcript_text(transcript), encoding="utf-8")
    (work_dir / "subtitles.srt").write_text(subtitles.srt(subtitles.cues(stt.all_words(transcript))), encoding="utf-8")

    # 3. Pick moments
    p("Finding the best moments", 0.42)
    clips, method = select_clips(
        transcript, opts.num_clips, opts.min_len, opts.max_len, opts.instructions,
        opts.use_claude, info.duration, engine=opts.engine,
        progress=lambda msg, f: p(msg, 0.42 + 0.08 * f),
    )
    p(f"Selected {len(clips)} clips ({method})", 0.50)

    # 4. Render
    clip_dir = work_dir / "clips"
    shutil.rmtree(clip_dir, ignore_errors=True)  # don't mix in clips from an earlier run
    clip_dir.mkdir()
    results = []
    for n, c in enumerate(clips, 1):
        base = 0.50 + 0.48 * (n - 1) / max(len(clips), 1)
        p(f"Rendering clip {n}/{len(clips)}: {c.title}", base)
        name = f"{n:02d}-{_slug(c.title)}"
        out = clip_dir / f"{name}.mp4"
        look = opts.look
        # Optional breathing room before and after the moment, kept inside the video.
        start = max(0.0, c.start - look.pad_before)
        end = min(info.duration, c.end + look.pad_after) if info.duration else c.end + look.pad_after
        width, height = look.size_px()
        ass = None
        if opts.captions or look.hook_title or look.progress_bar:
            ass = build_ass(stt.words_between(transcript, start, end), start, end, clip_dir / f"{name}.ass",
                            width=width, height=height, style=look, captions=opts.captions, title=c.title)
        used = render_clip(video, info, start, end, out, ass, opts.mode,
                           log=lambda m: p(f"Clip {n}: {m}", base), size=(width, height), quality=look.quality)
        thumb = media.thumbnail(out, clip_dir / f"{name}.jpg", at=min(1.0, (end - start) / 2))
        words = stt.words_between(transcript, start, end)
        srt = clip_dir / f"{name}.srt"
        srt.write_text(subtitles.srt(subtitles.cues(words, start, end)), encoding="utf-8")
        results.append(c.to_dict() | {
            "start": round(start, 3), "end": round(end, 3), "duration": round(end - start, 3),
            "size": f"{width}x{height}",
            "subtitles": f"clips/{srt.name}",
            "file": f"clips/{out.name}", "thumbnail": f"clips/{thumb.name}",
            "captions": f"clips/{ass.name}" if ass else None, "reframe": used,
            "transcript": " ".join(w["word"] for w in words),
        })

    manifest = {"source": source, "video": info.__dict__, "method": method, "clips": results,
                "transcript": "transcript.txt", "subtitles": "subtitles.srt",
                "device": transcript.get("device")}
    (work_dir / "clips.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
    p("Done", 1.0)
    return manifest
