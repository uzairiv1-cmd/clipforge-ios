"""Makes a finished project in the workspace from a clip file, so the web app and the iPhone app can be
tried without transcribing anything. Usage: python tests/seed_demo_job.py <clip.mp4> [<clip.srt>]"""
import json
import shutil
import sys
import time
from pathlib import Path

clip = Path(sys.argv[1])
srt = Path(sys.argv[2]) if len(sys.argv) > 2 else None
job = Path("workspace/jobs/demo000001")
(job / "clips").mkdir(parents=True, exist_ok=True)
shutil.copy(clip, job / "clips/01-demo.mp4")
import cv2  # noqa: E402  (installed with ClipForge; ffmpeg may not be)

cap = cv2.VideoCapture(str(clip))
cap.set(cv2.CAP_PROP_POS_MSEC, 1000)
ok, frame = cap.read()
if ok:
    h, w = frame.shape[:2]
    cv2.imwrite(str(job / "clips/01-demo.jpg"), cv2.resize(frame, (540, int(h * 540 / w))))
entry = {"start": 0.0, "end": 28.1, "duration": 28.1, "score": 93,
         "title": "Why do most startups fail in their first year?", "hook": "Why do most startups fail?",
         "reason": "Demo project", "hashtags": ["#startup", "#founder"],
         "file": "clips/01-demo.mp4", "thumbnail": "clips/01-demo.jpg"}
if srt:
    shutil.copy(srt, job / "clips/01-demo.srt")
    entry["subtitles"] = "clips/01-demo.srt"
manifest = {"source": "demo", "duration": 65.6, "clips": [entry], "selection": "heuristic"}
(job / "clips.json").write_text(json.dumps(manifest, indent=1), encoding="utf-8")
(job / "job.json").write_text(json.dumps({
    "id": "demo000001", "label": "Startup talk (demo)", "status": "done", "progress": 1.0, "message": "Done",
    "created": time.time(), "log": [], "result": manifest, "error": None}, indent=1), encoding="utf-8")
print("seeded", job)
