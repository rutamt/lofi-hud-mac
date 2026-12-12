## LoFi HUD 1.3.0

### What's new
- **What's New after updating.** The first time you launch a new version, LoFi HUD shows what changed.
- **Ambient noise works on its own.** Pick brown, pink or white noise and it plays with or without music.
- **"Only play noise while music is playing".** Tick it in Settings, or use **Only While Music Plays** in the menu bar's Ambient Noise submenu.
- **A clearer menu bar icon.** A wind symbol shows when only noise is playing.
- **Sleep timer covers noise-only sessions** and fades the noise out with everything else.
- **Update from inside the app.** **Install & Restart** downloads the new version with a progress bar, replaces the app and relaunches it. Your settings are kept.

### Updating
Versions 1.2.0 and later can update themselves: choose **Check for Updates** from the menu bar icon, then **Install & Restart**. Updates installed this way don't trigger the unsigned-app warning below. If you're on 1.1.0 or earlier, install this version by hand.

macOS may ask you to re-grant permissions after an update, because each build is signed ad hoc.

### Opening an unsigned app
LoFi HUD isn't signed with a paid Apple Developer ID, so macOS blocks the **first launch** of a copy you downloaded with your browser. The app is safe; this is Gatekeeper being cautious about software it doesn't recognize. You only do this once per manual download.

1. Open the DMG and drag **LoFi HUD** onto **Applications**.
2. Double-click it. macOS says it can't verify the app. Click **Done** (not Move to Trash).
3. Open **System Settings → Privacy & Security**, scroll to **Security**, and click **Open Anyway** next to the LoFi HUD message.
4. Enter your password or Touch ID, then click **Open Anyway** once more.

Prefer Terminal? This does the same in one line:

```sh
xattr -dr com.apple.quarantine "/Applications/LoFi HUD.app"
```

- On macOS 15 (Sequoia) and later, right-click → Open no longer skips the warning.
- Not seeing **Open Anyway**? Try opening the app first. The button only appears after macOS has blocked a launch.
