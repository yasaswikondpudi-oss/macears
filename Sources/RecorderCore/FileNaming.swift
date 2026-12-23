import Foundation

public enum FileNaming {
    /// Hour, minute, second and millisecond, like `14-32-07-482`. Dashes,
    /// because macOS doesn't allow colons in file names.
    public static func timeStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        // Rounded to whole milliseconds first, so 7.4819999 s isn't cut down to 481.
        let milliseconds = Int64((date.timeIntervalSinceReferenceDate * 1000).rounded())
        let whole = Date(timeIntervalSinceReferenceDate: Double(milliseconds.flooredDivision(by: 1000)))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: whole)
        return [parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0].map { padded($0, 2) }.joined(separator: "-")
            + "-" + padded(Int(milliseconds - milliseconds.flooredDivision(by: 1000) * 1000), 3)
    }

    /// The automatic name of a new sample: its time, after the user's own text if there is any.
    public static func automaticName(prefix: String, date: Date, timeZone: TimeZone = .current) -> String {
        let stamp = timeStamp(date, timeZone: timeZone)
        let prefix = cleaned(prefix)
        return prefix.isEmpty ? stamp : prefix + " " + stamp
    }

    /// Makes any text usable as a file name, changing as little as possible.
    public static func cleaned(_ name: String) -> String {
        var result = name.unicodeScalars.reduce(into: "") { text, scalar in
            switch scalar {
            case "/", ":", "\\": text.unicodeScalars.append("-")
            case _ where CharacterSet.controlCharacters.contains(scalar): break
            default: text.unicodeScalars.append(scalar)
            }
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading dot would make the file invisible.
        while result.hasPrefix(".") { result.removeFirst() }
        // The file system allows 255 bytes, extension and a possible " 2" included.
        while result.utf8.count > 240 { result.removeLast() }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where to put a file called `name`: adds 2, 3, 4… if that name is taken.
    public static func availableURL(in folder: URL, name: String, fileExtension: String = "wav",
                                    isTaken: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let plain = folder.appendingPathComponent("\(name).\(fileExtension)", isDirectory: false)
        guard isTaken(plain) else { return plain }
        var number = 2
        while true {
            let url = folder.appendingPathComponent("\(name) \(number).\(fileExtension)", isDirectory: false)
            if !isTaken(url) { return url }
            number += 1
        }
    }

    /// Gives a finished sample any name the user typed. Never overwrites another
    /// file, and returns the unchanged URL if nothing usable was typed.
    public static func rename(_ url: URL, to name: String) throws -> URL {
        var name = cleaned(name)
        // Typed along with the name.
        let ending = "." + url.pathExtension
        if name.count > ending.count, name.lowercased().hasSuffix(ending.lowercased()) { name = cleaned(String(name.dropLast(ending.count))) }
        let current = url.deletingPathExtension().lastPathComponent
        guard !name.isEmpty, name != current else { return url }
        let folder = url.deletingLastPathComponent()
        // Mac disks treat "kick" and "Kick" as the same file, so changing only
        // the capitals would look like the name is taken. By the file itself.
        let isSameFile = name.compare(current, options: .caseInsensitive) == .orderedSame
        let target = isSameFile
            ? folder.appendingPathComponent("\(name).\(url.pathExtension)", isDirectory: false)
            : availableURL(in: folder, name: name, fileExtension: url.pathExtension)
        guard Foundation.rename(url.path, target.path) == 0 else {
            throw CocoaError(FileManager.default.fileExists(atPath: url.path) ? .fileWriteNoPermission : .fileNoSuchFile)
        }
        return target
    }

    private static func padded(_ number: Int, _ width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

private extension Int64 {
    func flooredDivision(by divisor: Int64) -> Int64 {
        let quotient = self / divisor
        return self % divisor < 0 ? quotient - 1 : quotient
    }
}
