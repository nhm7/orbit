import Foundation
#if canImport(Darwin)
import Darwin
private func posixOpen(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 { Darwin.open(path, flags, mode) }
private func posixWrite(_ fd: Int32, _ buf: UnsafeRawPointer, _ count: Int) -> Int { Darwin.write(fd, buf, count) }
private func posixFsync(_ fd: Int32) -> Int32 { Darwin.fsync(fd) }
private func posixClose(_ fd: Int32) -> Int32 { Darwin.close(fd) }
private func posixUnlink(_ path: String) -> Int32 { Darwin.unlink(path) }
private func posixRename(_ src: String, _ dst: String) -> Int32 { Darwin.rename(src, dst) }
#elseif canImport(Glibc)
import Glibc
private func posixOpen(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 { Glibc.open(path, flags, mode) }
private func posixWrite(_ fd: Int32, _ buf: UnsafeRawPointer, _ count: Int) -> Int { Glibc.write(fd, buf, count) }
private func posixFsync(_ fd: Int32) -> Int32 { Glibc.fsync(fd) }
private func posixClose(_ fd: Int32) -> Int32 { Glibc.close(fd) }
private func posixUnlink(_ path: String) -> Int32 { Glibc.unlink(path) }
private func posixRename(_ src: String, _ dst: String) -> Int32 { Glibc.rename(src, dst) }
#endif

/// Cross-platform helpers for private `0o600` atomic writes, deduplicating corrupt-file backups,
/// and strict RFC 3339 JSON coders shared by `ConfigStore` and `SyncManifest`.
public enum PrivateFileIO {
    /// Returns a `JSONDecoder` enforcing strict RFC 3339 dates via `DriveHelpers.parseRFC3339`.
    public static func makeRFC3339Decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let parsed = DriveHelpers.parseRFC3339(raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid RFC 3339 date: \(raw)"
                )
            }
            return parsed
        }
        return decoder
    }

    /// Returns a `JSONEncoder` encoding dates as strict UTC RFC 3339 with sorted keys.
    public static func makeRFC3339Encoder(prettyPrinted: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(DriveHelpers.formatRFC3339(date))
        }
        return encoder
    }

    /// Ensures `dir` exists, is not a symbolic link, and has `0o700` permissions when POSIX modes apply.
    public static func ensurePrivateDirectory(at dir: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attrs = try fm.attributesOfItem(atPath: dir.path)
            guard attrs[.type] as? FileAttributeType != .typeSymbolicLink else {
                return false
            }
            if let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue, (mode & 0o777) != 0o700 {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            }
            return true
        } catch {
            return false
        }
    }

    /// Atomically writes `data` to `destination` with `0o600` permissions using
    /// `O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC`, `fsync`, and `rename`.
    @discardableResult
    public static func writeFileAtomically(_ data: Data, to destination: URL) -> Bool {
        let dir = destination.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = posixOpen(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { return false }
        let wroteAll: Bool = data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var total = 0
            while total < rawBuffer.count {
                let n = posixWrite(fd, base.advanced(by: total), rawBuffer.count - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                total += n
            }
            return true
        }
        let synced = wroteAll && (posixFsync(fd) == 0)
        let closed = posixClose(fd) == 0
        guard synced && closed else {
            _ = posixUnlink(tempURL.path)
            return false
        }
        if posixRename(tempURL.path, destination.path) != 0 {
            _ = posixUnlink(tempURL.path)
            return false
        }
        return true
    }

    /// Saves a private (`0o600`) backup of an unreadable/corrupt file atomically next to `url`,
    /// deduplicating identical contents against existing `<name>.*.bak` files.
    /// Returns the backup URL relative to `dir` (so `lastPathComponent` matches callers).
    public static func backupCorruptFile(at url: URL, data existingData: Data? = nil) -> URL? {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        guard ensurePrivateDirectory(at: dir) else { return nil }
        guard let data = existingData ?? (try? Data(contentsOf: url)) else { return nil }

        let prefix = url.lastPathComponent + "."
        if let existing = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for candidate in existing where candidate.lastPathComponent.hasPrefix(prefix) && candidate.pathExtension == "bak" {
                if let candidateAttrs = try? fm.attributesOfItem(atPath: candidate.path),
                   candidateAttrs[.type] as? FileAttributeType == .typeRegular,
                   let candidateData = try? Data(contentsOf: candidate),
                   candidateData == data {
                    return dir.appendingPathComponent(candidate.lastPathComponent)
                }
            }
        }

        var backupURL = dir.appendingPathComponent(url.lastPathComponent + ".bak")
        if fm.fileExists(atPath: backupURL.path) {
            let stamp = DriveHelpers.formatRFC3339(Date()).replacingOccurrences(of: ":", with: "-")
            backupURL = dir.appendingPathComponent("\(url.lastPathComponent).\(stamp)-\(UUID().uuidString.prefix(8)).bak")
        }
        guard writeFileAtomically(data, to: backupURL) else { return nil }
        return backupURL
    }
}
