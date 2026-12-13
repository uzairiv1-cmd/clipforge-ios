"""Local web app: upload a video or paste a link, watch progress, download clips."""
from __future__ import annotations

import json
import os
from dataclasses import asdict
import re
import shutil
import threading
import time
import traceback
import uuid
from pathlib import Path
from queue import Queue

from dotenv import load_dotenv

load_dotenv()

from fastapi import FastAPI, File, Form, HTTPException, Request, UploadFile  # noqa: E402
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse, Response  # noqa: E402
from fastapi.staticfiles import StaticFiles  # noqa: E402
from pydantic import BaseModel  # noqa: E402

from . import publish as pub  # noqa: E402
from . import pairing, tunnel  # noqa: E402
from .captions import ASPECTS, FONTS, HIGHLIGHTS, POSITIONS, PRESET_NAMES, PRESETS, QUALITIES, Look, make_look  # noqa: E402
from .pipeline import Options, run  # noqa: E402
from .preview import preview_png  # noqa: E402
from .selector import ENGINES, claude_configured, ollama_status  # noqa: E402
from .transcribe import gpu_available  # noqa: E402

DATA = pub.WORKSPACE
JOBS_DIR = DATA / "jobs"
JOBS_DIR.mkdir(parents=True, exist_ok=True)
STATIC = Path(__file__).parent / "static"

app = FastAPI(title="ClipForge")

# What other devices may use. This PC can use everything; a paired iPhone (with the pairing code) can see and
# make projects and fetch their files; the internet, through the temporary TikTok address, only the page
# TikTok sends you back to.
PHONE_PATHS = ("/api/hello", "/api/jobs", "/files/", "/api/looks", "/api/preview")
TUNNEL_HEADERS = ("cf-ray", "cf-connecting-ip", "x-forwarded-for", "x-forwarded-host", "forwarded")
# Cloud mode (the free Google Colab notebook): the iPhone reaches this server through the Cloudflare link,
# so requests from the internet that carry the pairing code get what a paired phone gets on the Wi-Fi.
CLOUD = os.environ.get("CLIPFORGE_CLOUD") == "1"


@app.middleware("http")
async def who_may_use_this(request: Request, call_next):
    path = request.url.path
    if any(h in request.headers for h in TUNNEL_HEADERS):
        if path == "/auth/tiktok/callback":
            return await call_next(request)
        if not CLOUD:
            return JSONResponse({"detail": "Not available from the internet."}, status_code=403)
    else:
        client = request.client.host if request.client else ""
        if client in ("127.0.0.1", "::1", "localhost", "testclient"):
            return await call_next(request)
    auth = request.headers.get("authorization", "")
    given = auth[7:] if auth.lower().startswith("bearer ") else request.query_params.get("token")
    if not pairing.check(given):
        return JSONResponse({"detail": "This code is out of date. Scan the new code in the cloud notebook." if CLOUD else
                                       "This device isn't paired with ClipForge on this PC. "
                                       "Scan the code under Connect iPhone again."}, status_code=401)
    if not path.startswith(PHONE_PATHS):
        return JSONResponse({"detail": "Not available from other devices."}, status_code=403)
    return await call_next(request)

jobs: dict[str, dict] = {}
queue: Queue = Queue()
lock = threading.Lock()


def _save(job: dict) -> None:
    (JOBS_DIR / job["id"] / "job.json").write_text(json.dumps(job, indent=1), encoding="utf-8")


def _load_existing() -> None:
    for jf in JOBS_DIR.glob("*/job.json"):
        job = json.loads(jf.read_text(encoding="utf-8"))
        if job["status"] in ("queued", "running"):
            job["status"], job["error"] = "error", "Server restarted while processing."
        for rec in job.get("publishes", []):
            if rec["status"] in ("queued", "running"):
                rec["status"], rec["message"] = "error", "Server restarted during upload."
        jobs[job["id"]] = job


