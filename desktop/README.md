# ClipForge

Turn long videos (podcasts, interviews, talks, streams) into short, vertical, captioned clips for TikTok, YouTube Shorts and Instagram Reels.

**How it works**

1. **Ingest:** upload a file, or paste a YouTube (or other yt-dlp-supported) link.
2. **Transcribe:** local Whisper (`faster-whisper`) with word-level timestamps.
3. **Find the moments:** Claude reads the full transcript and picks self-contained clips with a strong hook and payoff. It returns a title, hook, reasoning, virality score and hashtags for each one. Without API credentials, an offline heuristic scorer is used instead.
4. **Reframe to 9:16:**
   - `face`: tracks the speaker's face with a smoothed virtual camera (dead zone plus easing, so it doesn't jitter).
   - `fit`: the full frame over a blurred background (good for screen recordings and wide shots).
   - `auto`: uses face tracking when a face is visible in at least 35% of the clip, otherwise `fit`.
   - `center` / `original` are also available.
5. **Captions:** animated word-by-word captions (the active word is highlighted and pops), burned in with libass.
6. **Export:** 1080×1920 H.264/AAC MP4 files, with thumbnails and a `clips.json` manifest.
7. **Publish:** upload clips straight to **YouTube Shorts** and **TikTok** (post now, or send to TikTok drafts), from the web app or the command line.

## Install on Windows (double-click)

1. On GitHub, download this repository: **Code → Download ZIP**, then unzip it (right-click → *Extract All*).
2. Open the `desktop` folder and double-click **Start ClipForge.bat**.
   - If Windows says *"Windows protected your PC"*, click **More info → Run anyway**.
3. The first start installs what's missing, which takes 5–15 minutes: Python, ffmpeg, the YouTube downloader,
   ClipForge's components and, with an NVIDIA card, its graphics libraries. It then opens ClipForge in your browser
   at **http://localhost:8000** and adds a **ClipForge** shortcut to your desktop.
4. Later starts take a few seconds. **Keep the black window open while you use ClipForge**; closing it stops the app.

Paste a **YouTube link** (or any video link) or drop in a video file, choose how many clips you want, and press
**Generate clips**. Each project gives you:
- vertical clips with burned-in captions,
- the full transcript (`.txt`),
- subtitles for the whole video and for every clip (`.srt`, for YouTube Studio, CapCut, Premiere and others).

### Who picks the clips

