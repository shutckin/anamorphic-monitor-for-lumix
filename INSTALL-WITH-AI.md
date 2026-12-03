# Install with an AI coding agent (Claude Code, Codex, Cursor…)

This file is written for an AI coding agent. A person who does not code can give their agent the repository link and say:

> Install the app from this repository on my iPhone. Follow INSTALL-WITH-AI.md.

---

## Instructions for the agent

You are installing **Anamorphic Monitor for Lumix**, an unofficial iPhone monitor app for the Panasonic Lumix S1R II, on the user's own iPhone. Explain each step to the user in plain words in their language. Do not change the app's code. Do not commit or push anything. Never print or store the user's passwords.

### 1. Check the Mac

- `xcodebuild -version` must work and show Xcode 16 or newer. If Xcode is missing, tell the user to install it from the Mac App Store, open it once and accept the license. Do not install it yourself.
- `xcrun devicectl list devices` must list the user's iPhone. If it does not: ask the user to connect the iPhone with a cable, unlock it and tap "Trust This Computer".

### 2. Prepare the iPhone

- iOS 17 or newer.
- Developer Mode on: Settings → Privacy & Security → Developer Mode → On (the iPhone restarts). The switch appears only after the iPhone has been connected to a Mac with Xcode.

### 3. Signing (a free Apple ID is enough)

- The user must add their Apple ID in Xcode → Settings → Accounts. Ask them to do it; never type their password yourself.
- Find the Team ID from the development certificate:
  ```bash
  security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
  ```
  The Team ID is the `OU=` value (10 characters). If there is no certificate yet, ask the user to open `LumixProbe.xcodeproj` in Xcode once, select the LumixProbe target → Signing & Capabilities → Team → their Apple ID, then close Xcode, and run the command again.
- Create `Config/Signing.local.xcconfig` (it is git-ignored):
  ```
  DEVELOPMENT_TEAM = <TEAM_ID>
  APP_BUNDLE_ID = com.<something-unique-for-the-user>.anamorphicmonitor
  ```
  The bundle ID must be unique to the user, for example based on their name.

### 4. Build and install

```bash
xcodebuild -project LumixProbe.xcodeproj -scheme LumixProbe \
  -destination 'generic/platform=iOS' -derivedDataPath build \
  -allowProvisioningUpdates build
```
```bash
xcrun devicectl device install app --device <DEVICE_ID> build/Build/Products/Debug-iphoneos/LumixProbe.app
```
`<DEVICE_ID>` is the identifier from `xcrun devicectl list devices`.

On the first launch the iPhone says the developer is not trusted. Tell the user: Settings → General → VPN & Device Management → their Apple ID → Trust.

### 5. Connect the camera

- Camera menu: USB mode **PC (Tether)**.
- Connect the camera to the iPhone with a USB‑C cable, open the app, allow camera access when asked. The picture starts by itself.
- If the camera's own anamorphic desqueeze is on, either turn it off in the camera or set the same factor in the app: Desqueeze → "Desqueeze в камере" (Desqueeze in camera).

### 6. Tell the user about renewal

With a free Apple ID the app stops opening after 7 days. To renew, run step 4 again (the iPhone can stay connected to the camera: installing also works over Wi‑Fi when the iPhone and Mac are on the same network and were paired before). A paid Apple Developer account extends this to one year.

### If something fails

- Signing errors: re-check step 3, the Team ID and that the bundle ID is unique.
- "Could not find device": unlock the iPhone, reconnect the cable, check Developer Mode.
- No picture: the camera must be in PC (Tether) mode, not PC (Webcam). The app's Diagnostics screen (stethoscope icon) has a "copy report" button; the report explains what the camera answered.
