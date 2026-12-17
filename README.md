# Family Window (iOS)

A thin SwiftUI/WKWebView wrapper of https://family.tuppernet.co.uk, plus a
Share Extension so a photo/video picked in the Photos app's own share sheet
goes straight to the frame (`Share -> Family Window`). Mirrors the signing
conventions in `../lcars-ios` (same paid team, same headless-Mac-build
approach).

## Layout

- `FamilyWindow/` — the container app. `WebContainerView.swift` is the
  WKWebView (pull-to-refresh, back/forward swipe gestures, safe areas).
  `SignInBridge.swift` watches the web view's own cookie jar for the
  `fw_session` cookie the web app sets on login, then mints a per-device
  upload token (`POST /api/v1/me/app-tokens`) and stores it in the Keychain.
- `FamilyWindowShare/` — the Share Extension. `ShareViewController.swift` is
  the NSExtension entry point; `ShareSheetView.swift` +
  `ShareSheetViewModel.swift` are the actual compact SwiftUI sheet (Golden
  Hour styling); `PendingAttachment.swift` copies each shared file into the
  extension's own sandbox and reads EXIF date/GPS on-device.
- `FamilyWindowShared/` — code shared by both targets: `APIClient.swift`
  (the two bearer-token endpoints + the session-based mint call),
  `KeychainStore.swift` (the shared-Keychain-access-group token store),
  `AppConfig.swift` (base URL, overridable for local testing), `Person.swift`,
  `EventDate.swift`, `GoldenHourPalette.swift`.
- `ShareSheetPreview/` — **QA-only**, not part of the shipped app. A third
  target that hosts the real `ShareSheetView`/`ShareSheetViewModel`/
  `PendingAttachment` sources (plain source sharing with `FamilyWindowShare`,
  not a copy) in a standalone app that signs in directly over the API
  instead of through a WKWebView. Exists because the real Share Extension
  can only be reached by tapping through the Photos app's own share sheet —
  real touch input, which is out of bounds for this worker to simulate on
  Jon's Mac. Controlled by env vars:
  ```
  SIMCTL_CHILD_FW_API_BASE_URL=http://127.0.0.1:8580 \
  SIMCTL_CHILD_FW_PREVIEW_USERNAME=kathryn \
  SIMCTL_CHILD_FW_PREVIEW_PASSWORD=kathryn-frame-2026 \
  SIMCTL_CHILD_FW_PREVIEW_AUTOSEND=1 \
    xcrun simctl launch <device> uk.co.tuppernet.familywindow.sharepreview
  ```
  Safe to delete entirely before a real App Store submission — nothing else
  depends on it, and it's never embedded in or archived with `FamilyWindow`.
- `project.yml` — XcodeGen spec for all three targets. `scripts/mac-build.sh`
  syncs this repo to the Mac over SSH, regenerates the `.xcodeproj` and runs
  `xcodebuild` headlessly — never opens Xcode, never touches the GUI.

Server-side half of this feature (the `app_tokens` table and the two bearer
routes) lives in `../family-window/apps/api` — see that repo's own commit
for `migrations/0014_app_tokens.sql`, `src/auth/appTokens.ts`,
`src/middleware/appTokenAuth.ts`, `src/routes/appTokens.ts` and
`src/routes/appUpload.ts`.

## Building headlessly

```
scripts/mac-build.sh sim      # iOS Simulator — no signing needed
scripts/mac-build.sh device   # real device — signed if possible, else an
                               # unsigned device-SDK build to prove the code
                               # compiles, with instructions for Jon below
```

Both sync this repo to `jons-mac-ts:~/family-window-ios`, regenerate the
Xcode project from `project.yml` with XcodeGen, then build with
`xcodebuild`. Nothing here ever opens a window, posts input events, or
touches anything already running on Jon's Mac.

## What Jon needs to do by hand

**1. Apple Developer Portal (developer.apple.com, the paid team 6R76F5N4M8):**

- Register two App IDs:
  - `uk.co.tuppernet.familywindow` (the container app)
  - `uk.co.tuppernet.familywindow.share` (the Share Extension)
  - Both need the **App Groups** and **Keychain Sharing** capabilities
    ticked on.
- Register one App Group: `group.uk.co.tuppernet.familywindow`, assigned to
  both App IDs above.
- Let Xcode generate/download provisioning profiles for both App IDs once
  the above exists (`-allowProvisioningUpdates`, already in
  `mac-build.sh device`, handles this automatically once an Apple ID with
  access to this team is signed into Xcode on the Mac — see next point).

**2. Sign into Xcode on the Mac.** The signed device build failed over SSH
with:

```
error: No Accounts: Add a new account in Accounts settings.
```

This is an interactive step — Xcode -> Settings -> Accounts -> add the Apple
ID for the 6R76F5N4M8 team. SSH sessions have no Keychain/Xcode session of
their own, same limitation `lcars-ios` documents for its own signed builds
(`errSecInternalComponent`). After signing in once in the GUI, re-running
`mac-build.sh device` over SSH should succeed on its own.

**3. Press Run once in Xcode**, same as `lcars-ios`'s own note: this is also
what grants the login keychain's signing-identity ACL "Always Allow" for
`codesign`, which SSH-driven builds need afterwards.

**4. Install on the phone / TestFlight.** Not done by this worker (out of
scope — no deploy, push, or TestFlight upload was performed). Once signed
device builds succeed:
- `xcrun devicectl device install app` + `process launch` onto Tuppers
  iPhone, as `lcars-ios`'s script does, for a direct install; or
- archive (`xcodebuild archive` + `-exportArchive`) and upload via
  Transporter/Xcode Organizer for TestFlight — a human step in App Store
  Connect (internal testers, build processing, etc.) that this worker was
  explicitly told not to perform.

## Risks / known limits

- **Share Extension memory ceiling.** iOS gives app extensions a much
  tighter memory budget than the host app (historically ~120MB, not
  officially documented and can change). `APIClient.uploadContent` streams
  the multipart body from disk via `FileHandle` rather than building it in
  memory, specifically so a large video attachment doesn't get the
  extension jetsammed — but this hasn't been exercised with a real
  multi-hundred-MB 4K video on a device, only with small PNGs in the
  Simulator (see below). A genuinely huge video could still be a problem
  elsewhere (the EXIF/thumbnail path for videos is deliberately skipped,
  but `loadFileRepresentation`'s own temp-file copy step is itself a full
  file copy, which has its own extension-memory-unrelated but real time
  cost for a multi-GB file).
- **App Review timing.** Apple's review for an app with a Share Extension
  that uploads to a private family server isn't unusual, but first
  submissions can take longer if the reviewer can't easily test the share
  flow (no public account to sign in with). Worth a App Review notes field
  explaining this is a private family app, with a demo account, when the
  time comes — not something this worker was asked to prepare.
- **Reverse-geocoded place is a suggestion only** — this worker could not
  verify it against the web app's own gazetteer-based place resolution
  (`apps/api/src/places/gazetteer.ts`), since that logic never runs for an
  app-token upload (the extension sends a plain CLGeocoder-derived town
  name string in `meta.place`, same field, different source). Behaviourally
  harmless — `ContentMeta.place` is just a free string server-side — but
  the suggested name may read slightly differently than the web app's own
  suggestion would for the same coordinates.
