"""Speech-to-text with word-level timestamps (faster-whisper)."""
from __future__ import annotations

import glob
import json
import logging
import os
import site
import subprocess
import sys
from pathlib import Path
from typing import Callable

log = logging.getLogger(__name__)

Word = dict  # {"start": float, "end": float, "word": str}
Segment = dict  # {"start": float, "end": float, "text": str, "words": [Word]}


def _add_cuda_libraries() -> None:
    """On Windows, the NVIDIA libraries installed with pip (nvidia-cublas-cu12, nvidia-cudnn-cu12)
    live in site-packages/nvidia/*/bin; make them findable for the GPU build of Whisper."""
    if sys.platform != "win32":
        return
    bases = list(site.getsitepackages()) + [site.getusersitepackages()]
    for base in bases:
        for d in glob.glob(os.path.join(base, "nvidia", "*", "bin")):
            try:
                os.add_dll_directory(d)
            except OSError:
                pass
            if d not in os.environ.get("PATH", ""):
                os.environ["PATH"] = d + os.pathsep + os.environ.get("PATH", "")


def gpu_available() -> bool:
    try:
        import ctranslate2

        return ctranslate2.get_cuda_device_count() > 0
    except Exception:  # noqa: BLE001
        return False


def transcribe(audio: Path, model_size: str = "small", language: str | None = None,
               device: str = "auto", progress: Callable[[float], None] | None = None) -> dict:
    """Uses the NVIDIA graphics card when it works, otherwise the processor."""
    _add_cuda_libraries()
    attempts = []
    if device in ("auto", "cuda") and gpu_available():
        attempts.append(("cuda", "float16"))
    if device in ("auto", "cpu") or not attempts:
        attempts.append(("cpu", "int8"))
    last_error: Exception | None = None
    for dev, compute in attempts:
        try:
            result = _transcribe(audio, model_size, language, dev, compute, progress)
            result["device"] = dev
            return result
        except Exception as e:  # noqa: BLE001 - e.g. missing cuBLAS/cuDNN: retry on the processor
            last_error = e
            log.warning("Transcription on %s failed (%s)%s", dev, e, "; trying the processor" if dev == "cuda" else "")
    raise RuntimeError(f"Transcription failed: {last_error}")


def _transcribe(audio: Path, model_size: str, language: str | None, device: str, compute: str,
                progress: Callable[[float], None] | None) -> dict:
    from faster_whisper import WhisperModel

    model = WhisperModel(model_size, device=device, compute_type=compute)
    segments_iter, info = model.transcribe(
        read_samples(audio), language=language, word_timestamps=True, vad_filter=True,
    )
    segments: list[Segment] = []
    for seg in segments_iter:
        words = [
            {"start": round(w.start, 3), "end": round(w.end, 3), "word": w.word.strip()}
            for w in (seg.words or []) if w.word.strip()
        ]
        segments.append({"start": round(seg.start, 3), "end": round(seg.end, 3),
                         "text": seg.text.strip(), "words": words})
        if progress and info.duration:
            progress(min(1.0, seg.end / info.duration))
    return {"language": info.language, "duration": info.duration, "segments": segments}


def read_samples(audio: Path):
    """16 kHz mono float samples decoded by ffmpeg. Handing Whisper the samples (instead of a file name)
    avoids its PyAV decoder, whose options change between PyAV releases."""
    import numpy as np

    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(audio), "-f", "f32le", "-ac", "1", "-ar", "16000", "-"],
        check=True, capture_output=True,
    ).stdout
    return np.frombuffer(raw, dtype=np.float32).copy()


def load(path: Path) -> dict:
    return json.loads(Path(path).read_text(encoding="utf-8"))


def save(transcript: dict, path: Path) -> None:
    Path(path).write_text(json.dumps(transcript, ensure_ascii=False, indent=1), encoding="utf-8")


def all_words(transcript: dict) -> list[Word]:
    return [w for s in transcript["segments"] for w in s["words"]]


def words_between(transcript: dict, start: float, end: float) -> list[Word]:
    return [w for w in all_words(transcript) if w["end"] > start and w["start"] < end]


def fmt_ts(t: float) -> str:
    h, rem = divmod(t, 3600)
    m, s = divmod(rem, 60)
    return f"{int(h)}:{int(m):02d}:{s:04.1f}" if h else f"{int(m):02d}:{s:04.1f}"
