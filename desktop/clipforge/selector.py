"""Pick the most shareable moments from a transcript.

Uses Claude when credentials are available; otherwise falls back to a simple
local heuristic so the tool still works offline.
"""
from __future__ import annotations

import json
import logging
import os
import re
from dataclasses import asdict, dataclass, field
from pathlib import Path

from .transcribe import all_words, fmt_ts

log = logging.getLogger(__name__)

MODEL = "claude-opus-5-5"


@dataclass
class ClipCandidate:
    start: float
    end: float
    title: str
    hook: str = ""
    reason: str = ""
    score: int = 50
    hashtags: list[str] = field(default_factory=list)

    @property
    def duration(self) -> float:
        return self.end - self.start

    def to_dict(self) -> dict:
        return asdict(self) | {"duration": round(self.duration, 2)}


CLIP_SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "required": ["clips"],
    "properties": {
        "clips": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "required": ["start", "end", "title", "hook", "reason", "score", "hashtags"],
                "properties": {
                    "start": {"type": "number", "description": "Clip start, seconds from video start"},
                    "end": {"type": "number", "description": "Clip end, seconds from video start"},
                    "title": {"type": "string", "description": "Punchy title for the short, under 70 chars"},
                    "hook": {"type": "string", "description": "The opening line that grabs attention"},
                    "reason": {"type": "string", "description": "Why this moment works as a standalone short"},
                    "score": {"type": "integer", "description": "Predicted virality 0-100"},
                    "hashtags": {"type": "array", "items": {"type": "string"}},
                },
            },
        }
    },
}

SYSTEM = """You are a senior short-form video editor. You find the moments in long videos \
(podcasts, interviews, talks, streams, lectures) that will perform best as standalone \
vertical shorts on TikTok, YouTube Shorts and Instagram Reels.

A great clip:
- Opens with a strong hook in the first 3 seconds (a bold claim, question, surprising fact, conflict or emotional beat). Never start mid-thought.
- Is self-contained: a viewer with no context understands it.
- Has a payoff: a punchline, insight, story resolution or quotable line. Ends on a complete sentence.
- Has energy: strong opinions, humour, vulnerability, practical value or controversy.

Rules:
- Start and end times must come from the transcript timestamps, aligned to sentence boundaries.
- Respect the requested duration range strictly.
- Clips must not overlap.
- Score honestly: reserve 90+ for genuinely exceptional moments.
- Order clips by score, best first."""


def _transcript_for_prompt(transcript: dict) -> str:
    lines = []
    for seg in transcript["segments"]:
        lines.append(f"[{seg['start']:.1f}-{seg['end']:.1f}] {seg['text']}")
    return "\n".join(lines)


def select_with_claude(transcript: dict, num_clips: int, min_len: float, max_len: float,
                       instructions: str = "") -> list[ClipCandidate]:
    import anthropic

    client = anthropic.Anthropic()
    duration = transcript.get("duration") or (transcript["segments"][-1]["end"] if transcript["segments"] else 0)
    user = (
        f"Video length: {fmt_ts(duration)} ({duration:.0f}s).\n"
        f"Find up to {num_clips} clips, each between {min_len:.0f} and {max_len:.0f} seconds long.\n"
        + (f"Extra instructions from the creator: {instructions}\n" if instructions else "")
        + "\nTranscript (each line is [start-end seconds] text):\n<transcript>\n"
        + _transcript_for_prompt(transcript)
        + "\n</transcript>"
    )
    request = dict(
        model=MODEL,
        max_tokens=32000,
        system=SYSTEM,
        messages=[{"role": "user", "content": user}],
        output_config={"effort": "high", "format": {"type": "json_schema", "schema": CLIP_SCHEMA}},
    )
    try:
        # Server-side fallback re-runs the request on another model if this one declines.
        with client.beta.messages.stream(
            **request, betas=["server-side-fallback-2026-07-01"], fallbacks="default",
        ) as stream:
            msg = stream.get_final_message()
    except anthropic.BadRequestError as e:
        log.warning("Retrying without server-side fallback: %s", e)
        with client.messages.stream(**request) as stream:
            msg = stream.get_final_message()

    if msg.stop_reason == "refusal":
        raise RuntimeError("Claude declined to analyse this transcript.")
    if msg.stop_reason == "max_tokens":
        raise RuntimeError("Clip selection response was truncated.")
    text = "".join(b.text for b in msg.content if b.type == "text")
    data = json.loads(text)
    return [ClipCandidate(**c) for c in data["clips"]]


