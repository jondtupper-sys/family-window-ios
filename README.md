# Family Window (iOS)

A thin SwiftUI/WKWebView wrapper of https://family.tuppernet.co.uk, plus a
Share Extension so a photo/video picked in the Photos app's own share sheet
goes straight to the frame (`Share -> Family Window`). Mirrors the signing
conventions in `../lcars-ios` (same paid team, same headless-Mac-build
approach).

## Layout

- `FamilyWindow/` — the container app. `WebContainerView.swift` is the
  WKWebView (pull-to-refresh, back/forward swipe gestures, safe areas,
  `isInspectable`, failure/recovery delegate methods, a ~10s load
  watchdog). `WebDiagnostics.swift` forwards in-page JS errors to
  `os_log`. `RootView.swift` wires the load-state machine: `SplashOverlayView.swift`
  (terracotta + white glyph, fades on first paint or after 8s max,
  respects Reduce Motion) and `LoadErrorView.swift` (the friendly
  "Couldn't reach Family Window" + Try again screen) — see "Stuck brown
  screen" below for why. `SignInBridge.swift` watches the web view's own
  cookie jar for the `fw_session` cookie the web app sets on login, then
  mints a per-device upload token (`POST /api/v1/me/app-tokens`) and
  stores it in the Keychain.
