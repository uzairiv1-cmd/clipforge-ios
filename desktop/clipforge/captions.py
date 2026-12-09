"""Animated word-by-word captions as an ASS subtitle file (burned in by libass)."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path


@dataclass
class CaptionStyle:
    font: str = "Arial Black"
    size: int = 88
    primary: str = "&H00FFFFFF"     # white (ASS colours are &HAABBGGRR)
    highlight: str = "&H0000E5FF"   # warm yellow
    outline: str = "&H00000000"
    outline_width: int = 6
    shadow: int = 2
    margin_v: int = 520             # distance from bottom on a 1920px-tall frame
    max_words: int = 3
    uppercase: bool = True


def _ts(t: float) -> str:
    t = max(0.0, t)
    h, rem = divmod(t, 3600)
    m, s = divmod(rem, 60)
    cs = int(round((s - int(s)) * 100))
    if cs == 100:
        s, cs = s + 1, 0
    return f"{int(h)}:{int(m):02d}:{int(s):02d}.{cs:02d}"


def _clean(text: str) -> str:
    return text.replace("\\", "").replace("{", "(").replace("}", ")").replace("\n", " ")


def _group(words: list[dict], max_words: int) -> list[list[dict]]:
    groups, cur = [], []
    for w in words:
        gap = w["start"] - cur[-1]["end"] if cur else 0
        if cur and (len(cur) >= max_words or gap > 0.6 or cur[-1]["word"][-1:] in ".?!,"):
            groups.append(cur)
            cur = []
        cur.append(w)
    if cur:
        groups.append(cur)
    return groups


def build_ass(words: list[dict], clip_start: float, clip_end: float, out: Path,
              width: int = 1080, height: int = 1920, style: CaptionStyle | None = None) -> Path:
    """`words` use source-video timestamps; output is relative to the clip."""
    st = style or CaptionStyle()
    scale = height / 1920
    header = f"""[Script Info]
ScriptType: v4.00+
PlayResX: {width}
PlayResY: {height}
WrapStyle: 0
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Cap,{st.font},{int(st.size * scale)},{st.primary},{st.primary},{st.outline},&H80000000,-1,0,0,0,100,100,0,0,1,{st.outline_width * scale:.1f},{st.shadow},2,60,60,{int(st.margin_v * scale)},1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    lines = []
    rel = [
        {"start": max(0.0, w["start"] - clip_start), "end": min(clip_end, w["end"]) - clip_start,
         "word": _clean(w["word"].upper() if st.uppercase else w["word"])}
        for w in words if w["end"] > clip_start and w["start"] < clip_end
    ]
    groups = _group(rel, st.max_words)
    for gi, group in enumerate(groups):
        # A group's last word lingers briefly, but never into the next group: two caption lines on
        # screen at once would be drawn on top of each other.
        next_start = groups[gi + 1][0]["start"] if gi + 1 < len(groups) else float("inf")
        for i, w in enumerate(group):
            start = w["start"]
            end = group[i + 1]["start"] if i + 1 < len(group) else min(w["end"] + 0.15, next_start)
            if end <= start:
                continue
            parts = []
            for j, other in enumerate(group):
                if j == i:
                    # Active word: highlight colour + quick pop.
                    parts.append(
                        f"{{\\c{st.highlight}\\fscx112\\fscy112\\t(0,90,\\fscx100\\fscy100)}}"
                        f"{other['word']}{{\\c{st.primary}\\fscx100\\fscy100}}"
                    )
                else:
                    parts.append(other["word"])
            lines.append(f"Dialogue: 0,{_ts(start)},{_ts(end)},Cap,,0,0,0,,{' '.join(parts)}")
    out.write_text(header + "\n".join(lines) + "\n", encoding="utf-8")
    return out