# ---------------------------------------------------------------- heuristic ---

_HOOK_WORDS = re.compile(
    r"\b(never|always|secret|mistake|truth|actually|crazy|insane|biggest|worst|best|why|how|"
    r"nobody|everyone|money|million|billion|love|hate|fail|failed|wrong|stop|must|need)\b", re.I)


def select_heuristic(transcript: dict, num_clips: int, min_len: float, max_len: float) -> list[ClipCandidate]:
    """Offline fallback: score sentence-aligned windows by speech density and hook words."""
    segs = transcript["segments"]
    if not segs:
        return []
    target = (min_len + max_len) / 2
    candidates = []
    for i, first in enumerate(segs):
        text_parts, j = [], i
        while j < len(segs) and segs[j]["end"] - first["start"] <= max_len:
            text_parts.append(segs[j]["text"])
            j += 1
        if j == i:
            continue
        end = segs[j - 1]["end"]
        dur = end - first["start"]
        if dur < min_len:
            continue
        text = " ".join(text_parts)
        words = len(text.split())
        wps = words / max(dur, 1)
        hooks = len(_HOOK_WORDS.findall(text))
        opener = first["text"]
        score = (
            min(wps / 3.0, 1.0) * 40
            + min(hooks / 6, 1.0) * 30
            + (10 if "?" in opener or "!" in opener else 0)
            + (10 if _HOOK_WORDS.search(opener) else 0)
            + (10 - min(abs(dur - target) / target * 10, 10))
        )
        candidates.append(ClipCandidate(
            start=first["start"], end=end, title=opener[:70] or "Clip",
            hook=opener, reason="Selected by offline heuristic (no Claude credentials).",
            score=int(min(score, 99)),
        ))
    candidates.sort(key=lambda c: c.score, reverse=True)
    chosen: list[ClipCandidate] = []
    for c in candidates:
        if all(c.end <= o.start or c.start >= o.end for o in chosen):
            chosen.append(c)
        if len(chosen) >= num_clips:
            break
    return chosen


# ------------------------------------------------------------- local AI (Ollama) ---

OLLAMA_URL = os.environ.get("OLLAMA_HOST", "http://127.0.0.1:11434").rstrip("/")
LOCAL_MODEL = os.environ.get("CLIPFORGE_LOCAL_MODEL", "qwen3:8b")

REVIEW_SCHEMA = {
    "type": "object",
    "required": ["title", "hook", "reason", "score", "hashtags"],
    "properties": {
        "title": {"type": "string"},
        "hook": {"type": "string"},
        "reason": {"type": "string"},
        "score": {"type": "integer"},
        "hashtags": {"type": "array", "items": {"type": "string"}},
    },
}

REVIEW_SYSTEM = """You are a senior short-form video editor. You judge whether an excerpt from a long video \
(podcast, interview, talk, stream) works as a standalone vertical short on TikTok, YouTube Shorts or Reels. \
Great shorts open with a strong hook, make sense without context, have a payoff (punchline, insight, story \
resolution or quotable line) and carry energy. Score honestly from 0 to 100: reserve 90+ for exceptional \
moments, and score low when the excerpt needs context or starts mid-thought.
Answer in JSON with: title (punchy, under 60 characters, no hashtags), hook (the most attention-grabbing \
sentence, quoted exactly), reason (one sentence), score (0-100), hashtags (3-5, without #)."""


def ollama_status() -> dict:
    """Whether the local AI is running and has the model downloaded."""
    import requests

    try:
        r = requests.get(f"{OLLAMA_URL}/api/tags", timeout=2)
        names = [m.get("name", "") for m in r.json().get("models", [])]
    except Exception:  # noqa: BLE001
        return {"running": False, "ready": False, "model": LOCAL_MODEL, "models": []}
    want = LOCAL_MODEL if ":" in LOCAL_MODEL else LOCAL_MODEL + ":latest"
    return {"running": True, "ready": want in names, "model": LOCAL_MODEL, "models": names}


def review_with_ollama(text: str, duration: float, focus: str = "") -> dict:
    import requests

    prompt = f'Excerpt ({duration:.0f} seconds):\n"""\n{text[:4000]}\n"""'
    if focus:
        prompt += f"\n\nThe creator wants clips about: {focus}. Score excerpts that don't match lower."
    r = requests.post(f"{OLLAMA_URL}/api/chat", timeout=300, json={
        "model": LOCAL_MODEL,
        "messages": [{"role": "system", "content": REVIEW_SYSTEM}, {"role": "user", "content": prompt}],
        "format": REVIEW_SCHEMA,
        "stream": False,
        "think": False,
        "options": {"temperature": 0.2},
    })
    r.raise_for_status()
    data = json.loads(r.json()["message"]["content"])
    return data