- `FamilyWindowShare/` — the Share Extension. `ShareViewController.swift` is
  the NSExtension entry point; `ShareSheetView.swift` +
  `ShareSheetViewModel.swift` are the actual compact SwiftUI sheet (Golden
  Hour styling, full height, content anchored under a compact Cancel/title
  nav bar — not a system compose sheet); `PeopleSearch.swift` is the
  word-start people search, ported 1:1 from apps/web's
  `lib/peopleSearch.ts`; `PendingAttachment.swift` copies each shared file
  into the extension's own sandbox and reads EXIF date/GPS on-device. The
  "Who's in it?" grid mirrors apps/web's `PeoplePicker.tsx`/`.person-tile`
  styling: coloured initial avatars (same hash-based palette as the web,
  `GoldenHourPalette.swift`), name + relationship, filled accent when
  selected, plus "+ Add '...'" for someone not yet known (asks for the
  relationship once, same common-relationships list as the web).
  Legibility: large system-font sizes throughout rather than a bundled
  third-party font (the brief's own fallback option) — Atkinson
  Hyperlegible wasn't vendored, to avoid committing an unverified binary
  asset sight-unseen.
- `FamilyWindowShared/` — code shared by both targets: `APIClient.swift`
  (the two bearer-token endpoints + the session-based mint call),
  `KeychainStore.swift` (the shared-Keychain-access-group token store),
  `AppConfig.swift` (base URL, overridable for local testing), `Person.swift`,
  `EventDate.swift`, `GoldenHourPalette.swift` (Golden Hour's full light/dark
  token set, ported 1:1 from apps/web's styles.css — every colour is an
  adaptive `UIColor`, so light/dark mode need no extra plumbing anywhere
  that uses it).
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
  SIMCTL_CHILD_FW_PREVIEW_SEARCH_TEXT='sam' \
  SIMCTL_CHILD_FW_PREVIEW_PRESELECT='Alex,Olive' \
    xcrun simctl launch <device> uk.co.tuppernet.familywindow.sharepreview
  ```
  `FW_PREVIEW_SEARCH_TEXT` and `FW_PREVIEW_PRESELECT` (comma-separated names)
  pre-fill the search field / people selection on launch — the same reason
  `FW_PREVIEW_AUTOSEND` exists: these states would otherwise need real
  typing/tapping to reach. `FW_PREVIEW_SLOW_SEND=<seconds>` adds an
  artificial per-photo delay before each upload — against a local API on
  loopback, a real upload can complete in under a millisecond, too fast to
  screenshot the "Sending…" state without it.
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

Everything below is interactive (Apple ID sign-in, the developer portal,
Xcode's GUI, App Store Connect) — none of it can be done headlessly over
SSH, which is why it's listed here rather than done by a worker.

### 1. Developer Portal (developer.apple.com/account, team 6R76F5N4M8)

Under **Certificates, Identifiers & Profiles -> Identifiers**:

1. Register App ID `uk.co.tuppernet.familywindow` (the container app).
   Description: "Family Window". Capabilities: tick **App Groups**,
   **Keychain Sharing**, **Associated Domains** (for Face ID; see
   "Native Face ID" below) and **Push Notifications** (native push — Xcode's
   automatic signing normally ticks this itself on the next Run, because the
   app declares `aps-environment`).
2. Register App ID `uk.co.tuppernet.familywindow.share` (the Share
   Extension). **App Groups** and **Keychain Sharing** only — no Associated
   Domains; the extension never runs a WKWebView or calls WebAuthn.
3. Under **Identifiers -> App Groups**, register
   `group.uk.co.tuppernet.familywindow`, then edit both App IDs above and
   assign them to this App Group (under each App ID's App Groups
   capability, "Edit" -> tick the group).
4. Nothing to do for `uk.co.tuppernet.familywindow.sharepreview` — that's
   the QA-only `ShareSheetPreview` target (see above), simulator-only,
   never signed, no portal entry needed.
5. You don't need to hand-create provisioning profiles — once the two App
   IDs and the App Group exist, Xcode generates/updates profiles
   automatically the first time you build or run (step 3 below), as long
   as "Automatically manage signing" is on (it is, by default, for both
   targets).

### 2. Get the project onto your Mac

This repo has **not been pushed anywhere** (worker instructions explicitly
said not to) — it only exists at `/root/family-window-ios` on the Linux
box, and a plain `rsync` (no `.git`) mirror this worker made at
`~/family-window-ios` on your Mac while testing. That mirror is good
enough to open and run right now (step 3), but it's not a real git
checkout, so `git pull` won't work there yet.

For a proper git checkout on your Mac, ask whoever is reviewing this
(the Driver) to push `/root/family-window-ios` to a private GitHub repo
first (same convention as `lcars-dash`/`lcars-ios`), then:

```
git clone <the pushed repo URL> ~/family-window-ios-git
cd ~/family-window-ios-git
~/.local/xcodegen/bin/xcodegen generate --spec project.yml
open FamilyWindow.xcodeproj
```

Until that push happens, you can just use the existing
`~/family-window-ios/FamilyWindow.xcodeproj` the worker already generated
there — it's current as of this task.

### 3. Open the project, select your team, run on your iPhone

1. `open ~/family-window-ios/FamilyWindow.xcodeproj` (or double-click it in
   Finder).
2. **Xcode -> Settings -> Accounts** -> add your Apple ID if it's not
   already there (this is the one interactive step no SSH build could do —
   every signed build attempt over SSH failed with "No Accounts: Add a new
   account in Accounts settings" for exactly this reason).
3. Select the **FamilyWindow** scheme (top bar), and your iPhone as the run
   destination (not a Simulator).
4. Click each target in the project navigator (**FamilyWindow**, then
   **FamilyWindowShare**) -> **Signing & Capabilities** tab -> confirm
   **Team** shows your name/team (6R76F5N4M8) and there's no red error
   banner. If step 1 registered the App Group/Associated Domains a moment
   ago, you may need to click the small refresh/retry icon next to the
   error once (same "Try Again" as App Groups below — Associated Domains
   doesn't need anything pre-registered in the portal the way an App Group
   ID does, but Xcode still has to regenerate the provisioning profile to
   pick up the new entitlement, and that step can need a manual nudge).
5. Press **Run** (▶). First run on-device: iOS will refuse to launch until
   you trust the developer certificate — **Settings -> General -> VPN &
   Device Management** on the iPhone, tap your Apple ID under "Developer
   App", **Trust**. Then press Run again.
6. This first Run is also what grants your Mac's login keychain the
   codesign "Always Allow" permission that SSH-driven builds need — after
   this, `scripts/mac-build.sh device` should succeed non-interactively too.

### 4. Sign in and test Share from Photos

1. Open the **Family Window** app on your phone — it loads
   https://family.tuppernet.co.uk in-app. Sign in with your real family
   account, same as in a browser.
2. Nothing else to do here — the app watches for the session cookie the
   instant you're signed in and silently mints + stores an upload token in
   the Keychain. There's no visible confirmation of this today (a later
   Profile -> Security screen will show it) — if Share (next step) works,
   it worked.
3. Open **Photos**, pick a photo (or a few, up to 20), tap the **Share**
   icon, and look for **Family Window** in the row of apps. If it's not
   there yet, scroll that row to the end and tap **More**, then toggle
   **Family Window** on — this is standard one-time iOS behaviour for any
   brand-new Share Extension, not specific to this app.
4. Tapping **Family Window** should open the compact sheet: your photo(s)
   as thumbnails, "Who's in it?" with the recent-people grid and search, an
   optional caption, and **Send to the frame**. Tap Send, watch it reach
   "Sent ✓", and check the item shows up for real in the web portal /
   frame shortly after.
5. If it instead says "Open Family Window and sign in first": step 1/2
   above didn't complete — open the app, confirm you're actually signed in
   (not just on the sign-in screen), and try Share again.

### Native Face ID (needs one server-side change, not done by this worker)

Passkeys (`navigator.credentials`/WebAuthn) only work inside a WKWebView
when the app has the Associated Domains entitlement
`webcredentials:family.tuppernet.co.uk` (added in project.yml — step 1
above covers the portal side) **and** the server serves this exact file:

```
GET https://family.tuppernet.co.uk/.well-known/apple-app-site-association
Content-Type: application/json
(no redirect, publicly reachable, no auth required)

{
  "webcredentials": {
    "apps": ["6R76F5N4M8.uk.co.tuppernet.familywindow"]
  }
}
```

Kept deliberately minimal — no `applinks` block, since nothing in this app
currently needs family.tuppernet.co.uk links to open it (the container app
already shows the same content in its own WKWebView regardless); add one
later if that changes. This worker did not add this route — it's server-
side, in `../family-window`, which another worker owns; the Driver is
routing it there.

**Once that route exists:** the existing PWA passkey flow (the Face ID
button and the automatic/conditional attempt on open, `apps/web/src/
screens/SignIn.tsx`) should work inside the app exactly as it does in
Safari, using the same passkeys — nothing else in the web app needs to
change for this.

**WKWebView caveats:**
- iOS fetches and validates the AASA asynchronously (not on every launch,
  and not blocking) — if Face ID still doesn't work the very first time
  you try it right after the route goes live, waiting a minute or two, or
  a device restart, is normal and expected, not a sign of a further bug.
- Unlike the App Group, nothing needs pre-registering in the Developer
  Portal for Associated Domains itself — just the capability ticked
  (step 1) and a provisioning profile that includes it (automatic signing
  handles this; click the Signing & Capabilities refresh/retry icon once
  if it doesn't pick it up immediately, same as the App Groups note in
  step 3).
- This worker confirmed the brown-screen bug (below) is **not** caused by
  the auto-Face-ID attempt hanging without this entitlement — on a brand
  new install there's no remembered passkey yet
  (`apps/web/src/lib/passkeyDevice.ts`'s `getRememberedPasskeyCredentialId`
  returns null), so `SignIn.tsx`'s automatic attempt never runs at all on
  first launch, and the sign-in form itself already renders before that
  effect fires regardless. Once Jon actually sets up a passkey, the AASA
  route above is what makes the automatic attempt behave like Safari
  instead of silently failing.

### 5. Archive, upload to App Store Connect, invite testers

1. Select **Any iOS Device (arm64)** (or your plugged-in iPhone) as the
   destination, scheme **FamilyWindow** — Archive only works for a device
   destination, not Simulator.
2. **Product -> Archive**. Wait for it to finish; the Organizer window
   opens automatically on the new archive.
3. In Organizer, select the archive -> **Distribute App** -> **TestFlight &
   App Store** -> **Upload** -> follow the prompts (automatic signing is
   fine). If App Store Connect doesn't yet have an app record for
   `uk.co.tuppernet.familywindow`, Xcode will offer to create one — accept
   it (or create it yourself first at appstoreconnect.apple.com -> **My
   Apps -> +New App**, matching bundle ID and name "Family Window").
4. Wait for Apple to finish **processing** the build (an email arrives;
   can take anywhere from a few minutes to over an hour) before it's
   selectable in TestFlight.
5. In App Store Connect -> your app -> **TestFlight** tab:
   - **Internal Testing** (what was asked for): internal testers must
     already be **Users and Access** members of your Apple Developer
     account/App Store Connect team with a role that has app access
     (e.g. App Manager, Developer). On an Individual membership, adding
     Kath, Sarah and Sacha as full team members just to test is a bigger
     step than it sounds — worth knowing before you start. Once they're
     added as users (**Users and Access -> +**) and the processed build is
     attached to an Internal Testing group, they get a TestFlight email/
     notification automatically — no extra Beta App Review needed for
     internal testing.
   - **External Testing** (likely simpler for family members): create a
     testing group, add Kath/Sarah/Sacha by email only (no Developer
     account needed on their end), attach the build. External groups
     require one quick **Beta App Review** the first time (usually fast,
     not the full App Store review) before testers can install.
6. Kath/Sarah/Sacha install the **TestFlight** app from the App Store, open
   the invite link/email, and install Family Window through it.

## Stuck brown screen on Jon's real device (investigated 2026-12-18)

Jon built and ran the container app on his real iPhone and got a plain
brown background with nothing rendering (`#201a14` — the PWA's own
dark-mode first-paint colour, meaning the HTML shell loaded and painted,
but the React app never rendered on top of it).

**Could not reproduce in the Simulator**, in either light or dark
appearance, against the real production origin, with the code exactly as
Jon ran it *or* with every fix below already applied. Checked, and ruled
out as the cause:
- Production's served bundle, headers and CSP (`curl -I` against the real
  `/assets/*.js`/`.css`, correct `Content-Type`, nothing WKWebView-hostile
  in the CSP — `script-src 'self'`, `connect-src 'self'`, same-origin
  throughout).
- The automatic Face ID attempt hanging without the Associated Domains
  entitlement (see "Native Face ID" above) — ruled out specifically: it
  can't even start on a fresh install (no remembered passkey yet), and the
  sign-in form already renders before that effect runs regardless of its
  outcome.

