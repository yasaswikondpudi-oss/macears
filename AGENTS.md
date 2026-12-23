# MacEars, explained for AI assistants

Read this first if you are an AI (or a person) who needs to understand or change this app. It explains what the app does, how the code works, and what breaks easily. How to install and use the app is in [README.md](README.md).

## What it does

MacEars is a native Mac app (Swift, SwiftUI) for making sample packs. It listens to **one chosen app**, for example FL Studio, and saves every sound that app plays as a WAV file of its own. The user plays a MIDI keyboard, FL Studio makes the sound, MacEars catches it.

This is what the owner asked for. Don't change it unless they ask:

1. Recording **starts by itself** when a MIDI key makes a sound. It can also start with any sound.
2. The beginning is **never cut off**. The app records into memory all the time, and the user chooses how much to keep before the sound: 0, 0.2, 0.5 or 1 second.
3. That time is counted back **from the sound, not from the key**. The delay between key and sound is never in the file, and all samples line up.
4. Recording **stops by itself** after 0.2, 0.5, 1 or 2 seconds of absolute silence.
5. Another key while the sound still rings goes into the **same file**.
6. The recorded app can be **muted** on the speakers and is still recorded.
7. It works with **every app**, not just FL Studio.
8. Files are **named after the time** the sound began, as hour-minute-second-millisecond (`14-32-07-482.wav`). The user can rename a sample to anything.

## How sound travels through the code

```
The recorded app (FL Studio)
   |   macOS "process tap": a live copy of what the app plays, before any volume control
   v
TapSession           a private audio device that contains only the tap
   |   Core Audio's real-time thread (the callback is written in C)
   v
CaptureFIFO          lock-free queue, room for 4 seconds
   |   Recorder empties it every 8 milliseconds
   v
RecorderEngine
   |-- AudioHistory  the last 15 seconds on one timeline, every frame numbered
   |-- TakeDetector  decides where a sample starts and ends  <--- MidiKeyboards (key and time)
   '-- TakeWriter    writes the file, using WavWriter and FileNaming
   |
   v
AppModel  --->  the SwiftUI window
```

In the code, a "take" is one sample while it is being recorded.

## Where everything is

| Folder | What is in it |
| --- | --- |
| `Sources/CaptureFIFO/` | C. The audio callback (`capture_callback`) and the queue. Folds any number of channels to stereo: channels 1, 3, 5… go left, 2, 4, 6… go right, at full level. |
| `Sources/RecorderCore/` | All decisions about samples. No Mac-only code, so it can be tested on Linux too. `RecorderEngine` ties it together. `TakeDetector` finds start and end. `AudioHistory` is the timeline. `LCDScreen` draws the pixel display. Also `WavWriter`, `FileNaming`, `MidiMessages`, `RecorderSettings`. |
| `Sources/MacAudio/` | Everything that talks to macOS about sound and MIDI. `TapSession` is one connection to an app. `AppCapture` keeps that connection alive: it waits for the app, follows it to another audio device, and reconnects. `SourceApp` finds the app's processes. `MidiKeyboards` listens to all keyboards. `Recorder` is the whole recorder without a window. |
| `Sources/MacEars/` | The window. `AppModel` holds all state and saves the settings. `DisplayView` is the green and red display, `SettingsView` the choices, `SampleListView` the list with renaming, `Notice` the one message shown when something needs attention. |
| `Tools/` | Helpers for tests on a Mac, not part of the app. `TestDAW` stands in for FL Studio, with its own virtual MIDI keyboard and exactly known sound. `TapProbe` measures how taps behave. `WindowProbe` clicks and types in the app's window. |
| `Tests/RecorderCoreTests/` | 65 tests of the recording logic. |
| `scripts/` | `install.sh` builds and installs the app. `build-app.sh` only builds it. `check_samples.py` compares recorded files with what `TestDAW` played, bit by bit. `ci/` is for GitHub's Macs. |

## How a sample starts and ends

All of this is in `TakeDetector.swift`. The result depends only on the sound and the keys, never on how the audio was split into blocks.

**Start**
- A sound starts a sample when it gets louder than -80 dB. If the user chose a higher silence level, the limit is twice that level.
- The start is then moved back to the first audible moment of that sound.
- With a MIDI key as the trigger, the sound may come up to 10 seconds after the key, for slow pads. Sounds without a key are ignored.
- If something was already playing when the key was pressed, the sample starts at the key.
- Keys pressed within 50 milliseconds of each other count as one chord.

**End**
- The sample ends when the sound has stayed at or below the silence level for the chosen time. "Absolute silence" means at or below 2^-24, which is half the smallest step of a 24-bit file.
- That closing silence stays in the file. The last 10 milliseconds fade to exactly zero.
- A sound that never gets quiet is saved after 10 minutes.

**File**
- While recording, the file is hidden (`.<UUID>.recording`) in the user's folder. It gets its real name when it is complete.
- A file that already exists is never overwritten: a 2, 3, 4… is added to the name.

## What breaks easily

