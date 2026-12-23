// Uses the app's window like a person would, for the tests on GitHub's Macs. Not part of the app.
//
//   WindowProbe output <device UID>       waits for an audio device and makes it the default output
//   WindowProbe windows <bundle id>       prints the numbers of an app's windows, for screenshots
//   WindowProbe tree <bundle id>          prints everything VoiceOver finds in them
//   WindowProbe click <bundle id> <text>  clicks on the first thing with exactly this text
//   WindowProbe type <text>               types it on the keyboard. \n is Return, \e is Escape
//   WindowProbe quit <bundle id>          asks an app to quit and waits until it has
import AppKit
import CoreAudio
import MacAudio

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data("WindowProbe: \(message)\n".utf8))
    exit(1)
}

func apps(_ id: String) -> [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id) }

// MARK: - What is in a window

struct Item {
    var depth: Int
    var role: String
    var texts: [String]
    var frame: CGRect
}

func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}

func frame(of element: AXUIElement) -> CGRect {
    var frame = CGRect.zero
    if let position = read(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID() {
        AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin)
    }
    if let size = read(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() {
        AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
    }
    return frame
}

func items(in element: AXUIElement, depth: Int = 0) -> [Item] {
    let role = read(element, kAXRoleAttribute) as? String ?? "?"
    guard role != kAXMenuBarRole else { return [] }
    let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
        .compactMap { read(element, $0) }.map { ($0 as? String) ?? (($0 as? NSNumber).map(\.stringValue) ?? "") }.filter { !$0.isEmpty }
    let children = read(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    return [Item(depth: depth, role: role, texts: texts, frame: frame(of: element))]
        + (depth < 30 ? children.flatMap { items(in: $0, depth: depth + 1) } : [])
}

func items(in app: String) -> [Item] {
    guard AXIsProcessTrusted() else { stop("not allowed to look at other apps") }
    return apps(app).flatMap { items(in: AXUIElementCreateApplication($0.processIdentifier)) }
}

// MARK: - Mouse and keyboard

func click(_ point: CGPoint) {
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: type == .mouseMoved ? 0 : 1)
        event?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}

func type(_ text: String) {
    for character in text.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\e", with: "\u{1B}") {
        let key: CGKeyCode = switch character { case "\n": 36; case "\u{1B}": 53; default: 0 }
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: isDown)
            if key == 0 { event?.keyboardSetUnicodeString(stringLength: character.utf16.count, unicodeString: Array(character.utf16)) }
            event?.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
}

// MARK: - Commands

let arguments = CommandLine.arguments + ["", "", ""]
let (command, first, second) = (arguments[1], arguments[2], arguments[3])

switch command {
case "output":
    for _ in 0..<300 {
        if let device = AudioObject.devices.first(where: { $0.deviceUID == first }) {
            AudioObject.system.set(kAudioHardwarePropertyDefaultOutputDevice, to: device.id)
            AudioObject.system.set(kAudioHardwarePropertyDefaultSystemOutputDevice, to: device.id)
            if AudioObject.defaultOutput == device { exit(0) }
        }
        usleep(200_000)
    }
    stop("no device \(first), only \(AudioObject.devices.map { "\($0.name) '\($0.deviceUID ?? "")'" })")

case "windows":
    let pids = Set(apps(first).map(\.processIdentifier))
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows where pids.contains(window[kCGWindowOwnerPID as String] as? pid_t ?? 0) {
        print(window[kCGWindowNumber as String] as? Int ?? 0)
    }

case "tree":
    for item in items(in: first) {
        let frame = item.frame.integral
        print(String(repeating: "  ", count: item.depth) + item.role, item.texts,
              "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))")
    }

case "click":
    guard let item = items(in: first).first(where: { $0.texts.contains(second) && !$0.frame.isEmpty }) else { stop("nothing says “\(second)”") }
    click(CGPoint(x: item.frame.midX, y: item.frame.midY))

case "type": type(first)

case "quit":
    let running = apps(first)
    running.forEach { $0.terminate() }
    for _ in 0..<100 where running.contains(where: { !$0.isTerminated }) { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    let survivors = running.filter { !$0.isTerminated }
    survivors.forEach { $0.forceTerminate() }
    if running.isEmpty { stop("\(first) wasn’t running any more") }
    if !survivors.isEmpty { stop("\(first) didn’t quit by itself") }

default: stop("unknown command \(command)")
}