def _worker() -> None:
    while True:
        job_id, source, opts = queue.get()
        job = jobs[job_id]
        job["status"] = "running"

        def progress(msg: str, frac: float) -> None:
            with lock:
                job["message"], job["progress"] = msg, round(frac, 3)
                job["log"].append(f"{time.strftime('%H:%M:%S')} {msg}")
                job["log"] = job["log"][-200:]

        try:
            manifest = run(source, JOBS_DIR / job_id, opts, progress)
            job.update(status="done", progress=1.0, message="Done", result=manifest)
        except Exception as e:  # noqa: BLE001
            job.update(status="error", error=str(e), trace=traceback.format_exc()[-3000:])
        _save(job)


_load_existing()
threading.Thread(target=_worker, daemon=True).start()


@app.post("/api/jobs")
async def create_job(
    url: str = Form(""),
    file: UploadFile | None = File(None),
    num_clips: int = Form(5),
    min_len: float = Form(20),
    max_len: float = Form(60),
    mode: str = Form("auto"),
    captions: bool = Form(True),
    whisper_model: str = Form(os.environ.get("CLIPFORGE_WHISPER", "small")),
    instructions: str = Form(""),
    engine: str = Form("auto"),
    look: str = Form(""),
):
    if not url and not (file and file.filename):
        raise HTTPException(400, "Provide a video URL or upload a file.")
    if min_len >= max_len:
        raise HTTPException(400, "Min length must be less than max length.")
    job_id = uuid.uuid4().hex[:10]
    jdir = JOBS_DIR / job_id
    jdir.mkdir(parents=True)
    if file and file.filename:
        suffix = Path(file.filename).suffix.lower() or ".mp4"
        if not re.fullmatch(r"\.[a-z0-9]{2,5}", suffix):
            suffix = ".mp4"
        source_path = jdir / f"source{suffix}"
        with source_path.open("wb") as f:
            shutil.copyfileobj(file.file, f, length=8 << 20)
        source, label = str(source_path), file.filename
    else:
        source, label = url.strip(), url.strip()
    opts = Options(num_clips=max(1, min(num_clips, 30)), min_len=min_len, max_len=max_len,
                   mode=mode, captions=captions, whisper_model=whisper_model, instructions=instructions,
                   engine=engine if engine in ENGINES else "auto", look=_parse_look(look))
    job = {"id": job_id, "label": label, "status": "queued", "progress": 0.0, "message": "Queued",
           "created": time.time(), "log": [], "result": None, "error": None}
    jobs[job_id] = job
    _save(job)
    queue.put((job_id, source, opts))
    return job


def _parse_look(text: str) -> Look:
    """The look sent by the web app or the iPhone app: {"preset": "boxed", "highlight": "#FF0000", ...}."""
    try:
        data = json.loads(text) if text else {}
    except ValueError:
        data = {}
    if not isinstance(data, dict):
        data = {}
    try:
        known = set(Look.__dataclass_fields__)
        return make_look(str(data.pop("preset", "bold")), **{k: v for k, v in data.items() if k in known})
    except (TypeError, ValueError):
        return make_look()


@app.get("/api/looks")
def looks():
    """Presets and choices, for the web app's and the iPhone app's style pickers."""
    return {"presets": [{"id": k, "name": PRESET_NAMES[k], "look": asdict(make_look(k))} for k in PRESETS],
            "fonts": list(FONTS), "positions": list(POSITIONS), "aspects": list(ASPECTS),
            "qualities": list(QUALITIES), "highlight_styles": list(HIGHLIGHTS)}


class PreviewBody(BaseModel):
    look: dict = {}
    captions: bool = True


@app.post("/api/preview")
def preview(body: PreviewBody):
    """A still of the chosen look, drawn by the same caption renderer as the clips."""
    look = _parse_look(json.dumps(body.look))
    return Response(preview_png(look, body.captions), media_type="image/png")


