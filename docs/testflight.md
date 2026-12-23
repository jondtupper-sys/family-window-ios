# Family Window on TestFlight — checklist for Jon

Everything here is a click in Apple's own tools; nothing in it needs Terminal. **Nobody is
invited until step 5** — steps 1–4 get a build reviewed by Apple and sitting ready in a group with
no testers in it.

> **The moment invites go out** is when you add an email address to a TestFlight group that has an
> approved build (step 5). Uploading, creating the group, adding the build and submitting for review
> never email anyone.

## 0. Before the first upload (one-time)

- **APNs key for push.** The server only sends to the iPhone app once it has an APNs key. Make it
  at developer.apple.com → Certificates, Identifiers & Profiles → **Keys** → **+** → name "Family
  Window push" → tick **Apple Push Notifications service (APNs)** → **Configure** → Environment
  **Sandbox & Production** → Save → Continue → **Register** → **Download** (`AuthKey_XXXXXXXXXX.p8`,
  downloadable only once) and note the **Key ID**. Give the file and the Key ID to the Driver, who
  installs them on the server (family-window `docs/deploy.md` → "APNs"). Push works for both your
  Xcode install and TestFlight installs with this one key.
- **Push Notifications capability.** The App ID `uk.co.tuppernet.familywindow` must have **Push
  Notifications** ticked (developer.apple.com → Identifiers → the App ID). Xcode's automatic signing
  usually ticks it on its own the first time you Archive.
- **Privacy policy URL.** External TestFlight needs a public privacy-policy link. The Driver has a
  draft (`docs/privacy-policy-draft.md`) to put up at https://family.tuppernet.co.uk/privacy.html;
  wait for that before step 3.
- **Demo account.** Apple's reviewer needs a sign-in. The Driver will give you its username and
  password once it exists; wait for that before step 3.

## 1. Create the app in App Store Connect

1. https://appstoreconnect.apple.com → **Apps** → **+** (top left) → **New App**.
2. **Platforms:** iOS. **Name:** `Family Window` (if Apple says the name is taken, use
   `Family Window – Tupper` — only the store listing changes, the app on the phone still says
   Family Window). **Primary Language:** English (U.K.). **Bundle ID:**
   `uk.co.tuppernet.familywindow` (pick it from the list). **SKU:** `familywindow-ios` (any unique
   text; only you see it). **User Access:** Full Access.
3. **Create**. Nothing else on the App Store tab needs filling in for TestFlight.

## 2. Archive and upload from Xcode

1. On the Mac, open `~/family-window-ios/FamilyWindow.xcodeproj` (the Driver keeps it synced;
   `scripts/mac-build.sh device` regenerates it).
2. **Build number:** each upload needs a higher one. The Driver runs `scripts/bump-build.sh` before
   each upload (it sets a date-time, e.g. `20261223.946`). If you ever upload without that, Xcode
   → click the **FamilyWindow** project → target **FamilyWindow** → **General** → **Identity** →
   **Build**: type a higher number, and do the same on target **FamilyWindowShare** (the two must
   match). Version stays **1.0**.
3. In the toolbar, scheme **FamilyWindow**, destination **Any iOS Device (arm64)**.
4. **Product → Archive.** When it finishes, the **Organizer** window opens on the new archive.
5. **Distribute App** → **App Store Connect** → **Distribute** (on older Xcode: **Upload** →
   **Next**, leave "Upload your app's symbols" and "Manage version and build number" ticked,
   **Automatically manage signing** → **Next** → **Upload**).
   - The **Share Extension** ("FamilyWindowShare") and the **notification extension**
     ("FamilyWindowNotifications", puts the photo into "… shared a photo" notifications) are inside the app — it's uploaded with it; you
     don't do anything separately.
   - If Xcode asks about **signing**, choose **Automatically manage signing** and your team
     (6R76F5N4M8). If it says there's no distribution certificate, let it **create** one. If it
     says a profile is missing the App Group or Push capability, click **Try Again** once.
   - If it asks about **encryption**, there's nothing to answer — the app already declares it only
     uses standard HTTPS.
6. Wait for the email "has completed processing" (minutes, sometimes an hour). The build then shows
   under **TestFlight → iOS builds**.
7. **Check push is production:** TestFlight → click the build → **Build Metadata** → **Entitlements**
   → `aps-environment` should read **production**. (The archive on the Mac says "development" —
   that's normal: Xcode switches it to production when it re-signs for App Store Connect in step 5.)
8. If the build shows **Missing Compliance**, click **Manage** → "None of the algorithms mentioned
   above" → **Save** (shouldn't appear — the app declares this — but that's the answer if it does).

## 3. Test Information and Beta App Review details

App Store Connect → your app → **TestFlight** tab → left sidebar **Test Information**:

- **Beta App Description:** "Family Window is a private app for our family to share photos, videos,
  voice notes and messages with the digital photo frame. Sign in with the account you were invited
  with."
- **Feedback Email:** your own email.
- **Privacy Policy URL:** `https://family.tuppernet.co.uk/privacy.html` (once the Driver has put it up).
- **Beta App Review Information:** contact name, phone, email; **Sign-in required** ticked; the
  **demo account** username/password from the Driver. **Review Notes:** "Private family app; the
  demo account sees a sample family only. Face ID is offered after signing in and can be skipped
  with Not now."
- **Save**.

## 4. A "Family" group with the build, no testers, then submit for review

1. TestFlight tab → sidebar **External Testing** → **+** → group name **Family** → **Create**.
2. In the Family group → **Builds** → **+** → pick the build → **Next**.
3. **What to Test:** "Sign in, send a photo to the frame, record a voice message, and try Face ID
   sign-in." → **Submit for Review**.
4. **Don't add any testers.** Leave the Testers list empty. The status goes to "Waiting for Review",
   then "Approved" (usually within a day). Nothing is sent to anyone.
5. **Later builds:** for an *external* group like Family, add each new build yourself (Family →
   **Builds** → **+**, as in step 2). Usually only the first build of a version needs Apple's full
   review; later ones are approved quickly. (Automatic distribution of every new build is an
   *internal*-group option — internal testers must be members of your developer team, so it
   doesn't suit the family.)

## 5. Later — only when you say go

- **Invite people:** Family group → **Testers** → **+** → **Add New Testers** → their email
  addresses → **Add**. **This is the moment the invite emails go out** (the build is already
  approved). Each person gets an email, installs **TestFlight** from the App Store, taps the link,
  and installs Family Window. *(Mum must not get one before Christmas.)*
- **Or a public link:** Family group → **Public Link** → **Enable** → choose a tester limit → copy the
  link and send it yourself whenever you like. Anyone with the link can join, so keep it private.

## Good to know

- **Builds expire after 90 days.** Testers keep the app until then; upload a new build before it
  runs out (it shows a countdown in TestFlight).
- **New builds reach the group** when you add them to it (step 4.5); testers then get a TestFlight
  notification to update.
- **Their accounts:** each family member signs in with their own Family Window account, made from
  an invite link in Admin, exactly as in the browser. Face ID is offered right after their first
  sign-in.
- **Push notifications** reach TestFlight installs through the production APNs host; your Xcode
  install keeps using sandbox. The server keeps track of which is which per phone.
