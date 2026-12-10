"""Publish finished clips to YouTube (Shorts) and TikTok.

Credentials (set as environment variables or in a `.env` file):
  CLIPFORGE_PUBLIC_URL     Base URL the web app is reached at (default http://localhost:8000).
                           OAuth redirect URIs are <base>/auth/youtube/callback and <base>/auth/tiktok/callback.
  YOUTUBE_CLIENT_SECRETS   Path to the OAuth client JSON from Google Cloud (default workspace/youtube_client_secret.json)
  TIKTOK_CLIENT_KEY        From your app at developers.tiktok.com
  TIKTOK_CLIENT_SECRET

Access tokens are stored in workspace/tokens/ (readable only by you).
"""
from __future__ import annotations

import json
import os
import secrets
import time
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import urlencode

import requests

WORKSPACE = Path(os.environ.get("CLIPFORGE_WORKSPACE", "workspace")).resolve()
TOKENS = WORKSPACE / "tokens"


def public_url() -> str:
    return os.environ.get("CLIPFORGE_PUBLIC_URL", "http://localhost:8000").rstrip("/")


def redirect_uri(platform: str) -> str:
    return f"{public_url()}/auth/{platform}/callback"


def _token_path(platform: str) -> Path:
    return TOKENS / f"{platform}.json"


def _save_token(platform: str, data: dict) -> None:
    TOKENS.mkdir(parents=True, exist_ok=True)
    p = _token_path(platform)
    p.write_text(json.dumps(data, indent=1), encoding="utf-8")
    p.chmod(0o600)


def _load_token(platform: str) -> dict | None:
    p = _token_path(platform)
    return json.loads(p.read_text(encoding="utf-8")) if p.exists() else None


def disconnect(platform: str) -> None:
    _token_path(platform).unlink(missing_ok=True)


class PublishError(RuntimeError):
    pass


@dataclass
class PostRequest:
    """Platform-neutral description of what to post."""
    video: Path
    title: str
    description: str = ""
    hashtags: list[str] = field(default_factory=list)
    privacy: str = "private"            # YouTube: private|unlisted|public. TikTok: one of creator's privacy_level_options
    # TikTok only
    tiktok_mode: str = "direct"         # direct = post now; draft = send to the TikTok app inbox to finish there
    disable_comment: bool = False
    disable_duet: bool = False
    disable_stitch: bool = False
    is_aigc: bool = False
    cover_ms: int = 1000

    def tags(self) -> list[str]:
        return [h.lstrip("#").strip() for h in self.hashtags if h.strip("# ")]

    def hashtag_line(self) -> str:
        return " ".join(f"#{t}" for t in self.tags())


# ============================================================== YouTube ======

YT_SCOPES = [
    "https://www.googleapis.com/auth/youtube.upload",
    "https://www.googleapis.com/auth/youtube.readonly",  # to show which channel is connected
]
_pending_flows: dict[str, tuple[object, float]] = {}


def youtube_secrets_path() -> Path:
    return Path(os.environ.get("YOUTUBE_CLIENT_SECRETS", WORKSPACE / "youtube_client_secret.json"))


def youtube_configured() -> bool:
    return youtube_secrets_path().exists()


def _yt_flow():
    from google_auth_oauthlib.flow import Flow

    if not youtube_configured():
        raise PublishError(f"YouTube is not set up: put your OAuth client JSON at {youtube_secrets_path()}")
    if public_url().startswith(("http://127.0.0.1", "http://localhost")):
        os.environ.setdefault("OAUTHLIB_INSECURE_TRANSPORT", "1")  # local loopback only
    return Flow.from_client_secrets_file(str(youtube_secrets_path()), scopes=YT_SCOPES,
                                         redirect_uri=redirect_uri("youtube"))


def youtube_auth_url() -> str:
    flow = _yt_flow()
    url, state = flow.authorization_url(access_type="offline", prompt="consent", include_granted_scopes="true")
    _pending_flows[state] = (flow, time.time())
    return url


def youtube_finish_auth(callback_url: str, state: str) -> None:
    entry = _pending_flows.pop(state, None)
    if not entry or time.time() - entry[1] > 900:
        raise PublishError("YouTube sign-in expired or was not started here. Try connecting again.")
    flow = entry[0]
    flow.fetch_token(authorization_response=callback_url)
    _save_token("youtube", json.loads(flow.credentials.to_json()))
    try:
        info = youtube_account()
        tok = _load_token("youtube")
        tok["_channel"] = info
        _save_token("youtube", tok)
    except Exception:  # noqa: BLE001 - channel name is cosmetic
        pass


