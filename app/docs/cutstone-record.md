# cutstone record: building this fork for your own App Store app

This fork ships to TestFlight as **cutstone record** (bundle ID `com.patrickpolzin.cutstone.record`,
App Store Connect app `6830999633`) instead of as Omi. The app talks only to a backend you run;
Omi's cloud accepts only Omi's own sign-ins.

| Piece | Value |
|---|---|
| App | `com.patrickpolzin.cutstone.record` |
| Battery widget | `com.patrickpolzin.cutstone.record.widget` |
| Watch app | `com.patrickpolzin.cutstone.record.watchapp` |
| Dev build (local) | `com.patrickpolzin.cutstone.record.dev` |
| Shared app group | `group.com.patrickpolzin.cutstone.record` |
| Codemagic workflow | `ios-cutstone-record` in `codemagic.yaml` |

## 1. Apple Developer account

In Certificates, Identifiers & Profiles:

1. Register the app group `group.com.patrickpolzin.cutstone.record`.
2. Edit the App ID `com.patrickpolzin.cutstone.record` (it exists already, from the earlier build) and
   enable **App Groups** (with the group above), **Push Notifications**, **Sign in with Apple**,
   **HealthKit**, **Access Wi-Fi Information**, **Hotspot** and **Associated Domains**.
3. Register `com.patrickpolzin.cutstone.record.widget` with **App Groups** (same group), and
   `com.patrickpolzin.cutstone.record.watchapp`.

## 2. Firebase

Sign-in, push notifications and crash reports go through Firebase. Your backend uses the same
project for its database and file storage.

1. At console.firebase.google.com, create a project (for example `cutstone-record`).
2. Upgrade it to the **Blaze** plan. Cloud Storage requires it; usage within the free allowances
   costs nothing.
3. Add an iOS app with bundle ID `com.patrickpolzin.cutstone.record` and download
   `GoogleService-Info.plist`.
4. Enable **Authentication** with the **Apple** and **Google** providers, and create a
   **Firestore** database.
5. Done for project `cutstone-record` (Dec 10, 2026). Its plist is
   `app/setup/cutstone-record-firebase/GoogleService-Info.plist`, with the matching Dart options in
   `firebase_options_prod.dart` beside it. The Codemagic workflow runs
   `scripts/install_cutstone_record_firebase_config.sh`, which puts both over Omi's prod files from
   `setup/release-firebase/` (left unchanged for Omi's own workflows). If you re-download the plist,
   replace it there, update the Dart options, the `GOOGLE_REVERSE_CLIENT_ID` lines in
   `app/ios/Flutter/prod*.xcconfig` and the production profile's `firebaseProjectId` in
   `lib/env/environment_profile.dart`. The plist holds no secrets.

The backend needs a service-account key for the same project; that key is a secret and never goes
in this repository.

## 3. Codemagic

1. Add this fork as an app in Codemagic.
2. Team settings → Integrations → Developer Portal: add an App Store Connect API key and name it
   `cutstone_record`. Create the key in App Store Connect → Users and Access → Integrations.
3. Code signing identities: generate or upload an Apple Distribution certificate, then fetch the
   App Store profiles for the three bundle IDs above.
4. Environment variables: create a group `cutstone_record` with `CUTSTONE_API_BASE_URL`, the HTTPS
   address of your backend (for example `https://<machine>.<tailnet>.ts.net/`). The app treats
   this address as the one backend it may talk to: at launch it accepts only this `https://`
   address and stops on any other.
5. Start the **cutstone record to TestFlight** workflow. It numbers the build one above the latest
   TestFlight build and submits it to TestFlight.

## What the app shows

The app is always written **cutstone record**, in lowercase: the home-screen name, Siri, widgets,
notifications, permission prompts and every screen in all 49 languages. The words "Omi" remain
only where the app talks to the backend or to Omi hardware (network headers, device model names
and internal identifiers), which users do not see. The typeface is still the system font.

The assistant in chat, notifications and voice replies is called **memo**, also lowercase.

### Look

Pages sit on a stone backdrop: cleft slate in dark mode, limestone in light mode, crossed by
black metal rails (`assets/images/stone_slate.jpg`, `stone_limestone.jpg`). Cards, settings
groups, chat replies and transcript lines are frosted glass with a lit top edge. Primary buttons,
the Review count and the Memories add button are cut from turquoise and lapis marble
(`cutstone_gem.jpg`); the selected tab carries a turquoise-to-lapis underline. The record button is
a dark stone orb in a turquoise ring that glows brighter while recording. Chat shows the cutstone
mark (`cutstone_mark.png`, from the app icon) in its header and beside memo's name. The pieces live
in `lib/ui/components/omi_stone.dart`; the colours in `lib/ui/omi_tokens.dart`. Dialogs and sheets
keep solid surfaces.

### Data & Privacy

The consent screen says that conversations are stored on the user's cutstone record server, that
recordings are transcribed on the phone unless cloud transcription is turned on, and that memo
reads transcripts through Maple AI to write summaries, find tasks and answer questions.

## No paywall

cutstone record has no paywall, trial or upgrade prompt. The app hides every plan and upgrade
screen when it is built with `OMI_NO_PAYWALL` on, which is the default; build with
`--dart-define=OMI_NO_PAYWALL=false` to bring them back. The backend lifts every plan limit
(transcription minutes, chat questions, memories) for all accounts while its `OMI_NO_PAYWALL`
environment variable is unset or `true`. Set it to `false` there to restore plan limits.
