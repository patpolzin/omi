# Phone On-Device-First Transcription Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** With the build switch `OMI_ON_DEVICE_FIRST` on, no raw audio leaves the phone for Omi's speech service: live capture is transcribed on the phone, and stored recordings are transcribed by the phone's background transcriber.

**Architecture:** One switch (`OnDeviceFirst.enabled`) feeds the seams that already exist. `SttModeResolver` treats the plan allowance as `on_device`. `LocalSttCustody` answers the two custody questions the rest of the app asks: may Omi's speech service receive raw audio, and how is an imported recording admitted. The background transcriber's gate and default follow the switch, and one rule decides which phone-only recordings it owns.

**Tech Stack:** Flutter/Dart, `flutter_test`. No new packages, no new strings.

**Spec:** `.github/agent-docs/superpowers/specs/2026-12-09-private-ai-stack-design.md`, sections 2 and 3.

## Global Constraints

- `OMI_ON_DEVICE_FIRST` is a dart-define, default `true`. With it off, behavior is identical to upstream.
- `app/lib` files over 1500 lines may not grow: `local_wal_sync.dart` and `capture_controller.dart` take net-zero edits only.
- `dart format --line-length 120`. No hand edits to ARB or generated files.
- Tests are hermetic. The suite pins the switch off in `flutter_test_config.dart`; a test that wants it on sets `OnDeviceFirst.debugOverride = true` and restores `false`.

## Audio routes and how each is closed

| Route to Omi's speech service | Closed by |
|---|---|
| Live `/v4/listen` socket | `SttModeResolver`: allowance forced to `on_device`; not ready means blocked |
| Native background streamer (Background Mode) | `LocalSttCustody.managedSpeechAllowed` in `_nativeOmiRawAudioAllowed` |
| Upload of live safety copies | existing: the resolver's decision sets `LocalSttCustody.selectedLocalRoute`, which marks them phone-only |
| Upload of pendant storage, native batch files | `LocalSttCustody.admitImported` in `addExternalWal`, the one admission seam |

A custom speech provider the user configured is still honored, including its own raw-audio setting.

## Which recordings the background transcriber owns

Base filter (unchanged): phone-only, on disk, status `miss`, no on-device conversation yet.

With the switch on, a recording made during a live session (`recordingSessionId != null`) belongs to that session's on-phone speech route until the session settles it. The transcriber takes it only when one of these holds:

1. the session judged it uncovered (`keptForTranscriptRecovery`);
2. overflow is active, so no live route is transcribing (upstream behavior);
3. its session is over (`recordingSessionId` differs from the active one) and it ended more than `OnDeviceTuning.liveSessionGrace` (15 minutes) ago. This rescues audio captured while the engine was not ready, and audio from a session that ended without a verdict.

A recording with no `recordingSessionId` (pendant storage, native batch file) is always taken.

Residual risk, accepted: rule 3 can transcribe audio a second time when a live session died after sending its transcript but before its verdict. The alternative is audio that is never transcribed.

## Tasks

### Task 1: The switch
**Files:** Create `app/lib/env/on_device_first.dart`, `app/test/flutter_test_config.dart`, `app/integration_test/flutter_test_config.dart`. Test: `app/test/unit/on_device_first_test.dart`.
- [ ] Test: `OnDeviceFirst.enabled` follows `debugOverride`; the suite default is off.
- [ ] Implement, run, commit.

### Task 2: Resolver
**Files:** Modify `app/lib/services/capture/stt_mode_resolver.dart`.
- [ ] Tests: switch on + allowance `managed` + ready → `onDevice`, reason `on_device_first`; not ready → `blocked` with `allowanceOnDevice`; allowance `blocked` → still `onDevice`; explicit custom provider → `honorCustom`; `decide` reads readiness and never the allowance reader.
- [ ] Add `onDeviceFirstReader`; in `decide`, when on, use `flag = true` and `onDeviceFirstAllowance`.

### Task 3: Custody
**Files:** Modify `app/lib/services/capture/local_stt_custody.dart`, `capture_controller.dart` (`_nativeOmiRawAudioAllowed`, net zero), `local_wal_sync.dart` (`addExternalWal`, net zero).
- [ ] Tests: `managedSpeechAllowed` is the switch's inverse; `admitImported` marks `onDeviceOnly` and `capturedOnDeviceOnly` with the switch on and runs the legacy repair with it off; a marked recording survives `Wal.fromJson`; `addExternalWal` leaves the recording ineligible for upload.

### Task 4: Background transcriber
**Files:** Modify `app/lib/services/experiments/on_device_overflow_gate.dart`, `app/lib/services/on_device/on_device_settings.dart`, `on_device_tuning.dart`, `on_device_runner.dart`, `app/lib/services/wals/on_device_prepared_upload.dart`.
- [ ] Tests: gate reads true with the switch on even when the remote flag is off; settings default to enabled; the ownership rule, case by case; the runner skips a recording of the active live session and transcribes an imported one.
- [ ] `runner.run` takes its pending list from `sync.onDeviceRunnerPending`. Provenance reason under the switch is `savingLiveHours`.

### Task 5: Verify
- [ ] `flutter analyze` on touched files, the new tests, the existing resolver, runner and custody tests, then `bash test.sh` for the affected directories.