def youtube_auth_cli() -> None:
    """Terminal sign-in: opens a browser and listens on a local port."""
    from google_auth_oauthlib.flow import InstalledAppFlow

    flow = InstalledAppFlow.from_client_secrets_file(str(youtube_secrets_path()), scopes=YT_SCOPES)
    creds = flow.run_local_server(port=0, access_type="offline", prompt="consent")
    _save_token("youtube", json.loads(creds.to_json()))


def _yt_credentials():
    from google.auth.transport.requests import Request
    from google.oauth2.credentials import Credentials

    data = _load_token("youtube")
    if not data:
        raise PublishError("YouTube account not connected.")
    creds = Credentials.from_authorized_user_info({k: v for k, v in data.items() if not k.startswith("_")}, YT_SCOPES)
    if not creds.valid and creds.refresh_token:
        creds.refresh(Request())
        _save_token("youtube", json.loads(creds.to_json()) | {k: v for k, v in data.items() if k.startswith("_")})
    return creds


def _yt_service():
    from googleapiclient.discovery import build

    return build("youtube", "v3", credentials=_yt_credentials(), cache_discovery=False)


def youtube_account() -> dict:
    resp = _yt_service().channels().list(part="snippet", mine=True).execute()
    items = resp.get("items") or []
    if not items:
        return {"name": "YouTube account (no channel yet)"}
    return {"name": items[0]["snippet"]["title"], "id": items[0]["id"]}


def youtube_body(req: PostRequest) -> dict:
    title = req.title.strip() or "New short"
    if "#shorts" not in (title + req.description).lower():
        desc_tail = "#Shorts"
    else:
        desc_tail = ""
    description = "\n\n".join(x for x in (req.description.strip(), req.hashtag_line(), desc_tail) if x)
    if req.privacy not in ("private", "unlisted", "public"):
        raise PublishError("YouTube privacy must be private, unlisted or public.")
    return {
        "snippet": {
            "title": title[:100].replace("<", "").replace(">", ""),
            "description": description[:5000].replace("<", "").replace(">", ""),
            "tags": req.tags()[:30],
            "categoryId": "22",  # People & Blogs
        },
        "status": {"privacyStatus": req.privacy, "selfDeclaredMadeForKids": False},
    }


def publish_youtube(req: PostRequest, progress=lambda msg: None) -> dict:
    from googleapiclient.errors import HttpError
    from googleapiclient.http import MediaFileUpload

    youtube = _yt_service()
    media = MediaFileUpload(str(req.video), mimetype="video/mp4", chunksize=8 << 20, resumable=True)
    insert = youtube.videos().insert(part="snippet,status", body=youtube_body(req), media_body=media)
    response = None
    retries = 0
    while response is None:
        try:
            status, response = insert.next_chunk()
            if status:
                progress(f"Uploading to YouTube {status.progress():.0%}")
        except HttpError as e:
            if e.resp.status in (500, 502, 503, 504) and retries < 5:
                retries += 1
                time.sleep(2 ** retries)
                continue
            detail = e.content.decode(errors="replace")[:500] if e.content else str(e)
            raise PublishError(f"YouTube rejected the upload ({e.resp.status}): {detail}") from e
    vid = response["id"]
    return {"id": vid, "url": f"https://youtube.com/shorts/{vid}", "status": response.get("status", {}).get("uploadStatus")}


# =============================================================== TikTok ======

TT_AUTH = "https://www.tiktok.com/v2/auth/authorize/"
TT_API = "https://open.tiktokapis.com/v2"
TT_SCOPES = "user.info.basic,video.publish,video.upload"
_pending_states: dict[str, tuple[float, str]] = {}

# Plain-language versions of TikTok errors people run into with a new (unreviewed) app.
TT_ERRORS = {
    "unaudited_client_can_only_post_to_private_accounts":
        "TikTok only lets apps it hasn't reviewed yet post directly to private accounts. Choose "
        "\"Send to TikTok drafts\" instead, then finish posting in the TikTok app on your phone. "
        "(Or submit your app for review at developers.tiktok.com to post directly.)",
    "spam_risk_too_many_posts":
        "TikTok's daily posting limit for this account was reached. Try again tomorrow, or send it to drafts.",
    "spam_risk_user_banned_from_posting":
        "TikTok isn't letting this account post right now.",
    "scope_not_authorized":
        "TikTok didn't give ClipForge permission for this. Disconnect TikTok and connect it again, and make "
        "sure video.upload and video.publish are ticked for your app at developers.tiktok.com.",
}

MB = 1024 * 1024
TT_MIN_CHUNK, TT_MAX_CHUNK = 5 * MB, 64 * MB


def tiktok_configured() -> bool:
    return bool(os.environ.get("TIKTOK_CLIENT_KEY") and os.environ.get("TIKTOK_CLIENT_SECRET"))


