#!/usr/bin/env python3
"""Uses the finished app like a person would, on one of GitHub's Macs, and checks
every file it makes. Pictures, samples and reports go to build/results."""
import pathlib, platform, shutil, subprocess, sys, tempfile, time, wave

ROOT = pathlib.Path(__file__).resolve().parents[2]
APP, DAW = ROOT / "build/MacEars.app", ROOT / "build/TestDAW.app"
PROBE = ROOT / ".build/release/WindowProbe"
RESULTS = ROOT / "build/results"
ID = "local.macears"

problems, checkers = [], []


def check(fine, text):
    print(("  ok    " if fine else "  WRONG ") + text, flush=True)
    if not fine: problems.append(text)


def probe(*arguments):
    return subprocess.run([PROBE, *arguments], capture_output=True, text=True, timeout=60)


def wait_for(text, seconds):
    """Waits until something in the window says this. Ends in … if more may follow."""
    wanted = '"' + (text[:-1] if text.endswith("…") else text + '"')
    end = time.time() + seconds
    while wanted not in probe("tree", ID).stdout:
        if time.time() > end: return False
        time.sleep(0.1)
    return True


def picture(name):
    windows = probe("windows", ID).stdout.split()
    if not windows: return check(False, f"there is a window to photograph for {name}")
    subprocess.run(["screencapture", "-x", "-o", f"-l{windows[0]}", RESULTS / f"{name}.png"])


def open_app(name, *options, app=APP, source=DAW, appearance="Light", processor=platform.machine()):
    folder = RESULTS / name
    subprocess.run(["open", "--arch", processor, app, "--args", "-sourcePath", source, "-folderPath", folder,
                    "-AppleInterfaceStyle", appearance, *options], check=True)
    check(wait_for("Samples", 15), "the window opens")
    return folder


def open_daw(name, *options):
    truth = RESULTS / f"{name}.json"
    truth.unlink(missing_ok=True)
    subprocess.run(["open", "-n", DAW, "--args", "--truth", truth, *options], check=True)
    return truth


def finish(truth):
    end = time.time() + 45
    while not truth.exists() and time.time() < end: time.sleep(0.2)
    check(truth.exists(), "the tune was played")
    time.sleep(1)


def quit_app():
    left = probe("quit", ID)
    check(left.returncode == 0, "the app quits by itself " + left.stderr.strip())


def compare(name, truth, *options):
    """Checks the files against what was played. Reads a lot, so not while sound is running."""
    report = open(RESULTS / f"{name}.txt", "w")
    checkers.append((name, subprocess.Popen([sys.executable, ROOT / "scripts/check_samples.py", RESULTS / f"{name}-files", truth, *options],
                                            stdout=report, stderr=subprocess.STDOUT)))


def names(folder): return sorted(p.name for p in folder.glob("*.wav"))


def with_keys():
    """The usual way: a MIDI keyboard, default settings, the app opened first."""
    print("== MIDI keyboard", flush=True)
    folder = open_app("keys", "-listensAtLaunch", "YES")
    check(wait_for("TestDAW isn’t open.", 10), "says that the app to record isn't open")
    picture("keys-1-waiting")
    truth = open_daw("keys")
    check(wait_for("Play a key", 10), "connects as soon as the app is there")
    check(wait_for("Recording", 10), "starts by itself")
    picture("keys-2-recording")
    finish(truth)
    check(wait_for("Play a key", 5), "stops by itself")
    picture("keys-3-samples")
    shutil.copytree(folder, RESULTS / "keys-files")
    compare("keys", truth)

    # Renaming: click on the name, type, press Return.
    oldest = names(folder)[0]
    subprocess.run(["open", APP])
    probe("click", ID, oldest.removesuffix(".wav"))
    time.sleep(0.7)
    picture("keys-4-renaming")
    probe("type", "Deep Pluck 01: C5\\n")
    time.sleep(0.7)
    check("Deep Pluck 01- C5.wav" in names(folder) and oldest not in names(folder), f"a sample can be called anything: {names(folder)}")
    newest = names(folder)[-2]
    probe("click", ID, newest.removesuffix(".wav"))
    time.sleep(0.5)
    probe("type", "oops\\e")
    time.sleep(0.5)
    check(newest in names(folder), "Escape leaves the name alone")
    picture("keys-5-renamed")
    (RESULTS / "window.txt").write_text(probe("tree", ID).stdout)
    quit_app()

    open_app("keys")
    check(wait_for("Deep Pluck 01- C5", 5), "the samples are still listed after opening the app again")
    quit_app()


