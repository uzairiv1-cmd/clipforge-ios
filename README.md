# ClipForge for iPhone

> **Looking for the Windows/desktop version?** It's in the [`desktop`](desktop) folder: it takes YouTube links,
> uses your graphics card and can pick clips with a free local AI. Download this repository (**Code → Download ZIP**),
> open `desktop` and double-click **Start ClipForge.bat**. See [desktop/README.md](desktop/README.md).

Turn long videos (podcasts, interviews, talks, streams) into short vertical clips with animated captions,
**entirely on your iPhone**: no server, no account, no upload.

## What it does

1. **Pick a video** from Photos or Files.
2. **Transcribes it on the iPhone** with Apple's speech engine, with the timing of every word. The first time you
   use a language, iOS downloads its speech model; after that it works offline.
3. **Finds the best moments.** An offline scorer finds sentence-aligned moments with dense speech and strong words.
   On iPhones with Apple Intelligence, Apple's on-device model then reviews each one: it scores it and writes a
   title, the hook and hashtags. You can say what to focus on ("money advice", "funny moments").
4. **Reframes to 9:16:**
   - **Follow face:** finds the speaker's face with Apple's Vision framework and moves a smoothed virtual camera with them.
   - **Fit + blur:** shows the whole frame over a blurred background.
   - **Auto:** uses face following when a face is visible for most of the clip, otherwise fit.
   - **Center crop** is also available.
5. **Burns in word-by-word captions**: white text with a black outline, and the word being spoken in yellow.
6. **Exports 1080×1920 MP4 clips.** You can then:
   - **Share** to TikTok, Instagram, YouTube or any other app with the share sheet. Each app's own posting screen opens.
   - **Save to Photos.**
   - **Upload to YouTube** directly (optional, needs a Google API project; see below).
   - **Copy the title and hashtags** to paste when you post.
7. **Redo** a project with other settings. The transcript is kept, so this is quick.

## Requirements

- **iOS 26** (iPhone 11 or newer).
- **Apple Intelligence** for AI ranking and titles: iPhone 15 Pro, iPhone 16, iPhone 17 or newer, with Apple
  Intelligence turned on. Other iPhones use the offline scorer, and everything else works the same.
- **Internet** only the first time you transcribe in a language (iOS downloads the speech model), and for sharing and uploading.
- **Keep the app open while it works.** iOS pauses apps in the background. The screen stays on until processing is done.

It can't download YouTube links: iOS apps can't run the downloader. Save the video to your iPhone first.

## Install it on your iPhone from a Windows PC

You need an Apple ID (a free one works), a USB cable, and the free [Sideloadly](https://sideloadly.io) app on
Windows. An app installed with a free Apple ID **stops opening after 7 days**. Install it again the same way; your
projects stay. A free Apple ID can have at most 3 such apps at a time.

1. **Get the app file.** In this repository on GitHub, open **Actions → Build**, click the latest green run, and
   download **ClipForge-ipa** under *Artifacts* (you must be signed in to GitHub). Unzip it to get `ClipForge.ipa`.
2. **Install iTunes and iCloud for Windows** from Apple's website (the downloads from apple.com, not the Microsoft
   Store versions). Sideloadly needs them to talk to the iPhone.
3. **Connect the iPhone** with the cable, unlock it, and tap **Trust** when it asks about the computer.
4. **Open Sideloadly**, drag `ClipForge.ipa` onto it, choose your iPhone, type your Apple ID, and press **Start**.
   Enter the password and the two-factor code when asked. Sideloadly sends them only to Apple, to sign the app.
5. **On the iPhone:**
   - Open **Settings › General › VPN & Device Management**, tap your Apple ID and tap **Trust**.
   - The first time, also turn on **Settings › Privacy & Security › Developer Mode** and restart the iPhone.

A paid Apple Developer account ($99 a year) removes the 7-day limit and lets you use TestFlight.

## YouTube direct upload (optional)

The share sheet already lets you post through the YouTube app. To upload straight from ClipForge instead:

1. In [Google Cloud Console](https://console.cloud.google.com/), create a project and enable **YouTube Data API v3**.
2. Under **OAuth consent screen**, choose *External* and add your Google account as a **test user**.
3. Under **Credentials → Create credentials → OAuth client ID**, choose **iOS**. Use the bundle ID that Sideloadly
   gave the app, which is shown in Sideloadly's log (or `app.clipforge.ios` if you didn't change it).
4. Copy the **client ID** (ending in `.apps.googleusercontent.com`) into ClipForge's **Settings › YouTube direct
   upload**, and tap **Connect YouTube**.

Until Google reviews your API project, uploaded videos stay private. Each upload also uses a large part of the
default daily API quota, so expect only a few uploads a day.

## How the build works

There's no Mac needed: GitHub's Macs build the app on every push (`.github/workflows/build.yml`). The build runs the
unit tests and builds the unsigned `.ipa`. It then runs the app in the iPhone simulator on a bundled test video
(`-demo`), and puts the log, screenshots and rendered clips on the `ci` branch.

On a Mac: `brew install xcodegen && xcodegen generate`, then open `ClipForge.xcodeproj` in Xcode 26.

```
Core/              clip logic shared with the tests: transcript, scoring, camera path, caption timing
Sources/Pipeline/  speech-to-text, Apple Intelligence review, face tracking, caption drawing, rendering
Sources/Publish/   Save to Photos, YouTube upload, Keychain
Sources/Views/     SwiftUI screens
Tests/             unit tests (`swift test`)
```