def _tt_keys() -> tuple[str, str]:
    if not tiktok_configured():
        raise PublishError("TikTok is not set up: set TIKTOK_CLIENT_KEY and TIKTOK_CLIENT_SECRET.")
    return os.environ["TIKTOK_CLIENT_KEY"], os.environ["TIKTOK_CLIENT_SECRET"]


def tiktok_redirect_uri() -> str:
    """TikTok only returns to https addresses: use the temporary secure address while connecting."""
    from . import tunnel

    url = tunnel.state()["url"]
    return f"{url}/auth/tiktok/callback" if url else redirect_uri("tiktok")


def save_tiktok_keys(key: str, secret: str) -> None:
    """Remembers the app's codes in the .env file next to the app."""
    from dotenv import set_key

    env = Path(".env").resolve()
    env.touch(exist_ok=True)
    for name, value in (("TIKTOK_CLIENT_KEY", key.strip()), ("TIKTOK_CLIENT_SECRET", secret.strip())):
        if value:
            set_key(str(env), name, value, quote_mode="never")
            os.environ[name] = value


def tiktok_auth_url() -> str:
    key, _ = _tt_keys()
    state = secrets.token_urlsafe(24)
    uri = tiktok_redirect_uri()
    _pending_states[state] = (time.time(), uri)
    return TT_AUTH + "?" + urlencode({
        "client_key": key, "scope": TT_SCOPES, "response_type": "code",
        "redirect_uri": uri, "state": state,
    })


def _tt_token_request(data: dict) -> dict:
    r = requests.post(f"{TT_API}/oauth/token/", data=data, timeout=30,
                      headers={"Content-Type": "application/x-www-form-urlencoded"})
    body = r.json() if r.content else {}
    if r.status_code != 200 or "access_token" not in body:
        raise PublishError(f"TikTok token exchange failed: {body.get('error_description') or body.get('error') or r.text[:300]}")
    now = time.time()
    body["access_expires_at"] = now + int(body.get("expires_in", 0))
    body["refresh_expires_at"] = now + int(body.get("refresh_expires_in", 0))
    return body


def tiktok_finish_auth(code: str, state: str) -> None:
    started, uri = _pending_states.pop(state, (None, None))
    if not started or time.time() - started > 900:
        raise PublishError("TikTok sign-in expired or was not started here. Try connecting again.")
    key, secret = _tt_keys()
    tok = _tt_token_request({"client_key": key, "client_secret": secret, "code": code,
                             "grant_type": "authorization_code", "redirect_uri": uri})
    _save_token("tiktok", tok)


def _tt_access_token() -> str:
    tok = _load_token("tiktok")
    if not tok:
        raise PublishError("TikTok account not connected.")
    if time.time() > tok.get("access_expires_at", 0) - 120:
        if time.time() > tok.get("refresh_expires_at", 0):
            disconnect("tiktok")
            raise PublishError("TikTok session expired. Connect your account again.")
        key, secret = _tt_keys()
        new = _tt_token_request({"client_key": key, "client_secret": secret,
                                 "grant_type": "refresh_token", "refresh_token": tok["refresh_token"]})
        tok.update(new)
        _save_token("tiktok", tok)
    return tok["access_token"]


def _tt_post(path: str, payload: dict) -> dict:
    r = requests.post(f"{TT_API}{path}", json=payload, timeout=60, headers={
        "Authorization": f"Bearer {_tt_access_token()}",
        "Content-Type": "application/json; charset=UTF-8",
    })
    try:
        body = r.json()
    except ValueError:
        raise PublishError(f"TikTok returned HTTP {r.status_code}: {r.text[:300]}") from None
    err = body.get("error") or {}
    if r.status_code != 200 or err.get("code") not in (None, "ok"):
        friendly = TT_ERRORS.get(err.get("code"))
        if friendly:
            raise PublishError(friendly)
        raise PublishError(f"TikTok error {err.get('code')}: {err.get('message') or r.text[:300]}")
    return body.get("data") or {}


def tiktok_creator_info() -> dict:
    """Who is connected and which privacy levels/settings they may use (TikTok requires showing these)."""
    return _tt_post("/post/publish/creator_info/query/", {})


def chunk_plan(size: int) -> tuple[int, int]:
    """(chunk_size, total_chunk_count) per TikTok's media transfer rules.

    Files up to 64 MB go as one chunk. Larger files use 10 MB chunks; the remainder is
    merged into the final chunk, which may therefore be up to ~74 MB (limit is 128 MB).
    """
    if size <= TT_MAX_CHUNK:
        return size, 1
    chunk = 10 * MB
    return chunk, size // chunk