| Choice | Quality | Cost | Needs |
|---|---|---|---|
| **Local AI** | good | free, private | [Ollama](https://ollama.com) and a model (below) |
| **Claude** | best | pay per use (a few cents per video) | an Anthropic API key |
| **Built-in scorer** | basic | free | nothing |

**Auto** uses Claude if a key is set up, otherwise the local AI if it's running, otherwise the built-in scorer.

**Local AI setup** (runs on your NVIDIA graphics card):
1. Install Ollama from **ollama.com** (Windows download) and start it.
2. Open *Command Prompt* and run `ollama pull qwen3:8b` (a one-time download of about 5 GB).
3. Restart ClipForge. The status under *Who picks the clips* should say **Local AI ready**.

To use another Ollama model, put `CLIPFORGE_LOCAL_MODEL=<name>` in a `.env` file in the `desktop` folder.

**Claude:** run `ant auth login` (or put `ANTHROPIC_API_KEY=sk-ant-...` in `.env`).

### Graphics card

With an NVIDIA card, transcription runs on the card, typically 5–10× faster than on the processor. If its
libraries can't load, ClipForge falls back to the processor automatically. The project page says which one was used.

### YouTube downloads

The downloader (yt-dlp) is updated every time you start ClipForge, because YouTube changes often. If a video still
won't download, wait a day and try again. Only download videos you have the rights to use.

## Make clips in the cloud for free (Google Colab)

Your PC doesn't need to be on. Open the notebook in your browser, using Google's free graphics card:

**[Open ClipForge in Colab](https://colab.research.google.com/github/uzairiv1-cmd/clipforge-ios/blob/main/desktop/ClipForge_Colab.ipynb)**

1. Sign in with a Google account.
2. Choose **Runtime → Change runtime type → T4 GPU**.
3. Press **Run all**.
4. Paste a link, or upload a video. Pick the style, shape and other options.
5. Download the clips as a zip, or save them to Google Drive.

It also has a free AI (Ollama) to pick the best moments and write the titles and hashtags. Things to know:
- Google limits the free graphics card to a few hours a day.
- YouTube sometimes blocks downloads from Google's servers. If that happens, download the video on your PC and upload it to the notebook.
- Each session starts fresh, so setup takes about 2 minutes every time.

### Use the free cloud from the iPhone app

The iPhone app's **PC & Cloud** tab can use ClipForge in the cloud instead of your PC.

1. In the app, tap **Use the free cloud**, then **Open the cloud notebook** (or open [ClipForge_Cloud_iPhone](https://colab.research.google.com/github/uzairiv1-cmd/clipforge-ios/blob/main/desktop/ClipForge_Cloud_iPhone.ipynb) on any computer).
2. Choose **Runtime → Change runtime type → T4 GPU**, then **Run all**.
3. When the QR code appears, tap **Open in ClipForge**, or scan it with the iPhone camera.
4. Paste links, or pick videos from Photos (up to 100 MB), in the **Cloud** tab. The clips show up there, ready to save to Photos.

Keep the Colab page open while you use it. Each run gives a new code. The app remembers your PC, so **Use (your PC) again** in the tab's menu switches back.

How it connects: the notebook starts ClipForge with `serve --cloud` and opens a temporary Cloudflare link. Only requests with the notebook's code get in, and only to what the iPhone uses. Your accounts and settings can't be reached that way.

Note that Google's rules for the free tier of Colab restrict some uses, and Google can stop a session early.

## Other systems (macOS, Linux)

Requires Python 3.10+ and **ffmpeg built with libass**.

```bash
cd desktop
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python -m clipforge serve --open
```

## Web app

```bash
python -m clipforge serve --open    # http://localhost:8000
```

Drop in a video or paste a link, choose the number of clips, length range, reframing and transcription quality, and optionally say what to focus on ("funny moments", "money advice"). You can then preview, download, and copy a title plus hashtags for each clip. Projects are stored in `./workspace/jobs/`.

### Style and format

Open **Style and format** to change how the clips look. A live preview shows the result as you go.

- **Caption style presets:** Bold, Boxed, Neon, Fire, Clean, Minimal and Comic.
- **Colours:** text, highlighted word and outline.
- **Text:** size, font, outline width and shadow.
- **Highlight:** colour the spoken word, put it in a box, or turn highlighting off.
- **Position:** top, upper, middle, lower or bottom.
- **Words on screen at once:** 1 to 6.
- **Effects:** all capitals, and a pop-in animation.
- **Hook title:** the clip's title on screen for the first seconds.
- **Progress bar:** a bar along the bottom, in a colour you pick.
- **Shape:** 9:16, 4:5, 1:1 or 16:9.
- **Resolution and quality:** 720p or 1080p, and fast, balanced or best encoding.
- **Padding:** extra seconds before and after each clip.

Your choices are remembered for the next project. The iPhone app's PC tab has the same caption styles, colour, position, hook title and progress bar.

### Connect your iPhone

Click **Connect iPhone** and scan the QR code with the iPhone camera. Both devices must be on the same Wi-Fi. The iPhone's PC tab then shows your projects and clips, and can start new ones from a YouTube link.

## Publishing to YouTube and TikTok

Both platforms need a developer app of your own, which is free. Copy `.env.example` to `.env` and fill it in. Sign-in tokens are stored in `workspace/tokens/`. Treat that folder like a password.

### YouTube

1. In [Google Cloud Console](https://console.cloud.google.com/), create a project and enable **YouTube Data API v3**.
2. Under **APIs & Services → OAuth consent screen**, set it up as *External* and add your Google account as a **test user**.
3. Under **Credentials → Create credentials → OAuth client ID**, choose **Web application** and add the redirect URI `http://localhost:8000/auth/youtube/callback`.
4. Download the JSON and save it as `workspace/youtube_client_secret.json`, or point `YOUTUBE_CLIENT_SECRETS` at it.
5. Open the web app at **http://localhost:8000** and click **Connect** next to YouTube.

For command-line use, a **Desktop app** client works instead: run `python -m clipforge auth youtube`.

Things to know:
- Until Google audits your API project, **videos uploaded through the API are locked to private**. You can request an audit through the YouTube API Services compliance form.
- Each upload uses a large share of the default daily API quota, so expect only a few uploads per day unless you request more.
- Vertical videos up to 3 minutes are classified as Shorts automatically. `#Shorts` is added to the description.

### TikTok

Click **Connect** next to TikTok in the app. A window walks you through TikTok's free developer registration
(about 10 minutes, once) and shows the exact address to paste into TikTok. ClipForge makes a temporary secure
(https) address for your PC by itself, because TikTok requires one; nothing else to install. Paste the
**Client key** and **Client secret** into the window and click **Connect TikTok**. That's all: the codes are saved
in `.env`, and the secure address closes once you're connected.

Things to know:
- **Until TikTok audits your app, posts can only be private ("Only me")**, and only to the accounts you've added as testers. Submit the app for review to post publicly.
- **Send to drafts** mode uploads to your TikTok inbox. You then add music and effects in the app and post from there.
- The publish dialog follows TikTok's posting guidelines: it shows the connected account, there's no preselected privacy level, the comment/Duet/Stitch settings respect the account's own limits, and you must agree to the Music Usage Confirmation.
- The access token lasts 24 hours and is refreshed automatically. Reconnect after a year.

### Publish from the command line

```bash
python -m clipforge auth status
python -m clipforge publish out/ --to youtube --privacy unlisted          # every clip in out/clips.json
python -m clipforge publish out/ --to youtube --clip 1 --clip 3
python -m clipforge publish out/ --to tiktok --privacy SELF_ONLY
python -m clipforge publish out/ --to tiktok --draft --clip 2
```
Each upload asks for confirmation unless you pass `--yes`.

## Command line

```bash
python -m clipforge podcast.mp4 -n 8 --min 25 --max 55 -o out/
python -m clipforge "https://www.youtube.com/watch?v=..." --prompt "hot takes about AI" --whisper medium
python -m clipforge talk.mp4 --mode fit --no-captions
python -m clipforge talk.mp4 --heuristic          # no API call
python -m clipforge talk.mp4 --style boxed --aspect 4:5 --hook-title --progress-bar
```

`--style` takes one of: bold, boxed, neon, fire, clean, minimal, comic.

The transcript is cached in the output folder (`transcript.json`), so re-running with different clip settings skips transcription.

## Tips

- **Speed:** transcription is the slow step on CPU. Use `--whisper base` for drafts, and `small` or `medium` for final runs. On an NVIDIA GPU, faster-whisper uses CUDA automatically.
- **Cost:** a single Claude call per video. A 1-hour transcript is about 15k tokens of input.
- **Caption look:** edit `CaptionStyle` in `clipforge/captions.py` to change the font, size, colours, words per line and position.
- The model is set in `clipforge/selector.py` (`MODEL`).

## Project layout

```
clipforge/
  media.py       download (yt-dlp), probe, audio extraction, thumbnails
  transcribe.py  faster-whisper with word timestamps
  selector.py    Claude clip selection (structured JSON output) + offline heuristic
  reframe.py     face detection and smoothed camera path
  captions.py    animated ASS captions
  render.py      ffmpeg cut / crop / caption / encode
  pipeline.py    end-to-end orchestration
  publish.py     YouTube + TikTok sign-in and upload
  server.py      FastAPI web app + job queue
  static/        web UI
```