**The audio thread.** `capture_callback` runs on Core Audio's real-time thread. No memory allocation, locks, logging, Swift or Objective-C in there.

**Time.** Every position is a frame number on one timeline. Audio blocks and MIDI keys both carry the Mac's own clock (`HostClock`), so they can be compared. Holes in the sound are filled with silence of the same length. Don't measure positions with `Date`.

**Permission.** The first time, macOS asks whether MacEars may record other apps.
- The question appears inside `AudioDeviceCreateIOProcID`, which **does not return until it is answered**. Never call it on the main thread.
- If nobody answers for about a minute, Core Audio stops working in this process and only reopening the app helps (`AppCapture.State.needsRelaunch`).
- Without permission a tap looks fine but delivers only silence. `TapSession.hasPermission` finds out by writing the tap's description back, which then fails.
- `Info.plist` must contain `NSAudioCaptureUsageDescription`.

**The tap.** It needs macOS 14.2 or newer and no audio driver.
- The private device must contain only the tap. Adding the real output device would also bring in its microphone.
- Muting uses `.mutedWhenTapped`, so the app gets its sound back even if MacEars crashes.
- Muting, and following the app to new processes, is done on the live tap (`TapSession.update`), so the recording has no gap.
- There are two ways to tap. `.mixdown` is used for devices with up to 2 channels. `.streams` is used for bigger ones, because macOS is reported to lower the level there. That report has not been measured in this project yet.
- After `kAudioHardwarePropertyServiceRestarted`, every device, tap and listener is gone and must be made again.
- Core Audio listeners are plain functions here, not closures, because Swift closures can't be removed again.

**Browsers and plug-in hosts** play their sound from helper processes with other names. `SourceApp.audioProcesses()` finds them by process, by the app they work for, and by their location inside the app.

**Threads.** `AppCapture`, `Recorder` and `MidiKeyboards` each have a queue of their own. `RecorderEngine` is not thread-safe and is only used on `Recorder`'s queue. Everything for the window arrives on the main thread.

**The window.** `AppModel.status` changes about 30 times a second. Only `DisplayView` may read it, or the whole window is redrawn that often.

## Settings and files

The settings are in `UserDefaults` under `local.macears`:

| Key | Values |
| --- | --- |
| `sourcePath` | path of the app to record |
| `isMuted` | true or false |
| `trigger` | `midiKey`, `anySound` |
| `leadIn`, `stopAfter` | seconds |
| `silence` | `absolute`, `minus90`, `minus75`, `minus60`, `minus45` |
| `format` | `int16`, `int24`, `float32` |
| `prefix`, `folderPath` | text in front of the time, and where files go |
| `listensAtLaunch` | only for tests: starts without a click |

Each one can be set for a single launch:

```bash
open -a MacEars --args -trigger anySound -leadIn 1 -listensAtLaunch YES
```

Samples go to `~/Music/MacEars` unless the user chooses another folder. The list in the window is saved in `~/Library/Application Support/MacEars/samples.json`.

## Build, test, debug

```bash
scripts/install.sh                      # build for this Mac, put it into Applications, open it
swift build --product MacEars           # only check that it compiles (Mac only)
swift test --parallel                   # test the recording logic (on a Mac this needs Xcode)
```

What the app is doing right now:

```bash
log stream --predicate 'subsystem == "local.macears"'
```

Make macOS ask for permission again:

```bash
tccutil reset AudioCapture local.macears
```

- `RecorderCore` and its tests also build on Linux. Everything else needs a Mac.
- The project uses Swift 5 language mode and supports macOS 14.2 and newer.
- The app is signed without an Apple developer account. Every new build has a new signature, and a permission given to the old one doesn't count for it. `install.sh` therefore makes macOS forget the old permission, so that it asks again.
- `.github/workflows/build.yml` builds the app on one of GitHub's Macs (started by hand, it can use several kinds), plays known sound through `TestDAW`, Chrome and Safari, and checks every recorded file. The results go to branches called `test-results-…`. If everything passes, it publishes a release.

Before you say that a change works: run the tests, and for anything in `MacAudio` or `MacEars`, build and try it on a real Mac.

## Status on 23 December 2026

- All 65 tests of the recording logic pass on Linux.
- The app builds and opens on a real Mac (macOS 15.8.2, Apple silicon, Swift 6.2.3).
- **Not confirmed yet:** that it records real sound, and that it works with FL Studio. The automatic sound tests have never run, because GitHub has too few Macs for everyone at the moment ([discussion](https://github.com/orgs/community/discussions/211885)).
- Until that is over, a run that gets no Mac within 15 minutes counts as failed, and GitHub may email the owner about it. Put `[skip ci]` into the commit message when a change doesn't need a build.

## Further reading

- Apple: [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)
- [AudioCap](https://github.com/insidegui/AudioCap), a small example of recording one app with a tap
- [A report of taps going silent when a DAW is overloaded](https://obsproject.com/forum/threads/issues-with-audio-recording-daws.194514/), the reason why `Recorder` makes a new connection after two silent keys in a row