@app.get("/api/jobs")
def list_jobs():
    return sorted(
        ({k: j[k] for k in ("id", "label", "status", "progress", "message", "created")} for j in jobs.values()),
        key=lambda j: j["created"], reverse=True,
    )


@app.get("/api/jobs/{job_id}")
def get_job(job_id: str):
    if job_id not in jobs:
        raise HTTPException(404)
    with lock:
        return dict(jobs[job_id])


@app.delete("/api/jobs/{job_id}")
def delete_job(job_id: str):
    job = jobs.get(job_id)
    if not job:
        raise HTTPException(404)
    if job["status"] in ("queued", "running"):
        raise HTTPException(409, "Job is still processing.")
    shutil.rmtree(JOBS_DIR / job_id, ignore_errors=True)
    del jobs[job_id]
    return {"ok": True}


@app.get("/files/{job_id}/{path:path}")
def job_file(job_id: str, path: str):
    base = (JOBS_DIR / job_id).resolve()
    target = (base / path).resolve()
    if base not in target.parents or not target.is_file():
        raise HTTPException(404)
    return FileResponse(target)


# ------------------------------------------------------------ publishing ---

publish_queue: Queue = Queue()


class PublishBody(BaseModel):
    platform: str
    title: str
    description: str = ""
    hashtags: list[str] = []
    privacy: str
    tiktok_mode: str = "direct"
    disable_comment: bool = False
    disable_duet: bool = False
    disable_stitch: bool = False
    is_aigc: bool = False
    consent: bool = False


def _publish_worker() -> None:
    while True:
        job_id, record, req = publish_queue.get()
        job = jobs[job_id]

        def progress(msg: str) -> None:
            with lock:
                record["message"] = msg

        record["status"] = "running"
        try:
            result = pub.publish(record["platform"], req, progress)
            record.update(status="done", message=result.get("note") or "Published", result=result,
                          url=result.get("url"))
        except Exception as e:  # noqa: BLE001
            record.update(status="error", message=str(e))
        _save(job)


threading.Thread(target=_publish_worker, daemon=True).start()


@app.get("/api/ai-status")
def ai_status():
    return {"claude": claude_configured(), "local": ollama_status(), "gpu": gpu_available()}


@app.get("/api/hello")
def hello():
    return {"app": "ClipForge", "name": "Cloud" if CLOUD else pairing.computer_name(), "api": 1, "cloud": CLOUD}


@app.get("/api/cloud")
def cloud_link():
    """For the Colab notebook (on the same machine): starts the public link and gives the QR code for the iPhone."""
    if not CLOUD:
        raise HTTPException(404, "Not in cloud mode.")
    tunnel.start(_port())
    st = tunnel.state()
    return st | (pairing.cloud_link(st["url"]) if st["status"] == "ready" and st["url"] else {})


@app.get("/api/pair")
def pair_info():
    return pairing.pair_link(_port())


@app.post("/api/pair/reset")
def pair_reset():
    pairing.reset()
    return pairing.pair_link(_port())


@app.get("/api/accounts")
def get_accounts():
    return pub.accounts() | {"public_url": pub.public_url()}


@app.get("/api/accounts/tiktok/creator")
def tiktok_creator():
    try:
        return pub.tiktok_creator_info()
    except pub.PublishError as e:
        raise HTTPException(400, str(e)) from e


def _port() -> int:
    return int(os.environ.get("CLIPFORGE_PORT", "8000"))


def _home(query: str) -> str:
    """After TikTok sign-in the browser is on the temporary secure address: send it back to the usual one."""
    return f"http://localhost:{_port()}/?{query}"


class TikTokKeys(BaseModel):
    client_key: str = ""
    client_secret: str = ""


@app.get("/api/tiktok/setup")
def tiktok_setup_state(start: bool = False):
    if start:
        tunnel.start(_port())
    t = tunnel.state()
    return {"tunnel": t, "redirect_uri": f"{t['url']}/auth/tiktok/callback" if t["url"] else None,
            "configured": pub.tiktok_configured(), "key_hint": pub.accounts()["tiktok"]["key_hint"]}


