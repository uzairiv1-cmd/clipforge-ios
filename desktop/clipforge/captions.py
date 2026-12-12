"""Animated word-by-word captions, the hook title and the progress bar, as one ASS subtitle file
(burned in by libass).

`Look` holds every visual choice for a clip: caption style, extras and the output shape. It can be built
from a preset name plus any changes (what the web app and the iPhone app send)."""
from __future__ import annotations

import re
from dataclasses import asdict, dataclass, fields, replace
from pathlib import Path

FONTS = ("Arial Black", "Impact", "Arial", "Verdana", "Trebuchet MS", "Segoe UI Black", "Georgia",
         "Comic Sans MS", "Courier New")
POSITIONS = {"top": 0.22, "upper": 0.36, "middle": 0.5, "lower": 0.66, "bottom": 0.78}
HIGHLIGHTS = ("color", "box", "none")
ASPECTS = {"9:16": (9, 16), "4:5": (4, 5), "1:1": (1, 1), "16:9": (16, 9)}
QUALITIES = {"fast": ("veryfast", 23), "balanced": ("medium", 20), "best": ("slow", 18)}


@dataclass
class Look:
    # Captions
    font: str = "Arial Black"
    size: int = 88                  # on a 1080-wide frame; scaled for other sizes
    color: str = "#FFFFFF"          # the words
    highlight: str = "#FFE500"      # the word being spoken
    highlight_style: str = "color"  # color | box (a box behind the word) | none
    outline: str = "#000000"
    outline_width: int = 6
    shadow: bool = True
    position: str = "lower"         # top | upper | middle | lower | bottom
    max_words: int = 3              # words on screen at once
    uppercase: bool = True
    pop: bool = True                # the spoken word briefly grows
    # Extras
    hook_title: bool = False        # the clip's title at the top for the first seconds
    hook_seconds: float = 3.0
    progress_bar: bool = False
    bar_color: str = "#FFE500"
    # Output
    aspect: str = "9:16"
    resolution: int = 1080          # the short side: 720 or 1080
    quality: str = "balanced"       # fast | balanced | best
    pad_before: float = 0.0         # extra seconds kept before and after each moment
    pad_after: float = 0.0

    def size_px(self) -> tuple[int, int]:
        aw, ah = ASPECTS.get(self.aspect, (9, 16))
        short = 720 if self.resolution <= 720 else 1080
        if aw <= ah:
            w, h = short, short * ah / aw
        else:
            w, h = short * aw / ah, short
        return int(w) // 2 * 2, int(h) // 2 * 2

    def cleaned(self) -> "Look":
        """Keeps every value in a safe range (values can come from other devices)."""
        d = asdict(self)
        for k in ("color", "highlight", "outline", "bar_color"):
            if not re.fullmatch(r"#[0-9A-Fa-f]{6}", str(d[k])):
                d[k] = getattr(Look, k)
        d["font"] = d["font"] if d["font"] in FONTS else Look.font
        d["highlight_style"] = d["highlight_style"] if d["highlight_style"] in HIGHLIGHTS else "color"
        d["position"] = d["position"] if d["position"] in POSITIONS else "lower"
        d["aspect"] = d["aspect"] if d["aspect"] in ASPECTS else "9:16"
        d["quality"] = d["quality"] if d["quality"] in QUALITIES else "balanced"
        def num(k, lo, hi, kind=float):
            try:
                v = kind(float(d[k]))
            except (TypeError, ValueError):
                v = getattr(Look, k)
            return max(lo, min(hi, v))

        d["resolution"] = 720 if num("resolution", 0, 10000, int) <= 720 else 1080
        d["size"] = num("size", 40, 160, int)
        d["outline_width"] = num("outline_width", 0, 16, int)
        d["max_words"] = num("max_words", 1, 8, int)
        d["hook_seconds"] = num("hook_seconds", 1.0, 10.0)
        d["pad_before"] = num("pad_before", 0.0, 5.0)
        d["pad_after"] = num("pad_after", 0.0, 5.0)
        for k in ("shadow", "uppercase", "pop", "hook_title", "progress_bar"):
            d[k] = d[k] if isinstance(d[k], bool) else str(d[k]).lower() in ("1", "true", "yes", "on")
        return Look(**d)


PRESETS: dict[str, dict] = {
    "bold": {},
    "boxed": {"highlight_style": "box", "highlight": "#FFE500", "outline_width": 0, "pop": False},
    "neon": {"font": "Impact", "size": 96, "highlight": "#39FF14", "outline_width": 5, "max_words": 2},
    "fire": {"font": "Impact", "size": 100, "highlight": "#FF3B30", "max_words": 1, "position": "middle"},
    "clean": {"font": "Arial", "size": 76, "highlight": "#7FD1FF", "outline_width": 3, "uppercase": False,
              "pop": False, "max_words": 4},
    "minimal": {"font": "Arial", "size": 64, "highlight_style": "none", "outline_width": 0, "shadow": True,
                "uppercase": False, "pop": False, "max_words": 6, "position": "bottom"},
    "comic": {"font": "Comic Sans MS", "size": 84, "highlight": "#FF5CF4", "outline_width": 7},
}
PRESET_NAMES = {"bold": "Bold yellow", "boxed": "Boxed word", "neon": "Neon green", "fire": "One word, red",
                "clean": "Clean blue", "minimal": "Minimal", "comic": "Comic pink"}


