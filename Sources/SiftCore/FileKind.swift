/// What a single file is, judged by its extension.
public enum FileKind: Int, CaseIterable, Sendable {
    case video, image, audio, document, archive, other

    /// Extension → kind, keyed by the lowercased extension packed into a UInt64
    /// so classifying a file never allocates a String.
    private static let table: [UInt64: FileKind] = {
        var table: [UInt64: FileKind] = [:]
        let groups: [(FileKind, String)] = [
            (.video, "mp4 mov m4v mkv avi wmv flv webm mpg mpeg 3gp mts m2ts mxf braw r3d"),
            (.image, "jpg jpeg png gif heic heif tif tiff bmp webp raw cr2 cr3 nef arw dng raf orf rw2 psd avif jxl svg"),
            (.audio, "mp3 m4a aac wav aiff aif flac ogg opus wma caf mid midi amr"),
            (.document, "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf md csv epub odt ods odp"),
            (.archive, "zip dmg pkg mpkg tar gz tgz bz2 xz 7z rar iso xip zst lz4 ipa apk aab sparseimage"),
        ]
        for (kind, list) in groups {
            for ext in list.split(separator: " ") {
                if let key = packedKey(ext.utf8) { table[key] = kind }
            }
        }
        return table
    }()

    @inline(__always)
    static func packedKey<C: Collection>(_ bytes: C) -> UInt64? where C.Element == UInt8 {
        guard !bytes.isEmpty, bytes.count <= 8 else { return nil }
        var key: UInt64 = 0
        for byte in bytes {
            let lower = (byte >= 0x41 && byte <= 0x5A) ? byte | 0x20 : byte
            key = (key << 8) | UInt64(lower)
        }
        return key
    }

    /// Classifies a file from the raw UTF-8 bytes of its name (no trailing NUL).
    @inline(__always)
    public static func classify(nameBytes name: UnsafeRawBufferPointer) -> FileKind {
        let count = name.count
        var dot = -1
        var index = count - 1
        let stop = max(1, count - 9) // index 0 is a dotfile like ".zshrc", not an extension
        while index >= stop {
            if name[index] == 0x2E { dot = index; break }
            index -= 1
        }
        guard dot > 0, dot < count - 1,
              let key = packedKey(name[(dot + 1)..<count]) else { return .other }
        return table[key] ?? .other
    }

    public static func classify(name: String) -> FileKind {
        var name = name
        return name.withUTF8 { classify(nameBytes: UnsafeRawBufferPointer($0)) }
    }
}

/// Bytes per FileKind, stored inline (no heap allocation per folder).
public struct KindTotals: Sendable, Equatable {
    public var video: UInt64 = 0
    public var image: UInt64 = 0
    public var audio: UInt64 = 0
    public var document: UInt64 = 0
    public var archive: UInt64 = 0
    public var other: UInt64 = 0

    public init() {}

    public subscript(kind: FileKind) -> UInt64 {
        get {
            switch kind {
            case .video: video
            case .image: image
            case .audio: audio
            case .document: document
            case .archive: archive
            case .other: other
            }
        }
        set {
            switch kind {
            case .video: video = newValue
            case .image: image = newValue
            case .audio: audio = newValue
            case .document: document = newValue
            case .archive: archive = newValue
            case .other: other = newValue
            }
        }
    }
}