This points at something specific to Jon's actual device/network/
provisioning state that the Simulator's environment doesn't share
(real cellular/Wi-Fi path, a content-filtering profile, Low Data Mode,
or similar) rather than a defect in the app or the web bundle that would
affect every install. **No web-app-side fix was identified or requested**
— nothing in `apps/web` needs to change for this.

**What was shipped regardless, since "stuck forever with zero diagnostics"
was itself the real bug, independent of root cause:**
- `WebDiagnostics.swift` + `WebContainerView.swift`: `webView.isInspectable
  = true` (iOS 16.4+, lets Safari's Web Inspector attach directly — Develop
  menu, Mac + phone on the same network/cable) and a `WKUserScript` that
  forwards `window.onerror`, `unhandledrejection` and `console.error` to
  `os_log`, readable over SSH with no device interaction:
  ```
  xcrun simctl spawn booted log stream --level debug --predicate 'subsystem == "uk.co.tuppernet.familywindow"'
  ```
  (swap `simctl spawn booted` for the Console app, filtered to the same
  subsystem, against a real device.)
- `didFailProvisionalNavigation`/`didFail`/`webViewWebContentProcessDidTerminate`
  now all log via `os_log` and recover: a content-process termination
  reloads automatically; a real failure or a ~10s watchdog (nothing
  reached `didFinish`) now shows a friendly native error screen
  (`LoadErrorView.swift`, "Couldn't reach Family Window" + Try again)
  instead of silently hanging forever.
- **If this recurs on Jon's phone with this build installed**: it will no
  longer be a silent blank screen — either the error screen appears within
  ~10s, or (if the page truly never finishes) the splash itself sits for
  up to 8s and then the same error screen. Either way, `os_log` will have
  the real JS/navigation error, readable via Console.app with the phone
  connected, or Safari's Develop menu (`isInspectable`) for the actual
  browser console.

## Splash timing fix (2026-12-18)

First cut (above) faded almost immediately on a real device — fast enough
that Jon never actually saw it. Fixed in `RootView.swift`:
- A minimum **~1.2s** on screen every cold launch, enforced by tracking
  `launchTime` and never dismissing before `minimumSplashDuration` has
  elapsed, regardless of how fast `didFinish` fires. The 8s maximum is
  unchanged.
- **Never shown on warm resume** — `showSplash` only ever goes true ->
  false, nothing re-arms it, and `launchTime`/`onAppear` are tied to this
  View's identity (the single root view of a single-scene app), which
  matches cold-launch only, not scenePhase changes. Verified live:
  backgrounding (launching Safari) then relaunching Family Window showed
  the sign-in page directly, no splash.
- **Reduce Motion**: skips the fade animation (`.transition(.identity)`,
  instant hide) but still waits for the same minimum display — "no fade,
  but still the minimum display" per the brief. Reviewed in code, not
  visually toggled in the Simulator (no documented headless `simctl` way
  to toggle Reduce Motion was found).
