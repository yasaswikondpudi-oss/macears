# MacEars

Play your keyboard, get finished samples. MacEars listens to one app on your Mac, such as FL Studio, and saves every sound you play as a WAV file of its own. It starts by itself, stops by itself, and never cuts off the beginning.

- **Starts with the key.** It records all the time and keeps the last seconds in memory, so the file can begin 0.2, 0.5 or 1 second *before* the sound. That time is counted back from the sound itself, not from the key. The delay between key and sound never ends up in your sample, and all samples line up.
- **Stops with the silence.** The file ends once it has been absolutely silent for 0.2, 0.5, 1 or 2 seconds.
- **Works with every app**, not just FL Studio. For apps you don't play with a MIDI keyboard, let it start with any sound.
- **Mutes the app if you like.** The app goes quiet on your speakers, the recording doesn't.
- **Names files after the time you played them**: `14-32-07-482.wav` is 14:32, 7 seconds and 482 milliseconds. Click a name in the list to change it to anything you want.

## Install

You need macOS 14.2 or newer. It runs on Apple silicon and Intel Macs.

**Let your Mac build it.** Open the **Terminal** app and paste this line. It builds MacEars, puts it into your Applications folder and opens it:

```bash
git clone https://github.com/yasaswikondpudi-oss/macears ~/macears && ~/macears/scripts/install.sh
```

If your Mac asks to install the command line developer tools, agree, wait until they are installed, and paste the line again. Later, this gets you the newest version:

```bash
git -C ~/macears pull && ~/macears/scripts/install.sh
```

**Or download it**, once there is a finished version on the [releases page](../../releases):

1. Download **MacEars.zip**, open it, and drag **MacEars** into your Applications folder.
2. Open it. macOS says it can't check the app, because it doesn't come from a developer registered with Apple. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**. You need to do this only once.

The first time you click **Start**, macOS asks whether MacEars may record the sound of other apps. Click **Allow**.

## Use

1. Choose the app at the top, for example FL Studio.
2. Click **Start**, go back to FL Studio, and play.
3. Every sound appears in the list. Click its name to rename it, press play to hear it, or drag its waveform into another app.

| Setting | What it does |
| --- | --- |
| Start with | **A MIDI key** records the sound that follows a key and ignores everything else. **Any sound** records whenever the app can be heard. |
| Keep before the sound | How much of the time before the sound is in the file. |
| Stop after silence of | How long it has to be silent before the file ends. That silence stays in the file. |
| Silence means | **Absolute silence** by default. Some instruments and effects leave a faint noise that never ends. MacEars tells you when that happens, and you can pick a level above it. |
| Save as | 16-bit, 24-bit or 32-bit float WAV, and the folder. |
| Name | Text of your own in front of the time, if you want. |

If you play another key while the last sound is still ringing, both go into the same file. To end a file without waiting for silence, press ⌘. (Command and period).

## Good to know

- **Delay.** MacEars adds none, because it only listens. The time between key and sound comes from FL Studio's buffer. The list shows it for every sample, so you can see what changing the buffer does.
- **After an update**, macOS asks for permission again, because it treats a new version as a new app. If it doesn't ask and no sound arrives, open **System Settings → Privacy & Security → Screen & System Audio Recording**, remove MacEars from the list, then click **Start** and allow it again.
- **The first sound after opening an app** can lose its beginning if the app hadn't used any audio before. DAWs aren't affected, because they keep their audio running.
- **A sound that never gets quiet** is saved after ten minutes.

## For developers and AI assistants

[AGENTS.md](AGENTS.md) explains how the code works, what breaks easily, and how to test it.

## Tests

`swift test` checks the recording logic, on a Mac or on Linux. On GitHub's Macs, `scripts/ci/test_app.py` also runs the finished app next to a small stand-in for FL Studio and compares every recorded file with what was played.