@app.post("/api/tiktok/setup")
def tiktok_setup_save(body: TikTokKeys):
    if not body.client_key.strip() and not pub.tiktok_configured():
        raise HTTPException(400, "Paste the Client key and Client secret from TikTok.")
    if bool(body.client_key.strip()) != bool(body.client_secret.strip()):
        raise HTTPException(400, "Paste both the Client key and the Client secret.")
    pub.save_tiktok_keys(body.client_key, body.client_secret)
    return {"ok": True}


@app.get("/auth/{platform}/start")
def auth_start(platform: str):
    if platform == "tiktok" and not tunnel.wait(5):
        return RedirectResponse("/?auth_error=tiktok:The secure address isn't ready yet. Click Connect again.")
    try:
        url = pub.youtube_auth_url() if platform == "youtube" else pub.tiktok_auth_url() if platform == "tiktok" else None
    except pub.PublishError as e:
        raise HTTPException(400, str(e)) from e
    if not url:
        raise HTTPException(404)
    return RedirectResponse(url)


@app.get("/auth/{platform}/callback")
def auth_callback(platform: str, request: Request, state: str = "", code: str = "", error: str = "",
                  error_description: str = ""):
    home = (lambda q: _home(q)) if platform == "tiktok" else (lambda q: f"/?{q}")
    if error:
        return RedirectResponse(home(f"auth_error={platform}:{error_description or error}"))
    try:
        if platform == "youtube":
            # Rebuild the URL on the public base so it matches the registered redirect URI.
            pub.youtube_finish_auth(f"{pub.redirect_uri('youtube')}?{request.url.query}", state)
        elif platform == "tiktok":
            pub.tiktok_finish_auth(code, state)
            threading.Timer(5, tunnel.stop).start()   # not needed any more
        else:
            raise HTTPException(404)
    except pub.PublishError as e:
        return RedirectResponse(home(f"auth_error={platform}:{e}"))
    except Exception as e:  # noqa: BLE001
        return RedirectResponse(home(f"auth_error={platform}:{type(e).__name__}: {e}"))
    return RedirectResponse(home(f"connected={platform}"))


@app.post("/auth/{platform}/disconnect")
def auth_disconnect(platform: str):
    if platform not in ("youtube", "tiktok"):
        raise HTTPException(404)
    pub.disconnect(platform)
    return {"ok": True}


@app.post("/api/jobs/{job_id}/clips/{index}/publish")
def publish_clip(job_id: str, index: int, body: PublishBody):
    job = jobs.get(job_id)
    if not job or not job.get("result"):
        raise HTTPException(404, "Project not found or not finished.")
    clips = job["result"]["clips"]
    if not 0 <= index < len(clips):
        raise HTTPException(404, "Clip not found.")
    if body.platform not in ("youtube", "tiktok"):
        raise HTTPException(400, "Unknown platform.")
    if body.platform == "tiktok" and body.tiktok_mode == "direct" and not body.consent:
        raise HTTPException(400, "Agree to TikTok's Music Usage Confirmation to post.")
    clip = clips[index]
    req = pub.PostRequest(
        video=JOBS_DIR / job_id / clip["file"], title=body.title, description=body.description,
        hashtags=body.hashtags, privacy=body.privacy, tiktok_mode=body.tiktok_mode,
        disable_comment=body.disable_comment, disable_duet=body.disable_duet,
        disable_stitch=body.disable_stitch, is_aigc=body.is_aigc,
    )
    record = {"id": uuid.uuid4().hex[:8], "clip": index, "platform": body.platform, "status": "queued",
              "message": "Queued", "created": time.time(), "url": None, "result": None}
    with lock:
        job.setdefault("publishes", []).append(record)
    _save(job)
    publish_queue.put((job_id, record, req))
    return record


app.mount("/", StaticFiles(directory=STATIC, html=True), name="static")
