import Foundation

/// Metadata used to detect a file replacement or edit between a scan and a transfer.
public struct SyncFileSnapshot: Equatable, Sendable {
    public let modified: Date
    public let size: UInt64
    public let inode: UInt64
    public let device: UInt64

    public enum CaptureError: Error, LocalizedError {
        case notRegularFile
        case missingMetadata

        public var errorDescription: String? {
            switch self {
            case .notRegularFile: return "Path is not a regular file."
            case .missingMetadata: return "File metadata is incomplete."
            }
        }
    }

    public static func capture(_ url: URL) throws -> SyncFileSnapshot? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            let nsError = error as NSError
            let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            let enoent = Int(POSIXError.ENOENT.rawValue)
            if (nsError.domain == NSCocoaErrorDomain && (nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError)) ||
                (nsError.domain == NSPOSIXErrorDomain && nsError.code == enoent) ||
                (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == enoent) {
                return nil
            }
            throw error
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CaptureError.notRegularFile
        }
        guard let modified = attributes[.modificationDate] as? Date,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value else {
            throw CaptureError.missingMetadata
        }
        return SyncFileSnapshot(modified: modified, size: size, inode: inode, device: device)
    }
}