def select_with_local_ai(transcript: dict, num_clips: int, min_len: float, max_len: float,
                         instructions: str = "", progress=None) -> list[ClipCandidate]:
    """The local model has a small context, so heuristic candidates are reviewed one at a time."""
    pool = select_heuristic(transcript, num_clips * 3, min_len, max_len)
    words = all_words(transcript)
    reviewed, failures = [], 0
    for i, c in enumerate(pool):
        if progress:
            progress(f"Local AI is reviewing moment {i + 1} of {len(pool)}", i / max(len(pool), 1))
        text = " ".join(w["word"] for w in words if w["end"] > c.start and w["start"] < c.end)
        try:
            r = review_with_ollama(text, c.duration, instructions)
            ai = max(0, min(100, int(r.get("score", c.score))))
            c.score = round(ai * 0.75 + c.score * 0.25)
            c.title = (r.get("title") or c.title).strip()[:80]
            c.hook = r.get("hook") or c.hook
            c.reason = r.get("reason") or c.reason
            c.hashtags = [h.replace("#", "").replace(" ", "") for h in (r.get("hashtags") or [])][:5]
        except Exception as e:  # noqa: BLE001 - keep the heuristic score
            failures += 1
            log.warning("Local AI review failed: %s", e)
        reviewed.append(c)
    if pool and failures == len(pool):
        raise RuntimeError("The local AI didn't answer. Is Ollama running?")
    return reviewed


def claude_configured() -> bool:
    if os.environ.get("ANTHROPIC_API_KEY") or os.environ.get("ANTHROPIC_AUTH_TOKEN"):
        return True
    return (Path.home() / ".config" / "anthropic").exists()


# ---------------------------------------------------------------- refinement ---

def snap_to_words(clip: ClipCandidate, transcript: dict, duration: float,
                  pad: float = 0.15) -> ClipCandidate:
    """Align boundaries to actual word timings so clips never cut a word in half."""
    words = all_words(transcript)
    if words:
        starts = [w for w in words if w["start"] >= clip.start - 0.5]
        if starts:
            clip.start = starts[0]["start"]
        ends = [w for w in words if w["end"] <= clip.end + 0.5]
        if ends:
            clip.end = ends[-1]["end"]
    clip.start = max(0.0, clip.start - pad)
    clip.end = min(duration, clip.end + pad) if duration else clip.end + pad
    return clip


ENGINES = ("auto", "claude", "local", "heuristic")


def select_clips(transcript: dict, num_clips: int = 5, min_len: float = 20, max_len: float = 60,
                 instructions: str = "", use_claude: bool | None = None,
                 duration: float = 0, engine: str = "auto", progress=None) -> tuple[list[ClipCandidate], str]:
    """Returns (clips, method).

    engine: "claude" (needs an API key), "local" (Ollama on this PC), "heuristic" (built-in scorer),
    or "auto": Claude if a key is set up, else the local AI if it's running, else the built-in scorer.
    """
    if use_claude is False:
        engine = "heuristic"
    elif use_claude is True:
        engine = "claude"
    order = {"claude": ["claude"], "local": ["local"], "heuristic": []}.get(engine)
    if order is None:  # auto
        order = (["claude"] if claude_configured() else []) + (["local"] if ollama_status()["ready"] else [])
    method = "heuristic"
    clips: list[ClipCandidate] = []
    for eng in order:
        try:
            if eng == "claude":
                clips = select_with_claude(transcript, num_clips, min_len, max_len, instructions)
                method = "claude"
            else:
                clips = select_with_local_ai(transcript, num_clips, min_len, max_len, instructions, progress)
                method = f"local AI ({LOCAL_MODEL})"
            break
        except Exception as e:  # noqa: BLE001
            if engine != "auto":
                raise
            log.warning("%s clip selection unavailable (%s); trying the next option.", eng, e)
    if method == "heuristic":
        clips = select_heuristic(transcript, num_clips, min_len, max_len)

    out: list[ClipCandidate] = []
    for c in clips:
        if c.end <= c.start:
            continue
        c = snap_to_words(c, transcript, duration)
        c.score = max(0, min(100, int(c.score)))
        if all(c.end <= o.start or c.start >= o.end for o in out):
            out.append(c)
    out.sort(key=lambda c: c.score, reverse=True)
    return out[:num_clips], method