def _tt_upload(upload_url: str, video: Path, chunk_size: int, count: int, progress) -> None:
    size = video.stat().st_size
    with video.open("rb") as f:
        for i in range(count):
            start = i * chunk_size
            end = size - 1 if i == count - 1 else start + chunk_size - 1
            f.seek(start)
            data = f.read(end - start + 1)
            for attempt in range(4):
                r = requests.put(upload_url, data=data, timeout=300, headers={
                    "Content-Type": "video/mp4",
                    "Content-Length": str(len(data)),
                    "Content-Range": f"bytes {start}-{end}/{size}",
                })
                if r.status_code in (200, 201, 206):
                    break
                if r.status_code < 500 or attempt == 3:
                    raise PublishError(f"TikTok upload failed on chunk {i + 1}/{count}: HTTP {r.status_code} {r.text[:200]}")
                time.sleep(2 ** attempt)
            progress(f"Uploading to TikTok {(i + 1) / count:.0%}")


def tiktok_caption(req: PostRequest) -> str:
    parts = [req.title.strip(), req.description.strip(), req.hashtag_line()]
    return "\n\n".join(p for p in parts if p)[:2200]


def publish_tiktok(req: PostRequest, progress=lambda msg: None, poll_timeout: float = 300) -> dict:
    size = req.video.stat().st_size
    chunk_size, count = chunk_plan(size)
    source = {"source": "FILE_UPLOAD", "video_size": size, "chunk_size": chunk_size, "total_chunk_count": count}

    if req.tiktok_mode == "draft":
        data = _tt_post("/post/publish/inbox/video/init/", {"source_info": source})
    else:
        info = tiktok_creator_info()
        allowed = info.get("privacy_level_options") or []
        if req.privacy not in allowed:
            raise PublishError(f"Choose a TikTok privacy level from: {', '.join(allowed) or 'none available'}")
        max_dur = info.get("max_video_post_duration_sec")
        post_info = {
            "title": tiktok_caption(req),
            "privacy_level": req.privacy,
            "disable_comment": req.disable_comment or bool(info.get("comment_disabled")),
            "disable_duet": req.disable_duet or bool(info.get("duet_disabled")),
            "disable_stitch": req.disable_stitch or bool(info.get("stitch_disabled")),
            "video_cover_timestamp_ms": req.cover_ms,
            "is_aigc": req.is_aigc,
        }
        if max_dur:
            from .media import probe

            if probe(req.video).duration > max_dur:
                raise PublishError(f"This account can post videos up to {max_dur}s.")
        data = _tt_post("/post/publish/video/init/", {"post_info": post_info, "source_info": source})

    publish_id, upload_url = data.get("publish_id"), data.get("upload_url")
    if not publish_id or not upload_url:
        raise PublishError(f"TikTok did not return an upload URL: {data}")
    _tt_upload(upload_url, req.video, chunk_size, count, progress)

    progress("TikTok is processing the video")
    deadline = time.time() + poll_timeout
    status = {}
    while time.time() < deadline:
        status = _tt_post("/post/publish/status/fetch/", {"publish_id": publish_id})
        s = status.get("status")
        if s == "FAILED":
            raise PublishError(f"TikTok could not publish: {status.get('fail_reason', 'unknown reason')}")
        if s == "PUBLISH_COMPLETE" or (req.tiktok_mode == "draft" and s == "SEND_TO_USER_INBOX"):
            break
        time.sleep(3)
    result = {"id": publish_id, "status": status.get("status", "PROCESSING")}
    ids = status.get("publicaly_available_post_id") or status.get("publicly_available_post_id") or []
    if ids:
        result["post_id"] = ids[0]
    if req.tiktok_mode == "draft":
        result["note"] = "Sent to your TikTok inbox: open the TikTok app to finish posting."
    return result


# ============================================================== Accounts =====

def accounts() -> dict:
    out = {}
    yt = _load_token("youtube")
    out["youtube"] = {"configured": youtube_configured(), "connected": bool(yt),
                      "name": (yt or {}).get("_channel", {}).get("name") if yt else None}
    tt = _load_token("tiktok")
    key = os.environ.get("TIKTOK_CLIENT_KEY", "")
    out["tiktok"] = {"configured": tiktok_configured(), "connected": bool(tt), "name": None,
                     "key_hint": (key[:4] + "…" + key[-3:]) if len(key) > 8 else ""}
    return out


def publish(platform: str, req: PostRequest, progress=lambda msg: None) -> dict:
    if not req.video.exists():
        raise PublishError(f"Clip not found: {req.video}")
    if platform == "youtube":
        return publish_youtube(req, progress)
    if platform == "tiktok":
        return publish_tiktok(req, progress)
    raise PublishError(f"Unknown platform {platform!r}")
