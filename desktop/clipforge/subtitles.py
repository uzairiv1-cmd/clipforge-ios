"""Subtitle files (.srt) and plain-text transcripts from word timings."""
from __future__ import annotations

from .transcribe import fmt_ts


def _two_lines(text: str, line: int = 42) -> str:
    """Breaks a long cue into two balanced lines at a space."""
    if len(text) <= line:
        return text
    spaces = [i for i, ch in enumerate(text) if ch == " "]
    if not spaces:
        return text
    mid = min(spaces, key=lambda i: abs(i - len(text) / 2))
    return text[:mid] + "\n" + text[mid + 1:]


def cues(words: list[dict], start: float = 0.0, end: float = float("inf"),
         max_chars: int = 84, max_duration: float = 6.0) -> list[dict]:
    """Readable cues (up to two lines of ~42 characters) split at sentence ends, pauses, length or 6 s;
    times relative to `start`."""
    out: list[dict] = []
    cur: list[dict] = []

    def flush():
        if cur:
            out.append({"start": max(0.0, cur[0]["start"] - start), "end": min(end, cur[-1]["end"]) - start,
                        "text": _two_lines(" ".join(w["word"] for w in cur))})
            cur.clear()

    for w in (w for w in words if w["end"] > start and w["start"] < end):
        if cur:
            length = sum(len(x["word"]) + 1 for x in cur) + len(w["word"])
            if length > max_chars or w["end"] - cur[0]["start"] > max_duration or w["start"] - cur[-1]["end"] > 0.8:
                flush()
        cur.append(w)
        if w["word"][-1:] in ".?!":
            flush()
    flush()
    for a, b in zip(out, out[1:]):
        if a["end"] > b["start"]:
            a["end"] = b["start"]
    return out


def _ts(t: float) -> str:
    ms = int(round(max(0.0, t) * 1000))
    return f"{ms // 3_600_000:02d}:{ms // 60_000 % 60:02d}:{ms // 1000 % 60:02d},{ms % 1000:03d}"


def srt(cue_list: list[dict]) -> str:
    return "\n".join(f"{i}\n{_ts(c['start'])} --> {_ts(c['end'])}\n{c['text']}\n" for i, c in enumerate(cue_list, 1))


def transcript_text(transcript: dict) -> str:
    return "\n".join(f"[{fmt_ts(s['start'])}] {s['text']}" for s in transcript["segments"])