def make_look(preset: str = "bold", **changes) -> Look:
    base = replace(Look(), **PRESETS.get(str(preset), {}))
    known = {f.name for f in fields(Look)}
    return replace(base, **{k: v for k, v in changes.items() if k in known}).cleaned()


# Backwards compatible name.
CaptionStyle = Look


def _ass_color(hex_color: str, alpha: int = 0) -> str:
    r, g, b = hex_color[1:3], hex_color[3:5], hex_color[5:7]
    return f"&H{alpha:02X}{b}{g}{r}".upper()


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
              width: int = 1080, height: int = 1920, style: Look | None = None,
              captions: bool = True, title: str = "") -> Path:
    """`words` use source-video timestamps; output is relative to the clip."""
    st = (style or Look()).cleaned()
    scale = width / 1080
    size = int(st.size * scale)
    box = st.highlight_style == "box"
    margin_v = int(height * (1 - POSITIONS[st.position]))
    text, hl, ol = _ass_color(st.color), _ass_color(st.highlight), _ass_color(st.outline)
    shadow = 2 if st.shadow else 0
    # Boxed style: every word sits on a see-through dark box, the spoken word on a solid coloured one.
    border_style, outline_width = (3, 12) if box else (1, st.outline_width)
    back = _ass_color("#000000", 0x80)
    title_size = int(64 * scale)
    header = f"""[Script Info]
ScriptType: v4.00+
PlayResX: {width}
PlayResY: {height}
WrapStyle: 0
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Cap,{st.font},{size},{text},{text},{ol if not box else _ass_color(st.outline, 0x60)},{back},-1,0,0,0,100,100,0,0,{border_style},{outline_width * scale:.1f},{0 if box else shadow},2,{int(60 * scale)},{int(60 * scale)},{margin_v},1
Style: Title,{st.font},{title_size},{_ass_color("#000000")},{_ass_color("#000000")},{_ass_color("#FFFFFF")},{back},-1,0,0,0,100,100,0,0,3,{18 * scale:.1f},0,8,{int(70 * scale)},{int(70 * scale)},{int(height * 0.07)},1
Style: Bar,Arial,10,{_ass_color(st.bar_color)},{_ass_color(st.bar_color)},{_ass_color("#000000")},{back},0,0,0,0,100,100,0,0,1,0,0,7,0,0,0,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    lines = []
    dur = clip_end - clip_start
    if captions:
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
                    if j != i or st.highlight_style == "none":
                        parts.append(other["word"])
                        continue
                    pop = "\\fscx112\\fscy112\\t(0,90,\\fscx100\\fscy100)" if st.pop else ""
                    if box:
                        on = f"{{\\c{_ass_color(_ink_for(st.highlight))}\\3c{hl}\\3a&H00&{pop}}}"
                        off = f"{{\\c{text}\\3c{_ass_color(st.outline)}\\3a&H60&\\fscx100\\fscy100}}"
                    else:
                        on = f"{{\\c{hl}{pop}}}"
                        off = f"{{\\c{text}\\fscx100\\fscy100}}"
                    parts.append(f"{on}{other['word']}{off}")
                lines.append(f"Dialogue: 0,{_ts(start)},{_ts(end)},Cap,,0,0,0,,{' '.join(parts)}")
    if st.hook_title and title.strip():
        lines.append(f"Dialogue: 1,{_ts(0)},{_ts(min(st.hook_seconds, dur))},Title,,0,0,0,,"
                     f"{{\\fad(150,250)}}{_clean(title.strip())}")
    if st.progress_bar and dur > 0:
        bar_h = max(6, int(14 * scale))
        lines.append(
            f"Dialogue: 2,{_ts(0)},{_ts(dur)},Bar,,0,0,0,,"
            f"{{\\an7\\pos(0,{height - bar_h})\\p1\\fscx0\\t(0,{int(dur * 1000)},\\fscx100)}}"
            f"m 0 0 l {width} 0 {width} {bar_h} 0 {bar_h}{{\\p0}}")
    out.write_text(header + "\n".join(lines) + "\n", encoding="utf-8")
    return out


def _ink_for(hex_color: str) -> str:
    """Black or white text, whichever reads better on the given colour."""
    r, g, b = (int(hex_color[i:i + 2], 16) for i in (1, 3, 5))
    return "#000000" if 0.299 * r + 0.587 * g + 0.114 * b > 150 else "#FFFFFF"
