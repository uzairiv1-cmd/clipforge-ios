"""Writes the two Google Colab notebooks: python make_notebooks.py"""
import json
from pathlib import Path

HERE = Path(__file__).parent
md = lambda s: {"cell_type": "markdown", "metadata": {}, "source": s.strip("\n").splitlines(True)}
code = lambda s, title=None: {"cell_type": "code", "metadata": ({"cellView": "form"} if title else {}), "execution_count": None, "outputs": [], "source": s.strip("\n").splitlines(True)}

cells = [
md("""
# ClipForge in the cloud (free)

This notebook makes clips on Google's free graphics card, so your PC doesn't need to be on.

1. Menu **Runtime → Change runtime type → T4 GPU → Save**.
2. Press **Runtime → Run all** (or the ▶ button on each step, top to bottom).
3. The finished clips show up at the bottom, ready to download or save to your Google Drive.

The free graphics card is shared, so Google limits it to a few hours a day. If you get "no GPU available", it still works on the processor, just slower.
"""),
md("## 1. Set up (about 2 minutes)"),
code(r'''
#@title Install ClipForge { display-mode: "form" }
import os, subprocess, sys
os.chdir("/content")
if not os.path.isdir("clipforge-ios"):
    subprocess.run(["git", "clone", "-q", "--depth", "1", "https://github.com/uzairiv1-cmd/clipforge-ios"], check=True)
else:
    subprocess.run(["git", "-C", "clipforge-ios", "pull", "-q"], check=False)
os.chdir("/content/clipforge-ios/desktop")
subprocess.run([sys.executable, "-m", "pip", "install", "-q", "-r", "requirements.txt"], check=True)
subprocess.run([sys.executable, "-m", "pip", "install", "-q", "-U", "yt-dlp[default]"], check=False)
# Fonts for the caption styles (Arial Black, Impact, Comic Sans...)
subprocess.run("echo ttf-mscorefonts-installer msttcorefonts/accepted-mscorefonts-eula select true | debconf-set-selections"
               " && apt-get -qq install -y ttf-mscorefonts-installer fonts-dejavu > /dev/null 2>&1 && fc-cache -f > /dev/null",
               shell=True)
gpu = subprocess.run(["nvidia-smi", "--query-gpu=name", "--format=csv,noheader"], capture_output=True, text=True).stdout.strip()
print("✓ ClipForge is ready.", f"Graphics card: {gpu}" if gpu else "No graphics card: it will use the processor (slower). Runtime → Change runtime type → T4 GPU.")
'''),
code(r'''
#@title Free AI to pick the best moments (optional, about 3 minutes) { display-mode: "form" }
#@markdown Without this, a built-in scorer picks the clips and makes simple titles.
#@markdown With it, a free AI model running on this graphics card picks the moments and writes titles and hashtags.
use_free_ai = True #@param {type:"boolean"}
import os, subprocess, time, requests
if use_free_ai:
    if subprocess.run("command -v ollama", shell=True, capture_output=True).returncode:
        subprocess.run("curl -fsSL https://ollama.com/install.sh | sh > /dev/null 2>&1", shell=True)
    subprocess.Popen(["ollama", "serve"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(30):
        try:
            requests.get("http://127.0.0.1:11434/api/tags", timeout=2); break
        except Exception:
            time.sleep(1)
    model = os.environ.get("CLIPFORGE_LOCAL_MODEL", "qwen3:8b")
    print("Downloading the AI model (about 5 GB)…")
    subprocess.run(["ollama", "pull", model], stdout=subprocess.DEVNULL)
    print("✓ Free AI is ready.")
else:
    print("Skipped: the built-in scorer will pick the clips.")
'''),
] + [
md("## 2. Choose the video and the look"),
code(r'''
#@title Video { display-mode: "form" }
#@markdown Paste a YouTube (or other) link. Leave it empty to upload a video file from your computer instead.
link = "" #@param {type:"string"}
#@markdown Or the path of a video in your Google Drive, e.g. `/content/drive/MyDrive/podcast.mp4` (it asks to connect Drive).
drive_video = "" #@param {type:"string"}
import os
source = link.strip()
if drive_video.strip():
    from google.colab import drive
    drive.mount("/content/drive")
    source = drive_video.strip()
elif not source:
    from google.colab import files
    print("Pick the video file:")
    up = files.upload()
    source = os.path.abspath(next(iter(up)))
print("Video:", source)
'''),
code(r'''
#@title Clips { display-mode: "form" }
number_of_clips = 5 #@param {type:"slider", min:1, max:15}
shortest_seconds = 20 #@param {type:"integer"}
longest_seconds = 60 #@param {type:"integer"}
focus = "" #@param {type:"string"}
#@markdown ↑ Optional: what to look for, e.g. "funny moments", "money advice".
framing = "auto" #@param ["auto", "face", "center", "fit", "original"]
transcription = "small" #@param ["base", "small", "medium", "large-v3"]
#@markdown `medium` or `large-v3` give the best subtitles and are fast on the graphics card.
language = "" #@param {type:"string"}
#@markdown ↑ Optional, e.g. `en`, `it`, `de`. Empty = detect it.
'''),
code(r'''
#@title Style and format { display-mode: "form" }
caption_style = "bold" #@param ["bold", "boxed", "neon", "fire", "clean", "minimal", "comic"]
captions = True #@param {type:"boolean"}
text_colour = "" #@param {type:"string"}
highlight_colour = "" #@param {type:"string"}
#@markdown ↑ Colours as hex, e.g. `#FFFFFF`, `#00FF66`. Empty = the style's own.
highlight = "style's own" #@param ["style's own", "color", "box", "none"]
position = "style's own" #@param ["style's own", "top", "upper", "middle", "lower", "bottom"]
words_at_once = 0 #@param {type:"slider", min:0, max:6}
#@markdown ↑ 0 = the style's own.
uppercase = True #@param {type:"boolean"}
hook_title = False #@param {type:"boolean"}
progress_bar = False #@param {type:"boolean"}
shape = "9:16" #@param ["9:16", "4:5", "1:1", "16:9"]
resolution = 1080 #@param [720, 1080]
quality = "balanced" #@param ["fast", "balanced", "best"]
seconds_before = 0.0 #@param {type:"number"}
seconds_after = 0.0 #@param {type:"number"}
'''),
md("## 3. Make the clips"),
code(r'''
#@title Make clips { display-mode: "form" }
import json, logging, os, shutil, sys, time
os.chdir("/content/clipforge-ios/desktop")
sys.path.insert(0, os.getcwd())
logging.basicConfig(level=logging.INFO, format="%(message)s", force=True)
from clipforge.captions import make_look
from clipforge.pipeline import Options, run

changes = dict(aspect=shape, resolution=int(resolution), quality=quality, hook_title=hook_title,
               progress_bar=progress_bar, uppercase=uppercase, pad_before=seconds_before, pad_after=seconds_after)
if text_colour.strip(): changes["color"] = text_colour.strip()
if highlight_colour.strip(): changes["highlight"] = highlight_colour.strip()
if highlight != "style's own": changes["highlight_style"] = highlight
if position != "style's own": changes["position"] = position
if words_at_once: changes["max_words"] = int(words_at_once)
look = make_look(caption_style, **changes)

out = f"/content/clips/{time.strftime('%Y%m%d-%H%M%S')}"
opts = Options(num_clips=int(number_of_clips), min_len=float(shortest_seconds), max_len=float(longest_seconds),
               mode=framing, captions=captions, whisper_model=transcription, language=language.strip() or None,
               instructions=focus, look=look)
last = [0.0]
def progress(msg, frac):
    if frac - last[0] >= 0.05 or frac >= 1:
        last[0] = frac
        print(f"{int(frac * 100):3d}%  {msg}")
try:
    result = run(source, __import__("pathlib").Path(out), opts, progress)
except Exception as e:
    msg = str(e)
    if "Sign in to confirm" in msg or "bot" in msg.lower():
        print("✗ YouTube blocked the download from Google's servers. Download the video on your PC "
              "and upload it instead (leave the link empty in step 2), or put it in Google Drive.")
    raise
print(f"\n✓ {len(result['clips'])} clips made.")
'''),
md("## 4. Watch and download"),
code(r'''
#@title Show the clips { display-mode: "form" }
import base64, html, json, pathlib
from IPython.display import HTML, display
manifest = json.loads(pathlib.Path(out, "clips.json").read_text(encoding="utf-8"))
for c in manifest["clips"]:
    p = pathlib.Path(out, c["file"])
    if p.stat().st_size > 60_000_000:
        display(HTML(f"<p><b>{html.escape(c['title'])}</b> (too big to preview here, see the download below)</p>")); continue
    data = base64.b64encode(p.read_bytes()).decode()
    tags = " ".join("#" + h for h in c.get("hashtags", []))
    display(HTML(f"""<div style="display:inline-block;width:240px;margin:8px;vertical-align:top;font-family:sans-serif">
      <video src="data:video/mp4;base64,{data}" controls style="width:240px;border-radius:8px"></video>
      <div><b>{html.escape(c['title'])}</b></div><div style="color:#888">{html.escape(tags)}</div></div>"""))
'''),
code(r'''
#@title Download all clips (zip) { display-mode: "form" }
import shutil
from google.colab import files
zip_path = shutil.make_archive(out, "zip", out)
files.download(zip_path)
'''),
code(r'''
#@title Or save them to Google Drive { display-mode: "form" }
import shutil
from google.colab import drive
drive.mount("/content/drive")
dest = "/content/drive/MyDrive/ClipForge/" + out.rsplit("/", 1)[-1]
shutil.copytree(out, dest)
print("✓ Saved to Google Drive → ClipForge →", out.rsplit("/", 1)[-1])
'''),
]
nb = {"nbformat": 4, "nbformat_minor": 0,
      "metadata": {"colab": {"provenance": [], "name": "ClipForge (free cloud)"}, "accelerator": "GPU",
                   "kernelspec": {"name": "python3", "display_name": "Python 3"}},
      "cells": cells}



