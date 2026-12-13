"""Command line: `python -m clipforge <video-or-url> [options]` or `python -m clipforge serve`."""
from __future__ import annotations

import argparse
import json
import logging
import sys
from pathlib import Path


def main(argv: list[str] | None = None) -> None:
    argv = sys.argv[1:] if argv is None else argv
    from dotenv import load_dotenv

    load_dotenv()
    if argv and argv[0] == "auth":
        return _auth(argv[1:])
    if argv and argv[0] == "publish":
        return _publish(argv[1:])
    if argv and argv[0] == "serve":
        ap = argparse.ArgumentParser(prog="clipforge serve")
        ap.add_argument("--host", default="127.0.0.1")
        ap.add_argument("--port", type=int, default=8000)
        ap.add_argument("--open", action="store_true", help="Open the app in the browser once it's running")
        ap.add_argument("--cloud", action="store_true",
                        help="Cloud mode (Colab): let the paired iPhone in through a public Cloudflare link")
        ap.add_argument("--whisper", default=None, help="Default transcription size for new projects")
        a = ap.parse_args(argv[1:])
        import os

        if a.cloud:
            os.environ["CLIPFORGE_CLOUD"] = "1"
        if a.whisper:
            os.environ["CLIPFORGE_WHISPER"] = a.whisper
        import uvicorn

        if a.open:
            import threading
            import webbrowser

            threading.Timer(2.5, webbrowser.open, [f"http://localhost:{a.port}"]).start()
        print(f"\n  ClipForge is running at http://localhost:{a.port}  (close this window to stop it)\n")
        os.environ["CLIPFORGE_PORT"] = str(a.port)
        uvicorn.run("clipforge.server:app", host=a.host, port=a.port)
        return

    from .pipeline import Options, run

    ap = argparse.ArgumentParser(prog="clipforge", description="Turn a long video into vertical shorts.")
    ap.add_argument("source", help="Video file path or URL (YouTube etc.)")
    ap.add_argument("-o", "--out", default="output", help="Output folder")
    ap.add_argument("-n", "--num-clips", type=int, default=5)
    ap.add_argument("--min", dest="min_len", type=float, default=20, help="Min clip length (s)")
    ap.add_argument("--max", dest="max_len", type=float, default=60, help="Max clip length (s)")
    ap.add_argument("--mode", default="auto", choices=["auto", "face", "center", "fit", "original"],
                    help="Reframing: auto picks face tracking or blurred-background fit")
    ap.add_argument("--no-captions", action="store_true")
    ap.add_argument("--whisper", default="small", help="Whisper size: tiny/base/small/medium/large-v3")
    ap.add_argument("--language", default=None, help="Force spoken language, e.g. en")
    ap.add_argument("--prompt", default="", help="Extra guidance for picking clips")
    ap.add_argument("--heuristic", action="store_true", help="Skip AI; use the built-in scorer")
    ap.add_argument("--engine", default="auto", choices=["auto", "claude", "local", "heuristic"],
                    help="Who picks the clips: Claude (API key), local AI (Ollama), or the built-in scorer")
    from .captions import ASPECTS, PRESETS, make_look

    ap.add_argument("--style", default="bold", choices=list(PRESETS), help="Caption style")
    ap.add_argument("--aspect", default="9:16", choices=list(ASPECTS), help="Shape of the clips")
    ap.add_argument("--hook-title", action="store_true", help="Show the clip's title at the top at first")
    ap.add_argument("--progress-bar", action="store_true", help="Show a progress bar at the bottom")
    a = ap.parse_args(argv)

    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    opts = Options(
        num_clips=a.num_clips, min_len=a.min_len, max_len=a.max_len, mode=a.mode,
        captions=not a.no_captions, whisper_model=a.whisper, language=a.language,
        instructions=a.prompt, engine="heuristic" if a.heuristic else a.engine,
        look=make_look(a.style, aspect=a.aspect, hook_title=a.hook_title, progress_bar=a.progress_bar),
    )
    m = run(a.source, Path(a.out), opts)
    print(f"\n{len(m['clips'])} clips written to {Path(a.out).resolve() / 'clips'} (selection: {m['method']})")
    for c in m["clips"]:
        print(f"  [{c['score']:3d}] {c['duration']:5.1f}s  {c['title']}  -> {c['file']}")



def _auth(argv: list[str]) -> None:
    from . import publish as pub

    ap = argparse.ArgumentParser(prog="clipforge auth")
    ap.add_argument("platform", choices=["youtube", "tiktok", "status"])
    a = ap.parse_args(argv)
    if a.platform == "youtube":
        pub.youtube_auth_cli()
        print("YouTube connected:", pub.youtube_account().get("name"))
    elif a.platform == "tiktok":
        print("TikTok requires a browser redirect. Run `python -m clipforge serve` and click Connect TikTok.")
    else:
        for name, acc in pub.accounts().items():
            print(f"{name:8s} configured={acc['configured']} connected={acc['connected']}")


def _publish(argv: list[str]) -> None:
    from . import publish as pub

    ap = argparse.ArgumentParser(prog="clipforge publish", description="Upload clips to YouTube or TikTok.")
    ap.add_argument("target", help="A clip .mp4, or an output folder containing clips.json")
    ap.add_argument("--to", required=True, choices=["youtube", "tiktok"])
    ap.add_argument("--clip", type=int, action="append", help="Clip number(s) from clips.json (default: all)")
    ap.add_argument("--title", help="Title (default: the generated clip title)")
    ap.add_argument("--description", default="")
    ap.add_argument("--privacy", help="YouTube: private|unlisted|public (default private). "
                                      "TikTok: SELF_ONLY|MUTUAL_FOLLOW_FRIENDS|FOLLOWER_OF_CREATOR|PUBLIC_TO_EVERYONE")
    ap.add_argument("--draft", action="store_true", help="TikTok: send to app inbox instead of posting")
    ap.add_argument("--yes", action="store_true", help="Don't ask for confirmation")
    a = ap.parse_args(argv)

    target = Path(a.target)
    if target.is_dir():
        manifest = json.loads((target / "clips.json").read_text(encoding="utf-8"))
        items = [(i + 1, c, target / c["file"]) for i, c in enumerate(manifest["clips"])]
        if a.clip:
            items = [it for it in items if it[0] in a.clip]
    else:
        items = [(1, {"title": target.stem, "hashtags": []}, target)]
    privacy = a.privacy or ("private" if a.to == "youtube" else "SELF_ONLY")

    for n, clip, path in items:
        req = pub.PostRequest(video=path, title=a.title or clip["title"], description=a.description or clip.get("hook", ""),
                              hashtags=clip.get("hashtags", []), privacy=privacy,
                              tiktok_mode="draft" if a.draft else "direct")
        if not a.yes:
            ok = input(f"Post clip {n} '{req.title}' to {a.to} as {privacy}? [y/N] ").strip().lower()
            if ok != "y":
                continue
        result = pub.publish(a.to, req, progress=lambda m: print("  " + m))
        print(f"  -> {result.get('url') or result.get('note') or result}")


if __name__ == "__main__":
    main()