def with_any_sound():
    """No keyboard needed, the recorded app muted, started with the buttons."""
    print("== Any sound, muted", flush=True)
    truth = open_daw("sound", "--rate", "44100", "--wait", "12")
    folder = open_app("sound", "-trigger", "anySound", "-leadIn", "1", "-stopAfter", "0.2", appearance="Dark")
    picture("sound-1-ready")
    probe("click", ID, "Mute")
    probe("click", ID, "Start")
    check(wait_for("Listening", 8), "starts to listen")
    check(wait_for("Recording", 15), "starts by itself")
    picture("sound-2-recording")
    finish(truth)
    picture("sound-3-samples")
    quit_app()
    shutil.copytree(folder, RESULTS / "sound-files")
    compare("sound", truth, "--trigger", "anySound", "--lead", "1", "--stop", "0.2", "--muted")


def with_big_interface():
    """Outputs 3 and 4 of a device with 16, at 96 kHz, while the Mac's own output is another one.
    Always recorded by the version for Intel Macs, which newer ones can run too."""
    print("== 16 channels, 96 kHz, Intel version", flush=True)
    folder = open_app("interface", "-trigger", "midiKey", "-leadIn", "0.2", "-stopAfter", "1", "-isMuted", "YES", "-listensAtLaunch", "YES",
                      processor="x86_64")
    flags = subprocess.run("ps -o flags= -p $(pgrep -x MacEars)", shell=True, capture_output=True, text=True).stdout.strip()
    check(platform.machine() == "x86_64" or int(flags, 16) & 0x20000, "it really runs as an Intel app")      # P_TRANSLATED
    truth = open_daw("interface", "--device", "BlackHole16ch_UID", "--rate", "96000", "--channel", "2")
    check(wait_for("Recording", 15), "starts by itself")
    finish(truth)
    quit_app()
    shutil.copytree(folder, RESULTS / "interface-files")
    compare("interface", truth, "--lead", "0.2", "--stop", "1", "--muted")


def with_browsers():
    """Their sound comes from helper programs with other names."""
    page = (ROOT / "scripts/ci/tone.html").as_uri()
    chrome = ["--args", "--autoplay-policy=no-user-gesture-required", "--no-first-run", f"--user-data-dir={tempfile.mkdtemp()}", page + "#now"]
    for name, path, identifier, options in [("chrome", "/Applications/Google Chrome.app", "com.google.Chrome", chrome),
                                            ("safari", "/Applications/Safari.app", "com.apple.Safari", [page])]:
        print(f"== {name.capitalize()}", flush=True)
        folder = open_app(name, "-trigger", "anySound", "-leadIn", "0.2", "-isMuted", "YES", "-listensAtLaunch", "YES", source=path)
        subprocess.run(["open", "-a", path, *options], check=True)
        if name == "safari":
            for _ in range(50):
                if probe("click", identifier, "Play the tone").returncode == 0: break
                time.sleep(0.2)
        check(wait_for("Recording", 15), "starts by itself")
        check(wait_for("Listening", 10), "stops by itself")
        picture(name)
        quit_app()
        probe("quit", identifier)
        files = sorted(folder.glob("*.wav"))
        check(len(files) == 1, f"one file for one tone: {names(folder)}")
        for file in files:
            total, before, sound, peak = measure(file)
            check(abs(before - 0.2) < 0.005 and abs(sound - 1) < 0.01 and abs(total - 1.7) < 0.015 and abs(peak - 0.5) < 0.01,
                  f"{before:.4f} s before the tone, {sound:.4f} s of it, {total:.4f} s in all, level {peak:.4f}")


