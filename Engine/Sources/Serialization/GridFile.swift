/// A small binary file for rectangular grids of numbers.
///
/// Terrain heights and paint weights are big arrays of numbers. Writing them as JSON
/// would be huge and slow, so they use this compact format instead:
///
///     offset  size  meaning
///     0       4     magic "BSGR"
///     4       4     format version
///     8       4     kind (1 = Float32, 2 = UInt8)
///     12      4     width
///     16      4     height
///     20      4     channels per cell
///     24      4     payload size in bytes
///     28      4     checksum of the payload (FNV-1a)
///     32      ...   payload, little-endian
///
/// The checksum and the size fields let the loader reject a damaged file instead of
/// quietly loading garbage.

import Foundation

public struct GridFile: Sendable, Equatable {
    public static let currentVersion: UInt32 = 1
    public static let headerSize = 32
    static let magic: [UInt8] = Array("BSGR".utf8)

    /// What each number in the grid is.
    public enum Kind: UInt32, Sendable {
        case float32 = 1
        case uint8 = 2

        var bytesPerValue: Int { self == .float32 ? 4 : 1 }
    }

    public let kind: Kind
    public let width: Int
    public let height: Int
    public let channels: Int
    /// The raw little-endian payload.
    public let payload: [UInt8]

    private init(kind: Kind, width: Int, height: Int, channels: Int, payload: [UInt8]) {
        self.kind = kind
        self.width = width
        self.height = height
        self.channels = channels
        self.payload = payload
    }

    // MARK: Creating

    /// A grid of Float32 values.
    public static func floats(
        width: Int, height: Int, channels: Int = 1, values: [Float]
    ) -> BSResult<GridFile, BSError> {
        if let problem = validate(width: width, height: height, channels: channels, count: values.count) {
            return .failure(problem)
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(values.count * 4)
        for value in values {
            let bits = value.bitPattern.littleEndian
            bytes.append(UInt8(truncatingIfNeeded: bits))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 16))
            bytes.append(UInt8(truncatingIfNeeded: bits >> 24))
        }
        return .success(GridFile(kind: .float32, width: width, height: height,
                                 channels: channels, payload: bytes))
    }

    /// A grid of byte values.
    public static func bytes(
        width: Int, height: Int, channels: Int = 1, values: [UInt8]
    ) -> BSResult<GridFile, BSError> {
        if let problem = validate(width: width, height: height, channels: channels, count: values.count) {
            return .failure(problem)
        }
        return .success(GridFile(kind: .uint8, width: width, height: height,
                                 channels: channels, payload: values))
    }

    private static func validate(width: Int, height: Int, channels: Int, count: Int) -> BSError? {
        guard width > 0, height > 0, channels > 0 else {
            return BSError(.invalidArgument, "Grid size must be positive")
        }
        guard width * height * channels == count else {
            return BSError(.invalidArgument,
                           "Grid is \(width)x\(height)x\(channels) but has \(count) values")
        }
        return nil
    }

    // MARK: Reading values

    /// The values as Float32. Fails if the grid holds bytes.
    public func floatValues() -> BSResult<[Float], BSError> {
        guard kind == .float32 else {
            return .failure(BSError(.invalidArgument, "Grid does not hold Float32 values"))
        }
        var values = [Float]()
        values.reserveCapacity(payload.count / 4)
        var index = 0
        while index + 3 < payload.count {
            let bits = UInt32(payload[index])
                | (UInt32(payload[index + 1]) << 8)
                | (UInt32(payload[index + 2]) << 16)
                | (UInt32(payload[index + 3]) << 24)
            values.append(Float(bitPattern: UInt32(littleEndian: bits)))
            index += 4
        }
        return .success(values)
    }

    /// The values as bytes. Fails if the grid holds Float32 values.
    public func byteValues() -> BSResult<[UInt8], BSError> {
        guard kind == .uint8 else {
            return .failure(BSError(.invalidArgument, "Grid does not hold byte values"))
        }
        return .success(payload)
    }

    // MARK: Encoding

    /// The file contents.
    public func encoded() -> Data {
        var data = Data(Self.magic)
        func append(_ value: UInt32) {
            let little = value.littleEndian
            data.append(UInt8(truncatingIfNeeded: little))
            data.append(UInt8(truncatingIfNeeded: little >> 8))
            data.append(UInt8(truncatingIfNeeded: little >> 16))
            data.append(UInt8(truncatingIfNeeded: little >> 24))
        }
        append(Self.currentVersion)
        append(kind.rawValue)
        append(UInt32(width))
        append(UInt32(height))
        append(UInt32(channels))
        append(UInt32(payload.count))
        append(Self.checksum(payload))
        data.append(contentsOf: payload)
        return data
    }

    /// Reads a grid file, rejecting anything damaged or from a newer version.
    public static func decode(_ data: Data) -> BSResult<GridFile, BSError> {
        let bytes = [UInt8](data)
        guard bytes.count >= headerSize else {
            return .failure(BSError(.corruptData, "Grid file is too short"))
        }
        guard Array(bytes[0..<4]) == magic else {
            return .failure(BSError(.corruptData, "Not a grid file (bad magic number)"))
        }

        func readUInt32(at offset: Int) -> UInt32 {
            UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }

        let version = readUInt32(at: 4)
        guard version <= currentVersion else {
            return .failure(BSError(.unsupported,
                                    "Grid file version \(version) is newer than this build understands"))
        }
        guard let kind = Kind(rawValue: readUInt32(at: 8)) else {
            return .failure(BSError(.corruptData, "Unknown grid value kind"))
        }

        let width = Int(readUInt32(at: 12))
        let height = Int(readUInt32(at: 16))
        let channels = Int(readUInt32(at: 20))
        let payloadSize = Int(readUInt32(at: 24))
        let storedChecksum = readUInt32(at: 28)

        guard width > 0, height > 0, channels > 0, width <= 65_536, height <= 65_536, channels <= 16 else {
            return .failure(BSError(.corruptData, "Grid dimensions are invalid"))
        }
        guard payloadSize == width * height * channels * kind.bytesPerValue else {
            return .failure(BSError(.corruptData, "Grid payload size does not match its dimensions"))
        }
        guard bytes.count == headerSize + payloadSize else {
            return .failure(BSError(.corruptData, "Grid file is truncated or has extra data"))
        }

        let payload = Array(bytes[headerSize...])
        guard checksum(payload) == storedChecksum else {
            return .failure(BSError(.corruptData, "Grid file checksum does not match (the file is damaged)"))
        }
        return .success(GridFile(kind: kind, width: width, height: height,
                                 channels: channels, payload: payload))
    }

    /// FNV-1a, 32 bit.
    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var hash: UInt32 = 0x811C9DC5
        for byte in bytes {
            hash ^= UInt32(byte)
            hash = hash &* 0x01000193
        }
        return hash
    }
}