- `UILaunchScreen` now matches the SwiftUI overlay exactly:
  `LaunchGlyph.imageset` is a pixel-identical render of the overlay's own
  `Image(systemName: "photo")`, produced headlessly via SwiftUI's
  `ImageRenderer` (`swift <script>.swift` on the Mac, not added to the
  Xcode project — same technique `../lcars-ios` documents for its own
  `LaunchMark`). Found and worked around a real Simulator/iOS launch-
  screen caching quirk while verifying this: after changing the launch
  image, a reinstalled app can still show a stale cached launch-screen
  render until the Simulator itself is rebooted (`simctl shutdown` +
  `simctl boot`) — the same thing `../lcars-ios`'s own README documents
  for a real device ("Jon will likely need to delete and reinstall the
  app, or restart the phone").

## Share Extension: tiles unresponsive + Send never reaching the server (2026-12-18)

Two real bugs, found from live production evidence (two `/me/app-tokens`
mints in the same second; zero upload requests ever reaching the server
despite the sheet opening and loading people) — not reproduced
interactively (no sanctioned way to simulate a real tap), fixed by
reasoning from the evidence plus two well-known, specific defect classes:

- **Double mint** (`SignInBridge.swift`): `cookiesDidChange` can fire more
  than once in quick succession (e.g. the session cookie and another
  cookie landing moments apart during login). The guard flag (`attempted`)
  was only set *inside* the async `getAllCookies` completion closure, so a
  second call arriving before the first one's closure had run still saw
  `attempted == false` and minted a second token. Fixed by setting the
  flag synchronously, before the async call — `cookieStoreDidChange` runs
  on `@MainActor`, so once it's set synchronously no second call can ever
  see the stale value.
- **Tiles not responding to taps** (`ShareSheetView.swift`): every
  custom-styled `Button` whose label ends in `.background()` +
  `.clipShape()` was missing an explicit `.contentShape()` — a well-known
  SwiftUI gotcha where such a label can fail to register taps across its
  full visual area on some SwiftUI/iOS combinations. The one other custom
  button on the same screen with no background/clipShape at all ("+ Add
  '<name>'") worked fine, which is the exact asymmetry Jon reported.
  Added `.contentShape(Rectangle())` (plus `.buttonStyle(.plain)` on
  `PersonTile` specifically) to every affected button, including **Send**
  itself — the same missing modifier on the Send button is the most
  likely reason taps on it never reached the server at all.
- **A second, independent bug in the upload path** (`PendingAttachment.
  swift`): `loadFileRepresentation`'s file URL is only valid *inside* its
  own completion handler (Apple's own documented contract) — the original
  code resumed a continuation with the bare URL and copied the file
  *after* `await` returned, which only "worked" by the accident of
  timing. Under the Share Extension's tighter real-device memory/
  scheduling pressure, the source could plausibly already be gone by the
  time the copy ran, silently failing the whole attachment. Fixed by
  copying synchronously inside the completion handler itself.
- **Diagnostics added throughout** (`ShareDiagnostics.swift`, new): every
  failure path that used to fail silently (`send()` with no token or zero
  attachments, `PendingAttachment.load` failures, zero attachments loaded
  at all) now logs via `os_log` (readable the same way as the container
  app's `WebDiagnostics` — see "Stuck brown screen" above, subsystem
  `uk.co.tuppernet.familywindow.share`) and surfaces real text in the UI
  instead of just sitting there.

**Verified**: the PendingAttachment fix was confirmed by actually
exercising `PendingAttachment.load(from:)` with a real file-backed
`NSItemProvider` (`ShareSheetPreview`'s `FW_PREVIEW_REAL_ITEMPROVIDER=1`)
— every earlier verification pass had only ever constructed
`PendingAttachment` directly, bypassing this code entirely, which is
itself worth knowing. A real photo was also added to the Simulator's
library via `xcrun simctl addmedia` for this pass. The contentShape/
double-mint fixes were verified by code reasoning (the exact mechanism of
each bug and why the fix removes it), not by an interactive re-test — no
sanctioned way exists to simulate a real tap on either the Simulator or a
device.

## Selection feedback + first-cold-launch render detection (2026-12-18)

Two more real-device bugs, reported after the fixes above shipped and
sharing worked for the first time: tapping a people tile gave no visible
confirmation and an extra/wrong person ended up tagged (server evidence:
`people_json` had two people when only one was intended); and the first
cold launch after a fresh install sometimes got stuck on the brown
background, fixed by closing and reopening the app.

**Selection feedback**: couldn't find a definitive logic bug from code
alone — `ShareSheetViewModel.toggle`/`selectedPeople` are correct (now
covered by `FamilyWindowShareTests`, see below) and `PersonTile`'s
`selected` binding was already wired correctly. The most likely real
explanation is that a plain background-colour change alone is too subtle
to register as "confirmed" on a real device at a glance — which is
exactly what the brief asked to fix regardless of root cause:
- `PersonTile` now shows a white-circled accent checkmark badge over the
  top-right corner when selected (not just a fill change), with a
  `UIImpactFeedbackGenerator(style: .light)` haptic on every tap — a
  haptic can't be missed or misread the way a subtle colour change can.
- A **chip row** (`SelectedPeopleChipRow`) now shows exactly who's
  selected, with ✕ to remove, directly above the search field — same
  placement as apps/web's own PeoplePicker.tsx. This is the actual safety
  net against "wrong person tagged": even if a stray tap ever selects an
  unintended person, it's immediately visible and one tap to undo, before
  Send.
- New `FamilyWindowShareTests` target (real `xcodebuild test`, hostless):
  confirms toggling A then B yields exactly `[A, B]`, toggling A twice
  yields `[]`, and selection is keyed by name only (relationship-
  agnostic, matching `Person.id`) — 5 tests, all passing. Proves the
  *data* is correct; a redraw/hit-test issue, if one still exists on a
  specific device, is now outside what this test (or any test) can catch
  — there's no sanctioned way to simulate a real tap to verify that part
  interactively.

**First-cold-launch stuck render**: `didFinish` (WKNavigationDelegate) only
means WebKit's own "the main frame finished loading" — proven
(`WebContainerView.swift`) to be insufficient by itself: it can fire
while the JS app underneath has never painted anything, consistent with
the WebContent process's first-ever spin-up (on a just-installed app)
being slower than normal. Fixed by switching the real "ready" signal from
`didFinish` to a JS-reported "app-rendered" message
(`WebDiagnostics.renderDetectionScript`, polling
`document.querySelector('#root')?.children.length > 0`), with a two-step
watchdog: ~8s without rendering reloads the page silently once; a second
~8s without rendering after that shows the real error screen.

**Could not reproduce the original stuck state** — 4 fresh
uninstall-then-install-then-cold-launch cycles against real production,
in dark mode (the brown colour is the PWA's own dark-mode-only inline
background), all rendered correctly within ~1s. Consistent with the
original "stuck brown screen" task's own finding that the Simulator never
reproduces this family of bug. **Directly verified the new watchdog
mechanism itself works as designed**, independent of reproducing the
original trigger: pointed the app at a local test page serving
`<div id="root"></div>` with no script (a page that loads successfully
but can never render) and confirmed, via `os_log`, the exact sequence —
silent reload at 8s, then the real error screen at ~16s after the second
watchdog — then a screenshot confirming the error screen appeared.

## Native automatic Face ID sign-in (2026-12-18)

Jon: "I still have to tap Sign in with Face ID, then select Passwords
(instead of authenticator). If I am signed out, I just want Face ID to
sign me in automatically." `navigator.credentials.get()` inside a
WKWebView needs a user gesture and shows the system's generic
password-or-passkey chooser — fixed by running the whole passkey
ceremony natively instead, via `ASAuthorizationController`, matched to
an exact contract with worker 504's parallel web-side change
(`apps/web/src/lib/nativeBridge.ts`, confirmed by direct source
comparison — same message types, same handler name, same result
callback shape).

- `NativePasskeyBridge.swift`: injects `window.FamilyWindowNative = {
  version: 1, passkey: true }` at document start, registers a
  `fwNative` message handler.
- `WebContainerView.swift`: on `{type:'signedOut', auto:true}` (posted
  unconditionally by the web side on every mount when the bridge is
  present — it deliberately has no local gate of its own, since native
  is the one that actually knows whether a passkey exists and fails
  silently if not) or `{type:'requestPasskeySignIn'}` (the Face ID
  button), runs `NativePasskeyAuth` — never two ceremonies at once (a
  flood of messages collapses onto whichever is already in flight, the
  "never loop" guard).
- `NativePasskeyAuth.swift`: `POST /auth/passkey/login-options` with an
  explicit `Origin` header (set to whatever `AppConfig.baseURL`
  currently is — production or a local sim override, never
  hardcoded), decodes the challenge, runs
  `ASAuthorizationPlatformPublicKeyCredentialProvider` — `
  .preferImmediatelyAvailableCredentials` for the auto case (straight
  to Face ID, silently fails with no local passkey), plain
  `performRequests()` for the explicit button tap. On success, builds
  the `AuthenticationResponseJSON` (`PasskeyAssertionBuilder`,
  `FamilyWindowShared`) and `POST`s `/auth/passkey/login`, then takes
  the `Set-Cookie` session cookie and applies it directly to the
  WKWebView's own `httpCookieStore` before reloading — which is also
  what makes `SignInBridge` mint the upload token afterwards exactly as
  it already does for an ordinary form sign-in, with no extra code:
  setting the cookie into that same shared store is what
  `cookiesDidChange` reacts to either way.
- `KeychainStore.swift`: a second, separate Keychain item (own
  account, same service/access-group) remembers which credential id
  succeeded last time, narrowing the next auto-attempt's
  `allowedCredentials` the same way the web app's own
  `attemptDirectAutoFaceId` already does server-side.
- `Base64URL.swift`/`PasskeyAssertion.swift` (`FamilyWindowShared`):
  the one pure, OS-independent slice of this feature — base64url
  encode/decode and the exact `AuthenticationResponseJSON` shape the
  server expects. Fully covered by `FamilyWindowShareTests` (10 tests
  total: 5 here, 5 from the earlier selection-logic tests), including
  fixtures with bytes chosen to force both `+`/`-` and `/`/`_`
  substitution and padding removal, and a full `JSONEncoder` ->
  `JSONSerialization` round-trip proving the wire format really
  matches field-for-field, not just the Swift struct's own properties.

**Server-side checks** (brief's own ask — report if origin/CSRF don't
match):
- `POST /auth/passkey/login-options` and `/auth/passkey/login` need no
  CSRF token (confirmed by reading apps/api/src/routes/auth.ts: only
  `/auth/logout` calls `requireCsrf` in that file) — correct, since
  there's no session yet at this point in the flow either way.
- `checkOrigin` only rejects a *present, mismatched* `Origin` — tested
  directly against the local API sim: an `Origin` matching the
  configured `publicOrigin` got a normal `200` with `{options,
  flowId}`; a deliberately wrong one got `403`. Sending the real
  origin explicitly (this worker's choice, matching the brief) is
  unambiguous either way.
- The native `clientDataJSON`'s `origin` field for a platform-provider
  ceremony with a matching Associated Domains entitlement is
  `https://family.tuppernet.co.uk` by Apple's own design (the
  entitlement is what makes the native app's ceremony indistinguishable
  from the website's own, origin-wise) — this wasn't independently
  re-provable without a real device ceremony, but Jon's own prior
  report ("Face ID works" via the WKWebView button, which exercises
  the identical entitlement/domain machinery) is strong indirect
  evidence it already holds.
- Posted a shape-correct-but-fake assertion to the local sim's
  `/auth/passkey/login` (valid `flowId`, exactly `AuthenticationResponseJSON`'s
  field names) and got a clean `401 unknown_credential` — not a 500 or
  a validation error — confirming the wire format this worker's Swift
  code produces parses all the way through the server's zod schema
  into the real credential lookup.
- Live end-to-end evidence: launched the container app against the
  *local* API sim (which already has 504's nativeBridge.ts/SignIn.tsx
  in its build, since both workers share this repo) and watched, via
  `os_log`, the entire round trip fire on its own — the web page
  posted `signedOut`/`auto:true` unprompted, native received it,
  fetched login-options, and attempted the real
  `ASAuthorizationController` ceremony, failing with Apple's own
  expected error for the wrong domain ("Application ... is not
  associated with domain 127.0.0.1" — correct, since the Associated
  Domains entitlement is for `family.tuppernet.co.uk`, not a local
  sim's address). Against real production the same run produced no
  such message at all — because production hasn't been redeployed
  with 504's web change yet, not a native-side problem (confirmed by
  `grep`ping the repo: `nativeBridge.ts` exists in the working tree
  worker 504 is also using).

**Could not do an actual Face ID ceremony headlessly** — no Simulator
automation exists for a real biometric prompt, and this worker has no
device access. Everything short of that biometric moment itself
(bridge injection, message routing, network calls, origin/CSRF,
response-shape parsing, cookie application, upload-token minting) was
verified as above; made robust by design for the part that can't be
exercised: every failure path (cancelled, no credential, network
error, malformed response) is caught and reported back to the page as
`{ok:false, reason}` rather than left to hang, and the web side has its
own independent 20s fallback timeout regardless.

## Native passkey registration + launch-timing diagnostics (2026-12-18)

Two real-device reports, both investigated and fixed in this pass.

### 1. "You don't have any passwords or passkeys saved for this app"

Jon's steps (on `f8b8cb7`): reinstall -> sign in with password ->
Profile -> Security -> set up Face ID -> sign out -> tap "Sign in with
Face ID". Apple's own sheet read "You don't have any passwords or
passkeys saved for this app. You may be able to use one of the
options below" (Scan QR Code / "More from Authenticator…" — Jon has
Microsoft Authenticator installed as an AutoFill/passkey provider).
Server evidence showed `register-options` -> `register-verify` 201
(a passkey really was created, transports `["internal","hybrid"]`),
then five `login-options` calls and no `/auth/passkey/login` — the
native assertion genuinely found nothing.

**Root cause**: registration (Profile -> Security's "Use Face ID to
sign in" button) ran through the web's own `startRegistration()`
(`@simplewebauthn/browser`, i.e. `navigator.credentials.create()`
inside the WKWebView) — confirmed by reading
`apps/web/src/screens/ProfileSecurity.tsx`'s `handleAddPasskey`.
WebKit's own WebAuthn implementation can fulfil that call via
whichever passkey/AutoFill provider the device currently has, which
isn't necessarily iCloud Keychain if a third-party provider (like
Authenticator) is registered — even with the server's own
`authenticatorSelection.authenticatorAttachment: 'platform'`
constraint, since that's advisory, not something the server can force
from outside WebKit's own UI. `ASAuthorizationPlatformPublicKeyCredentialProvider`
(the native *assertion* side, unchanged) only ever talks to iCloud
Keychain — so a passkey created anywhere else is invisible to it by
design, which matches the sheet's own wording exactly ("saved for
this app" + "more from Authenticator…" as the suggested alternative).

**Fix: registration goes native too**, using the same
`ASAuthorizationPlatformPublicKeyCredentialProvider`, which guarantees
the credential lands in iCloud Keychain — the one place the
assertion side can ever find it.

- `NativePasskeyBridge.swift`: `window.FamilyWindowNative` gains
  `passkeyRegister: true`.
- **Web contract** (for worker 504 — Profile -> Security's button,
  when `FamilyWindowNative.passkeyRegister` is true, posts instead of
  calling `startRegistration()` itself):
  ```
  {type:'registerPasskey', csrfToken: '<string>'}
  ```
  `csrfToken` is the page's own already-held token
  (`getCsrfToken()` in `apps/web/src/lib/api.ts`) — native has no
  API-token session at this point, only the WKWebView's session
  cookie, so it needs the page to hand the token over rather than
  fetching its own.
  Native calls back a **new, separate** callback (deliberately not
  `FamilyWindowNativeResult` — that one's wired to `SignIn.tsx`'s
  20s-timeout state machine, not Profile -> Security's):
  ```
  window.FamilyWindowNativeRegisterResult({ok:true})
  window.FamilyWindowNativeRegisterResult({ok:false, reason:'<string>'})
  ```
- `NativePasskeyRegistration.swift`: reads the session cookie straight
  out of the WKWebView's own `httpCookieStore` (same "fw_session"
  lookup `SignInBridge` already does), `POST
  /me/passkeys/register-options` with that cookie + the page-supplied
  CSRF token, runs `createCredentialRegistrationRequest(challenge:name:userID:)`
  (`excludedCredentials` set when available — iOS 17.4+; this app's
  deploymentTarget is 17.0, so this is a best-effort nicety, not load
  bearing, guarded with `#available`), then `POST
  /me/passkeys/register-verify` with the built attestation response,
  and remembers the credential id in the Keychain exactly like a
  successful native sign-in already does.
- `PasskeyRegistration.swift` (`FamilyWindowShared`):
  `PasskeyRegistrationBuilder` — the pure, OS-independent half (base64url
  + exact `RegistrationResponseJSON` shape), covered by a new
  `PasskeyRegistrationTests.swift` (same fixture-and-round-trip pattern
  as the existing `PasskeyAssertionTests`).
- `NativePasskeyErrorReporting.swift`: both ceremonies now log and
  report back the *exact* `NSError` domain/code/localizedDescription,
  not just `String(describing:)`'s often-opaque default. Real bug this
  fixes: the assertion side's `.canceled` branch previously hardcoded
  the bare word `"cancelled"` as the reason sent to the page in *every*
  case — including this exact "no matching credential" scenario, which
  Apple also reports as `.canceled` — making a real, diagnosable
  failure indistinguishable from an actual user tapping Cancel. The
  automatic (`auto:true`) path's reason is deliberately left as plain
  `"cancelled"` still (never shown as an error, by design); the
  explicit button-tap path now gets the full detail.

**Checked, not just assumed:**
- AASA is live in production and correct: `curl`'d
  `https://family.tuppernet.co.uk/.well-known/apple-app-site-association`
  directly — `{"webcredentials":{"apps":["6R76F5N4M8.uk.co.tuppernet.familywindow"]}}`,
  matching `project.yml`'s `DEVELOPMENT_TEAM`/bundle id exactly. AASA
  was never the problem.
- `FamilyWindow.entitlements` (generated from `project.yml`, same
  spec for every build configuration) declares
  `com.apple.developer.associated-domains: webcredentials:family.tuppernet.co.uk` —
  confirmed by reading the generated file directly.
- `FamilyWindowShareTests` (12 tests now: the new registration test
  plus the existing 11) all pass; `FamilyWindow`, `ShareSheetPreview`
  build clean for the simulator with zero warnings.

**Could not do**: `codesign -d --entitlements :- <app>` on an actual
*signed* device build, as asked. `scripts/mac-build.sh device` hit
its own already-documented fallback (`errSecInternalComponent` — no
unlocked login-keychain signing-identity ACL over this SSH session)
and produced only an *unsigned* device-target build (Swift compiles
clean for `arm64-apple-ios17.0`, nothing more proven there). Signed
entitlements on an actual device build need Jon to press Run once
locally in Xcode first (the same one-time step the script already
asks for), after which this worker can re-check over SSH. A real
Face ID ceremony (registration or assertion) also can't be exercised
headlessly at all — no Simulator automation exists for a real
biometric prompt, and this worker has no device access; this is the
same documented boundary as the earlier native-sign-in work.

### 2. First launch sits on the brown background "for ages"

Jon: the PWA's own dark first-paint shows through for a long time on
a real device's first launch, with no splash covering it, until he
kills and reopens the app.

**Root cause, found by inspection (both timers' exact values), not
guessed**: `RootView`'s own `splashMaxDuration` was **8 seconds** —
and `WebContainerView.Coordinator`'s render watchdog *also* times out
at 8 seconds, at which point it starts a deliberately-silent reload
(brief's own original wording: meant to be invisible) and arms a
*second* 8-second watchdog before giving up for real (worst case,
~16s before the error screen appears). `RootView`'s independent timer
forced the splash away at the exact same 8-second mark — i.e. right
as the "invisible" reload began — uncovering the reloading (still
blank/dark) WKWebView for up to another 8+ seconds. On a warm launch
this never shows (everything's fast enough to beat 8s); on a genuinely
slower first-ever cold launch (cold WebContent process spin-up, cold
network, no service worker cache yet) it's a routine, not rare, gap.

**Fix**: raised `splashMaxDuration` to 20s — safely above the
Coordinator's own ~16s worst case — with a comment explaining why 8s
was actively wrong rather than just conservative. It's now a true
last-resort deadlock backstop (every real outcome is already covered
by `onPageReady`/`onLoadFailure`), not a timer expected to fire in
normal operation.

**Second, independent layer of defence**: `WebContainerView`'s
`WKWebView` now has `backgroundColor`/`scrollView.backgroundColor`
set to the same `LaunchBackground` terracotta as the splash and
static launch screen (previously unset — WKWebView's own default is
white). If any transient UIKit/SwiftUI compositing frame ever shows
the webview's own layer through the splash on a real device the way
the simulator can't easily reproduce, what's seen is the same brand
colour, not an unrelated jarring one.

**Instrumentation added** (brief: "find out why the render is so slow
on first launch... Instrument with os_log timestamps for each
phase... keep them in a ring buffer viewable in a hidden debug
screen"):
- `LaunchPhaseLog.swift`: a 50-entry ring buffer of (phase,
  milliseconds-since-launch) pairs, `os_log`'d immediately and kept in
  memory for later inspection. Marked at: `app-init`,
  `rootview-appeared`, `webview-creation-started`, `webview-created`,
  `load-started`, `provisional-navigation-started`,
  `navigation-committed`, `navigation-finished`,
  `watchdog-timeout-silent-reload`, `app-rendered`, `splash-hidden`,
  `splash-max-duration-elapsed`.
- `LaunchPhaseDebugView.swift`: a plain, selectable-text sheet showing
  the ring buffer, reachable by a 1.5s long-press anywhere on
  `RootView` (not just the splash — it's also reachable on the error
  screen, which is exactly when Jon would want to check it). A
  web-side `?fwdebug` route (the brief's other suggested option) would
  need an `apps/web` change, out of this worker's scope.
- Readable live too: `xcrun simctl spawn booted log stream --predicate
  'subsystem == "uk.co.tuppernet.familywindow" AND category ==
  "launch-phase"'`.

**Investigated, not fixed (needs real-device timings to confirm)**:
- Service worker registration (`apps/web/src/main.tsx`): fires on
  `window.addEventListener('load', ...)`, i.e. *after* the page's own
  load event — by which point the render-detection signal (`#root`
  has children) should already have fired. Read directly; unlikely to
  be the direct cause of a slow *first paint* specifically, though a
  cold SW precache fetch competing for bandwidth immediately
  afterwards could still make the whole experience feel slower.
  Flagged to 504 as a nice-to-have, not a proven fix: consider
  skipping `serviceWorker.register` entirely when
  `window.FamilyWindowNative` exists, since the native app has no use
  for an installed service worker's offline/push behaviour anyway (see
  the picker/push work's own native-APNs replacement).
- `SignInBridge`/cookie-observer/Keychain-first-access/`websiteDataStore`
  initialisation: read through; nothing synchronous/blocking found on
  the main thread beyond what was already there.
- **If this still happens after this fix**, the long-press debug sheet
  now gives Jon exact phase timings to send back — this worker cannot
  reproduce a real device's first-ever cold-launch network/WebContent
  timing from here.

## Face ID "no passkeys saved" + first-launch brown screen, with real-device diagnostics (2026-12-18)

### Face ID: root cause found in the production log

Jon's sheet read "You don't have any passwords or passkeys saved for this app", then on a later
build the page showed `cancelled: …AuthorizationError code=1001`. Production evidence
(`journalctl -u fw-api`, read-only):

- 11:03:31Z: `GET /` -> `/me` 401 -> `login-options` -> `passkey/login` **200** -> `GET /` again.
  That trailing page reload is only done by the *native* flow (`applySessionCookie`), so native
  Face ID sign-in **worked** then — association, entitlement and AASA were all fine — and
  `NativePasskeyAuth` saved that credential id in the Keychain as a "hint".
- 11:03:49Z onward: Jon deleted that passkey in Profile -> Security and registered new ones
  (most recently `register-verify` 201 at 12:12:23Z). iCloud Keychain replaces a passkey with the
  same RP + user handle, so the old credential no longer existed on the phone.
- 12:12:28–35Z: three `login-options`, **zero** `passkey/login`. Every native attempt — automatic
  and the explicit button — sent the dead id as `credentialIdHint`; the server narrowed
  `allowCredentials` to it; iOS correctly found nothing matching. Keychain items survive deleting
  the app, so reinstalling never cleared it.

**Fix**: native sign-in is always discoverable (no `allowCredentials`, no hint), the stale
Keychain item is deleted on launch (off the main thread), and registration no longer remembers
ids natively. Also: the `ASAuthorizationController` is retained for the whole ceremony, and
`userVerificationPreference = .required` matches the server.

**Ruled out with evidence**: the Debug build missing the entitlement (`codesign -d --entitlements`
on Jon's own 12:11:06 Xcode device build shows `webcredentials:family.tuppernet.co.uk` and
`6R76F5N4M8.uk.co.tuppernet.familywindow`); association not validated (the 11:03 native success
needs it; an unassociated app gets `1004 … is not associated with domain`, as the Simulator shows
against 127.0.0.1). `?mode=developer` was deliberately **not** added: that entry is only honoured
with Settings -> Developer -> Associated Domains Development switched on, so adding it would
break a build that currently works.

**Third-party providers (Microsoft Authenticator)**: on iOS 17+ `ASAuthorizationPlatformPublicKeyCredentialProvider`
is answered by iCloud Keychain *and* any enabled third-party passkey provider for the RP — the
sheet's "More from Authenticator…" row is exactly that. Nothing more is needed in the request.
`ASAuthorizationPasswordProvider` was not added: Jon's account is an admin (TOTP required), so a
native saved-password sign-in would need its own TOTP step, and on the automatic attempt it could
pop a password sheet on every signed-out open.

**UX**: native now reports `{ok:false, auto, code, reason?, detail}` (see NativePasskeyBridge.swift).
The automatic attempt never shows anything; an explicit tap shows "Face ID isn't set up on this
phone yet — sign in with your password, then set it up in Profile → Security" (or a matching line
for an unlinked passkey / network failure). Profile -> Security now posts `registerPasskey` in the
app (apps/web), so new passkeys are created natively.

### First-launch brown screen

**Found by reading apps/web/src/App.tsx**: while `GET /me` is pending the app renders
`<div><p class="muted">Loading…</p></div>` — a child of `#root`. The render detection counted any
child as "rendered", so the splash lifted at ~1.2s onto that near-invisible placeholder on the
brown `#201a14` first paint, and the watchdog stood down. Any stall from there was a brown
screen with no recovery. Fixed on both sides: the placeholder is marked `data-fw-boot`, which the
detection ignores; `/me` has an 8s timeout + one retry (falls back to the sign-in form).

**Production evidence of a first-launch failure** (12:11:39Z, Jon's first launch after the
12:11:06 install): `GET /` with no following `/api/v1/me`, then a second fresh `GET /` 1.8s
later that loaded normally — the first page died after its HTML arrived, before its JS ran. Why
is still a **hypothesis** (content-process termination fits best); the diagnostics below record
it next time.

**The terracotta band** at the bottom of the sign-in page was the WKWebView's own (terracotta)
background in the bottom safe-area content inset (34pt of 852pt = 4.0%), not the splash sitting
offset. Fixed with `contentInsetAdjustmentBehavior = .never` (the page pads with
`env(safe-area-inset-*)` itself) and the page's own first-paint colour as the web view background.

**Also changed**: the first load waits until the web view is actually in a window
(`WebViewHost.didMoveToWindow`, 1s backstop); a superseded navigation (`NSURLErrorCancelled`,
WebKit 102) no longer shows the error screen; navigation errors before the first render climb the
recovery ladder instead of failing at once (offline still fails at once); the service worker is
never registered inside the app; long-press-for-timings is only on the splash/error screen (it
swallowed long-presses on the page).

**Automatic recovery** (WebContainerView.Coordinator.advanceRecovery): no real screen by ~6s ->
`reloadFromOrigin` (or a fresh load if nothing committed); ~12s -> a brand-new WKWebView; ~20s ->
the error screen. The splash (max 25s) covers all of it. Verified in the Simulator against a page
that loads but never renders: 6446ms reloadFromOrigin, 12753ms fresh web view, ~20s error screen.

### Real-device launch diagnostics

`LaunchDiagnosticsUploader` POSTs LaunchPhaseLog's ring buffer to `POST /api/v1/app-diagnostics`
(unauthenticated, IP rate-limited, 16KB cap, nothing stored) ~20s after every cold launch and at
every recovery step / content-process termination / error screen. It holds phase names, timings,
NSError domains/codes, the page's boot milestones (`js:bundle-executed`, `js:me-request`,
`js:me-ok`/`js:me-failed …`, DOMContentLoaded, load) and JS errors. Read them with:

```
ssh root@192.168.111.232 'journalctl -u fw-api -o cat | grep fw-app-diag'
```

Each line carries `launchId`, `reason`, `firstLaunchAfterInstall`, `model`, `os` and `entries`.

## Native photo picker + native push (APNs) (2026-12-18)

Finishes the WIP in 89f06c4/99a4003. **Native side is complete; both features need worker 504's
web/API half** (contracts below, also in NativePasskeyBridge.swift's header).

### Photo picker
- `pickPhotos` -> `PHPickerViewController` (no Photos permission prompt; it runs out of process),
  images + videos, **ordered** selection (`config.selection = .ordered`: numbered badges, and
  results come back in tap order — not the default, contrary to the WIP comment), max clamped to
  1...20. Each file is copied out inside `loadFileRepresentation`'s handler (ItemProviderFileCopy),
  EXIF day + GPS read on-device (PhotoExif), then registered with `NativeFileSchemeHandler`.
- `fwnative://picked/<id>` (PickedFileScheme builds and parses it; NativeFileSchemeHandler and
  PickedFileScheme now live in FamilyWindowShared so the unit tests compile them): served as an
  `HTTPURLResponse` 200 with `Content-Type`, `Content-Length`, `Access-Control-Allow-Origin: *`,
  streamed in 1MB chunks read off the main thread (the WIP read whole files into memory on the
  main thread); a stopped task is never touched again; a read error fails the fetch rather than
  truncating it. Items that couldn't be copied are counted in `failed`.
- **Verified**: 7 new unit tests (`NativeFileSchemeHandlerTests`: byte-exact 2MB+ multi-chunk
  stream, headers, unknown id, stop mid-stream, clearAll). Simulator, real WKWebView page fetching
  `fwnative://picked/debug-picked` (Debug-only hook `SIMCTL_CHILD_FW_DEBUG_PICKED_BYTES=<n>`):
  with `connect-src 'self' fwnative:` -> `fetch-ok status=200 size=3500000 type=image/jpeg`; with
  today's production `connect-src 'self'` -> `TypeError: Load failed`. So the CSP change is
  required. The test page was http://127.0.0.1 — the https production origin wasn't exercised.
  The picker UI itself needs real taps and wasn't driven.

### Push (APNs)
- Permission is asked once, right after the first real sign-in (unchanged decision), or on the
  page's `{type:'enableNotifications'}`. **New**: `registerForRemoteNotifications` on every
  launch when already authorised (tokens change; the WIP registered only once), the latest token
  is re-sent after every sign-in (one that arrived while signed out is no longer lost), and a tap
  that cold-launches the app is held (`OpenItemNotification.pendingItemId`) until the page has
  rendered, then opened via `window.FamilyWindowNativeOpenItem({itemId})` (fallback: load
  `/?item=<id>`).
- `aps-environment` is now `$(APS_ENVIRONMENT)`: `development` for Debug, `production` for
  Release/Archive/TestFlight (confirmed in the processed .xcent of a Debug and a Release build).
  The app reports the matching `environment` (`sandbox`/`production`) with its token.
- Token POST: `POST /api/v1/me/apns-tokens` with the web view's session cookie + CSRF token
  (CurrentSession.swift).

## Straight to Face ID: device sign-in key (2026-12-18)

Jon: opening the app signed out should show only the Face ID animation and sign him in. The
passkey path always gets iOS's own "Use Passkey" sheet first, and no app can skip it. So after a
normal sign-in the app now holds a **device sign-in key** behind Face ID and trades it for a
session. Server side, migration and threat model: `../family-window` (`routes/deviceSigninKeys.ts`,
`POST /auth/device-signin`, docs/security.md "Device sign-in keys").

- **Minting** (`DeviceSignIn.swift`): when a *new* session cookie appears (web password/TOTP form
  or native passkey — `cookiesDidChange`, not the cookie that was already there at launch) and no
  key is stored, it checks Face ID is usable, then `GET /me` (CSRF) and
  `POST /me/device-signin-keys`. The server only mints from a full sign-in in the last 10 minutes.
- **Storage** (`DeviceSigninKeyStore.swift`): `{keyId, key}` in one Keychain item:
  - `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` + `.biometryCurrentSet`, not synchronizable;
  - in a new **container-app-only** access group, `…familywindow.devicesignin` (project.yml). The
    existing shared group is the Share Extension's too, and is also the app's own
    application-identifier group;
  - the key id sits in `kSecAttrGeneric`, readable without Face ID.
- **Automatic sign-in** (cold launch: the page's `signedOut auto:true`; return to foreground: native
  checks `/me` itself):
  - key present → Face ID only ("Sign in to Family Window") → `POST /auth/device-signin` → the
    same cookie + reload as the passkey path;
  - no key → the existing passkey attempt;
  - cancel or face mismatch → stay on the sign-in page, nothing on top;
  - `device_key_invalid`, Face ID turned off or enrolment changed → delete the key, then the
    passkey attempt;
  - lockout → passkey attempt, key kept.
- **Never straight after a sign-out** (the 14:50:06 bug, `login-options` 70ms after `/auth/logout`).
  `AutoSignInGate` (FamilyWindowShared/DeviceSignInPolicy.swift) allows one attempt per cold
  launch / foreground. A sign-out is recognised two ways:
  - the page's new `{type:'signedOutByUser'}`, posted before `/auth/logout`;
  - the session cookie disappearing, which also covers older web builds.
- **Sign-out keeps the key** (Jon, 2026-12-19, "like banking apps"; `DeviceKeyEvent`). No
  automatic attempt straight after the sign-out; the next cold launch or foreground goes straight
  to Face ID. Face ID is turned off for a phone by removing it in Profile → Security (from this
  phone, the local copy is deleted at once; elsewhere, at the next `device_key_invalid`).
- **Asking for Face ID after sign-in** (real-device fix, 2026-12-19): build 57e550a gated minting
  on `canEvaluatePolicy`, which answered -6 on Jon's phone before the app had ever evaluated a
  policy, so iOS never showed "Allow Face ID?" and no key was ever stored. Now only -7 (no faces)
  and -5 (no passcode) skip (`FaceIDPrecheck`); otherwise the app calls `evaluatePolicy` once
  ("Turn on Face ID to sign in to Family Window next time"), which shows iOS's one-time prompt and
  then Face ID, and mints only after that passes. A "no" isn't asked again this launch
  (`FaceIDEnrolPrompt`); the next launch's sign-in asks again.
- **Face ID switched off for the app** (-6 from `evaluatePolicy`, at the ask or at sign-in): never
  a silent passkey fall-back. A native banner (`FaceIDOffNotice.swift`) says "Face ID is turned off
  for Family Window. Turn it on in Settings › Apps › Family Window › Face ID." with an Open Settings
  button. The key is kept.
- **The offer** (Jon, 2026-12-20: "ask if they want to enable Face ID ... as easy as possible"):
  right after a sign-in (password + code, invite, passkey) on a phone with Face ID and no key, a
  native card (`FaceIDOfferSheet.swift`) asks "Sign in with Face ID next time?". "Turn on Face ID"
  runs the enrol above and shows "Face ID is on ✓"; "Not now" snoozes it on this phone for 30
  days (UserDefaults `fw.faceIdOfferSnoozedUntil`). `FaceIDOfferPolicy` decides: never on a Face ID
  sign-in or with a key stored, once per launch, never over the Face ID notice. Profile → Security
  → "Turn on Face ID for this iPhone" (`{type:'enableFaceIDSignIn'}`) works any time within ~10
  minutes of signing in (the server's mint rule). Marks: `faceid-offer-shown` / `-accepted` /
  `-declined` / `-suppressed reason=…`, `faceid-enrol-from-profile`.
- **"Sign in with Face ID" button**: with a key, Face ID only; the passkey sheet only when there's
  no key, it's invalid, or Face ID changed/locked out. A cancel shows no error.
- **Reinstall**: on `firstLaunchAfterInstall` a leftover key is deleted, and revoked on the server
  after the next sign-in.
- **Diagnostics** (LaunchPhaseLog → server), never the secret:
  - `device-key`, `key-present`, `faceid-start`/`-ok`/`-cancel`/`-fail LAError=N`;
  - `device-signin-ok`/`-failed`, `key-minted`, `key-mint-refused`/`-failed`/`-skipped`,
    `key-store-failed`, `key-deleted reason=…`;
  - `signed-out-by-user`, `signed-out-detected`, `auto-signin-skipped`, `auto-signin-foreground`.
  - `faceid-permission-prompt`, `faceid-permission-result ok|LAError=N`, `faceid-denied-notice-shown`.
- **Tests**: `DeviceSignInPolicyTests` (FamilyWindowShareTests) cover the Face ID outcome mapping,
  `device_key_invalid` detection, the gate (including the sign-out bug), and when to mint. The
  real Face ID prompt and the biometry-gated Keychain read can't run headlessly.

## TestFlight readiness (2026-12-23)

Jon's checklist: **`docs/testflight.md`** (no invites until he says go). What the code side did:
- **Version/build:** `MARKETING_VERSION` 1.0; `CURRENT_PROJECT_VERSION` set by
  `scripts/bump-build.sh` (UTC `YYYYMMDD.HHMM`) before each upload, now actually reaching both
  Info.plists (XcodeGen had been writing a literal `1`).
- **Privacy manifests:** `FamilyWindow/PrivacyInfo.xcprivacy` and
  `FamilyWindowShare/PrivacyInfo.xcprivacy` — UserDefaults (CA92.1 own, 1C8F.1 App Group), file
  timestamp APIs (C617.1, `attributesOfItem` on files in our own container); collected data types
  as sent to the family's own server, all app functionality, no tracking.
- **Release-only behaviour:** `AppConfig`'s base-URL override and `webView.isInspectable` are
  Debug-only; a Release launch clears any stale override.
- **APNs environment:** `ApsEnvironment` reads `aps-environment` from `embedded.mobileprovision`
  (absent on TestFlight/App Store → production; Simulator → sandbox; `#if DEBUG` only if the
  profile can't be read) and sends it with the token. The server (family-window
  `apps/api/src/push/apns.ts`, migration 0023) sends to the matching APNs host.
- **Diagnostics upload:** every mark goes through `DiagnosticsRedaction` (tokens in URLs, cookies,
  bearer headers, JSON secret fields, 32+ hex runs).
- Privacy-policy text for the public page: `docs/privacy-policy-draft.md` (not yet published).

## Photos in share notifications (2026-12-23)

"Kathryn shared a photo" pushes (server: family-window `apps/api/src/push/shareNotify.ts`) carry
`mutable-content: 1` and `imageUrl`, a 15-minute signed link to that one item's thumbnail.
`FamilyWindowNotifications/` is a Notification Service Extension (bundle
`uk.co.tuppernet.familywindow.notifications`, no entitlements) that downloads it with no cookies
and attaches it; `NotificationImagePolicy` (FamilyWindowShared, unit-tested) allows only https
links to our own `/api/v1/push/thumb/`. A failed or slow download delivers the text as sent.
Builds without this extension (TestFlight 20261223.1015) just show the text.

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