def measure(path):
    """Seconds in all, before the sound and of it, and the loudest level."""
    with wave.open(str(path)) as file: rate, data = file.getframerate(), file.readframes(file.getnframes())
    left = [int.from_bytes(data[i:i + 3], "little", signed=True) / (1 << 23) for i in range(0, len(data), 6)]
    loud = [i for i, level in enumerate(left) if abs(level) > 1e-4] or [0]
    return len(left) / rate, loud[0] / rate, (loud[-1] - loud[0]) / rate, max(map(abs, left))


def permission():
    """Denied, asked for the first time, and after an update of the app."""
    print("== Permission", flush=True)
    listening = ("denied", "-listensAtLaunch", "YES")
    subprocess.run([ROOT / "scripts/ci/prepare-mac.sh", "permissions", "0"], stdout=subprocess.DEVNULL)
    open_daw("denied", "--wait", "40")
    open_app(*listening)
    check(wait_for("No permission", 10), "says when macOS doesn't allow recording")
    picture("permission-1-denied")
    quit_app()

    subprocess.run(["tccutil", "reset", "AudioCapture", ID])
    open_app(*listening)
    check(wait_for("macOS is asking…", 10), "macOS asks for permission the first time")
    time.sleep(1)
    subprocess.run(["screencapture", "-x", RESULTS / "permission-2-question.png"])
    dialog = "com.apple.UserNotificationCenter"
    (RESULTS / "question.txt").write_text(probe("tree", dialog).stdout)
    probe("click", dialog, "Allow")
    check(wait_for("Play a key", 10), "listens as soon as the answer is Allow")
    quit_app()

    # Any change to the app gives it a new signature, as an update does.
    update = ROOT / "build/update/MacEars.app"
    shutil.copytree(APP, update, dirs_exist_ok=True)
    subprocess.run(["plutil", "-replace", "CFBundleVersion", "-string", "99", update / "Contents/Info.plist"], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", update], check=True, capture_output=True)
    open_app(*listening, app=update)
    outcomes = {"Play a key": "still allowed", "macOS is asking…": "macOS asks again", "No permission": "denied without a question"}
    print("  note  after an update: " + next((meaning for text, meaning in outcomes.items() if wait_for(text, 4)), "nothing happens"), flush=True)
    subprocess.run(["screencapture", "-x", RESULTS / "permission-3-update.png"])
    quit_app()


if __name__ == "__main__":
    subprocess.run(["defaults", "delete", ID], capture_output=True)
    for scenario in (with_keys, with_any_sound, with_big_interface, with_browsers, permission):
        try:
            scenario()
        except Exception as error:
            check(False, f"{scenario.__name__} stopped: {error!r}")
            probe("quit", ID)
        subprocess.run(["pkill", "-x", "TestDAW"])

    for name, checker in checkers:
        print(f"== Files of “{name}”", flush=True)
        code = checker.wait()
        print((RESULTS / f"{name}.txt").read_text(), flush=True)
        if code: problems.append(f"files of {name}")
        else: shutil.rmtree(RESULTS / f"{name}-files")
        shutil.rmtree(RESULTS / name)

    with open(RESULTS / "app-log.txt", "w") as log:
        subprocess.run(["log", "show", "--last", "6m", "--style", "compact", "--predicate", f'subsystem == "{ID}"'], stdout=log, timeout=90)
    for crash in pathlib.Path.home().glob("Library/Logs/DiagnosticReports/*"):
        if crash.name.startswith(("MacEars", "TestDAW", "TapProbe")):
            shutil.copy(crash, RESULTS)
            check(False, f"nothing crashed, but there is {crash.name}")

    print("ALL GOOD" if not problems else f"{len(problems)} PROBLEMS: " + "; ".join(problems))
    sys.exit(1 if problems else 0)
