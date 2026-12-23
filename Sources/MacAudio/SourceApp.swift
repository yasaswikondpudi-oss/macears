import AppKit
import CoreAudio

/// The app whose sound is recorded.
public struct SourceApp: Codable, Hashable, Identifiable, Sendable {
    /// Its bundle identifier, or its path if it has none.
    public let id: String
    public let name: String
    public let url: URL

    /// - Parameter url: an `.app` on disk.
    public init(url: URL) {
        id = Bundle(url: url)?.bundleIdentifier ?? url.path
        name = Self.name(of: url)
        self.url = url
    }

    public init?(_ app: NSRunningApplication) {
        guard let url = app.bundleURL ?? app.executableURL else { return nil }
        id = app.bundleIdentifier ?? url.path
        // FL Studio's own process has a technical name. The Finder shows the one people know.
        name = app.bundleURL.map(Self.name) ?? app.localizedName ?? url.lastPathComponent
        self.url = url
    }

    private static func name(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    public var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { ($0.bundleIdentifier ?? $0.bundleURL?.path ?? $0.executableURL?.path) == id }
    }

    public var isFLStudio: Bool {
        [id, name, url.lastPathComponent].contains { $0.localizedCaseInsensitiveContains("FL Studio") || $0.localizedCaseInsensitiveContains("flstudio") }
    }

    /// Everything the app plays sound with. Browsers and some plug-in hosts do
    /// that in helper processes, not in the app itself.
    func audioProcesses() -> [AudioObject] {
        let apps = runningApps
        guard !apps.isEmpty else { return [] }
        let pids = Set(apps.map(\.processIdentifier))
        let folders = Set(apps.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path }).map { $0 + "/" }
        return AudioObject.processes.filter { process in
            guard let pid = process.pid, pid > 0 else { return false }
            if pids.contains(pid) { return true }
            if let responsible = Self.responsiblePID?(pid), pids.contains(responsible) { return true }
            guard let path = Self.executablePath(of: pid) else { return false }
            return folders.contains { path.hasPrefix($0) }
        }
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    /// Tells which app a helper works for. Safari's sound, for example, comes
    /// from a system process that says nothing about Safari in its own name.
    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
        let anyLibrary = UnsafeMutableRawPointer(bitPattern: -2)    // RTLD_DEFAULT
        guard let function = dlsym(anyLibrary, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(function, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}