def save(name: str, title: str, cell_list: list) -> None:
    meta = dict(nb["metadata"], colab={"provenance": [], "name": title})
    book = dict(nb, cells=cell_list, metadata=meta)
    (HERE / name).write_text(json.dumps(book, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


save("ClipForge_Colab.ipynb", "ClipForge (free cloud)", cells)

setup = cells[1:4]   # "Set up", install, free AI
iphone = [
md("""
# ClipForge cloud for the iPhone app (free)

This runs ClipForge on Google's free graphics card and connects it to the ClipForge app on your iPhone. You then paste links (or pick videos) in the app's **Cloud** tab, and the clips come back to the app.

1. Menu **Runtime → Change runtime type → T4 GPU → Save**.
2. Press **Runtime → Run all**.
3. At the bottom a QR code appears. Scan it with the iPhone camera (or, if this page is open on the iPhone, tap **Open in ClipForge**).
4. **Keep this page open** while you use the app. When you close it, or after a few hours, Google stops it, and next time you get a new code.
"""),
] + setup + [
md("## 2. Connect your iPhone"),
code(r'''
#@title Start ClipForge and show the code for the iPhone { display-mode: "form" }
#@markdown Subtitle quality for projects from the iPhone (`medium` is a good balance on the graphics card).
transcription = "medium" #@param ["small", "medium", "large-v3"]
import os, subprocess, sys, time, requests
from IPython.display import HTML, display, clear_output
os.chdir("/content/clipforge-ios/desktop")
if "server" not in globals() or server.poll() is not None:
    log = open("/content/clipforge-server.log", "w")
    server = subprocess.Popen([sys.executable, "-m", "clipforge", "serve", "--host", "127.0.0.1", "--port", "8000",
                               "--cloud", "--whisper", transcription], stdout=log, stderr=subprocess.STDOUT)
print("Starting ClipForge and its public link (about 30 seconds)…")
info, end = {}, time.time() + 180
while time.time() < end:
    try:
        info = requests.get("http://127.0.0.1:8000/api/cloud", timeout=5).json()
        if info.get("qr") or info.get("status") == "failed":
            break
    except (requests.RequestException, ValueError):
        pass
    if server.poll() is not None:
        print(open("/content/clipforge-server.log").read()[-2000:])
        raise SystemExit("✗ ClipForge stopped. The messages above say why.")
    time.sleep(2)
if not info.get("qr"):
    raise SystemExit(f"✗ The public link didn't start: {info.get('error') or 'no answer'}. Run this step again.")
clear_output()
display(HTML(f"""
<div style="font-family:sans-serif;display:flex;gap:24px;align-items:center;flex-wrap:wrap">
  <div style="background:#fff;padding:10px;border-radius:12px;width:240px">{info["qr"]}</div>
  <div style="max-width:420px">
    <h3 style="margin:0 0 8px">✓ ClipForge is running in the cloud</h3>
    <p>Scan the code with the iPhone <b>Camera</b> and tap <b>Open in ClipForge</b>.</p>
    <p>On this iPhone? <a href="{info["url"]}" style="display:inline-block;background:#FFD23F;color:#000;padding:8px 14px;
       border-radius:10px;text-decoration:none;font-weight:bold">Open in ClipForge</a></p>
    <p style="color:#888">Or type it in the app: address <code>{info["host"]}</code>, code <code>{info["token"]}</code></p>
    <p><b>Keep this page open</b> while you use the app.</p>
  </div>
</div>"""))
'''),
code(r'''
#@title What the cloud is doing (keep this running) { display-mode: "form" }
import time, requests
from IPython.display import clear_output
seen = None
try:
    while server.poll() is None:
        try:
            jobs = requests.get("http://127.0.0.1:8000/api/jobs", timeout=5).json()
        except (requests.RequestException, ValueError):
            jobs = []
        text = "\n".join(f"{j['status']:8} {int(j['progress'] * 100):3d}%  {j['label'][:60]}  {j.get('message') or ''}"
                         for j in jobs[:10])
        if text != seen:
            clear_output(wait=True)
            print(time.strftime("%H:%M"), "projects from the iPhone:")
            print(text or "  none yet: paste a link in the app's Cloud tab")
            seen = text
        time.sleep(5)
    print("✗ ClipForge stopped. Run step 2 again.")
except KeyboardInterrupt:
    print("Stopped watching. ClipForge keeps running until you close this page.")
'''),
]
save("ClipForge_Cloud_iPhone.ipynb", "ClipForge cloud for iPhone (free)", iphone)
