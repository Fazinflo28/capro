<p align="center"><img src="docs/icon.png" width="128" alt="Capro icon"></p>

<h1 align="center">Capro</h1>
<p align="center"><b>Capture Pro</b> — a free, open-source screen recorder and editor for Mac.<br>
Smooth cursor · auto zoom · camera bubble · transcript editing · Loom-style share links.</p>

<p align="center">
  <a href="https://github.com/Fazinflo28/capro/releases/latest/download/Capro.dmg"><b>⬇ Download for Mac</b></a> ·
  <a href="https://fazinflo28.github.io/capro/">Website</a> ·
  <a href="https://github.com/Fazinflo28/capro/releases">All releases</a>
</p>

---

## Install
1. Download **[Capro.dmg](https://github.com/Fazinflo28/capro/releases/latest/download/Capro.dmg)**, open it, drag **Capro** into **Applications**.
2. Open Capro. Capro is not notarized by Apple (that needs a paid developer account), so the first time macOS says it
   *can't be opened*: go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway**.
   Or in Terminal: `xattr -dr com.apple.quarantine /Applications/Capro.app`
3. Allow the permissions Capro asks for (below).

Requires **macOS 14 Sonoma or newer**. Runs on Apple silicon and Intel.

## What it does
- **Records** a full screen or one window at 60 fps (the real cursor is hidden and redrawn smoothly later),
  your **camera** (built-in, USB webcams, DJI Osmo Action in webcam mode, iPhone via Continuity Camera),
  your **microphone** and the **Mac's sound** on separate tracks. Pause/resume, start/stop from anywhere (⌘⇧2 / ⌘⇧1).
- **Edits** automatically: smooth cursor, zoom on your clicks that glides with the cursor, backgrounds, padding,
  rounded corners, shadows, camera bubble shapes, 16:9 / 9:16 / 1:1 / Mac screen.
- **Transcript editing**, **voice enhancer**, **color grading**, split & cut, presets, undo/redo.
- **Exports** MP4 (1080p / 4K, 30 / 60 fps) and **shares** to your own Google Drive with a Capro watch page link.
- **Library** with folders, search, multi-select, rename, move and delete.
- **Safe**: every long job shows progress and has a timeout; if no frame is written for 30 s the recording stops,
  saves what it has and tells you why. Errors are shown on screen and logged to `errors.log`.

## Permissions
| Permission | Why | Where |
|---|---|---|
| Screen Recording | Required (also covers Mac sound) | Privacy & Security → **Screen & System Audio Recording** → Capro ON → **Quit & Reopen** |
| Microphone | Your voice | Click **Allow** in the popup (or Privacy & Security → Microphone) |
| Camera | Camera bubble | Click **Allow** in the popup (or Privacy & Security → Camera) |
| Accessibility | Reliable click tracking for auto-zoom | Privacy & Security → **Accessibility** → Capro ON |

After turning on Screen Recording, quit Capro (⌘Q) and open it again.

## The editor
Opens automatically after every recording (or **File → Open Project…** ⌘O, or **Open in Editor** on the last recording).

| Area | What you can do |
|---|---|
| **Background** | Wallpaper (Capro set + the real macOS wallpapers on your Mac), your own Image, Gradient, Color, Background blur. Shape: Padding, Rounded corners, Shadows (each with Reset). |
| **Cursor** | Smooth drawn cursor: size, smoothing, hide when idle (after N seconds), click ripple. |
| **Camera** | Square / Wide / Tall, 3×3 position grid, mirror, roundness, offset, size, camera during zoom (Do Nothing / Reduce Size / Hide). |
| **Zoom** | Auto zooms from your clicks (spring easing, follows the cursor). Click a zoom block for: Auto/Manual, zoom level, set as default, apply to all, delete. Zoom speed setting. |
| **Audio** | Separate volume for your mic and Mac sound. **Enhance voice**: removes rumble and background hiss, evens out loud/quiet parts and makes your voice clear (made once into `mic-enhanced.caf`; the original is kept). |
| **Color** | Color grading for the screen and the camera separately: Natural / Bright / Warm / Cool / Vivid / Mono looks + brightness, contrast, saturation, temperature. |
| **Transcript** | **Make transcript** (Apple speech recognition on your Mac) → click words → **Delete** cuts them from the video (they show as deleted pieces on the timeline); select crossed-out words → **Restore**. "Select um and uh" picks filler words for you. Double-click a word to jump there. |
| **Presets** | Built-in looks, **Save Current Look as Preset…** (your own, reusable on any recording; same name replaces it), Delete a Preset, and "Use Current Look for New Recordings". |
| **Timeline** | Sound wave, trim handles on the clip, drag/resize zoom blocks, double-click to add a zoom, drag the playhead. **Pinch on the trackpad** (or the slider) to zoom from the whole recording up to 80×. |
| **Top / bottom bar** | Presets, Undo/Redo (⌘Z / ⇧⌘Z), Export (⌘E), aspect (Auto / 16:9 / 9:16 / 1:1 / 4:3), play (Space), ±5 s, Add Zoom (⌘K). |
| **Export** | MP4 · H.264 · 1080p or 4K · 30/60 fps, progress bar, Cancel, stops itself if stuck for 30 s. Saved in the project's `Exports` folder. |

Edits save automatically into `project.json`. `raw.mov` and `camera.mov` are never changed.

## Share links (like Loom)
**Share** in the editor exports the video, uploads it to a **Capro** folder in *your* Google Drive, makes it
"anyone with the link can view" and copies a link to the **Capro watch page**
(`https://fazinflo28.github.io/capro/watch/?v=…`). The page is a static player in this repo (`docs/watch/`); the
video itself stays in your Drive. **Stop sharing** removes public access. Prefer plain Drive links? Settings → Share page.

Capro only asks for the `drive.file` permission: it can see and change **only the videos it uploads**. Your login is
stored in the macOS Keychain. Each person uses their own Google keys — nothing is shared with anyone else.

### Connect your Google Drive (once, about 10 minutes)
1. Go to **console.cloud.google.com** → top bar project menu → **New project** → name it `Capro` → Create.
2. **APIs & Services → Library** → search **Google Drive API** → **Enable**.
3. **Google Auth Platform → Branding** → app name `Capro`, your email for support and developer contact → Save.
   **Audience** → User type **External** → then **Publish app** (otherwise Google signs you out every 7 days).
   Capro only uses a non-sensitive permission, so no Google review is needed.
4. **Clients → Create client** → Application type **Desktop app** → name `Capro` → Create.
   Copy the **Client ID** and **Client secret**.
5. In Capro: **Settings → Google Drive** (or the Share window) → paste both → **Connect Google Drive** →
   your browser opens → choose your Google account → **Allow** → "Capro is connected" → close the tab.

If macOS asks whether Capro may use the Keychain, click **Always Allow**.

## Build from source
1. Install **Xcode 16 or newer**, then `git clone https://github.com/Fazinflo28/capro.git`
2. Open `Capro.xcodeproj`, choose **Capro › My Mac**, press **⌘R**.
3. Recommended: target **Capro → Signing & Capabilities → Team** → your Personal Team, so macOS keeps your
   permissions between builds.

Every push is built on GitHub's Macs (`.github/workflows/build.yml`). Versions are named **YY.NN** — the year and the release number (Capro **26.01** = 2026, first release). Pushing a tag such as `v26.02` publishes a new
release with `Capro.dmg` and `Capro.zip`.

### Project layout
```
Capro/
├── App/        CaproApp (windows, menu bar), AppState (recording brain)
├── Recording/  ScreenCaptureKit session, timeline (pauses), mouse logger, preview
├── Camera/     camera manager, camera.mov writer, floating bubble
├── Editor/     editor model, motion engine, Core Image renderer, export, transcript, voice enhancer
├── Library/    library window
├── Sharing/    Google Drive sign-in (PKCE + Keychain), uploader, share sheet
├── Project/    file formats (project.json, events.json)
├── Support/    permissions, hot keys, watchdog, error log, crash reporter
└── UI/         recorder window, controls, settings, theme
docs/           website (GitHub Pages) + watch page for share links
```

Each recording is a folder: `raw.mov` (screen + audio, never modified), `camera.mov`, `events.json`
(cursor & clicks), `project.json` (your edits), `Exports/`.

## License
MIT — see [LICENSE](LICENSE).
