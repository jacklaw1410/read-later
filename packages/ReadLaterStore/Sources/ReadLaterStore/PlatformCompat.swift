import Foundation

#if canImport(Darwin)
/// Darwin keeps the current `NSData` compression path, so the stored bytes
/// stay byte-for-byte what the app wrote before this file existed.
func zlibCompressed(_ data: Data) throws -> Data {
    try (data as NSData).compressed(using: .zlib) as Data
}

func zlibDecompressed(_ data: Data) throws -> Data {
    try (data as NSData).decompressed(using: .zlib) as Data
}
#else
import CZlib

/// zlib stream errors, carrying the raw zlib status for a log line.
enum ZlibError: Error, Equatable {
    case failed(Int32)
}

func zlibCompressed(_ data: Data) throws -> Data {
    var output = Data(count: Int(compressBound(uLong(data.count))))
    var outputLength = uLongf(output.count)
    let status = output.withUnsafeMutableBytes { destination in
        data.withUnsafeBytes { source in
            compress2(
                destination.bindMemory(to: Bytef.self).baseAddress,
                &outputLength,
                source.bindMemory(to: Bytef.self).baseAddress,
                uLong(data.count),
                Z_BEST_COMPRESSION
            )
        }
    }
    guard status == Z_OK else { throw ZlibError.failed(status) }
    output.removeSubrange(Int(outputLength)...)
    return output
}

func zlibDecompressed(_ data: Data) throws -> Data {
    // The stored row has no uncompressed length, so grow until zlib has
    // room. Doubling from 4 KiB keeps the usual one- or two-pass case cheap.
    var capacity = max(data.count * 4, 4096)
    let limit = max(data.count * 64, 64 * 1024 * 1024)
    while capacity <= limit {
        var output = Data(count: capacity)
        var outputLength = uLongf(capacity)
        let status = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                uncompress(
                    destination.bindMemory(to: Bytef.self).baseAddress,
                    &outputLength,
                    source.bindMemory(to: Bytef.self).baseAddress,
                    uLong(data.count)
                )
            }
        }
        if status == Z_OK {
            output.removeSubrange(Int(outputLength)...)
            return output
        }
        guard status == Z_BUF_ERROR else { throw ZlibError.failed(status) }
        capacity *= 2
    }
    throw ZlibError.failed(Z_BUF_ERROR)
}
#endif

#if !canImport(Darwin)
/// Wall-clock seconds since 2001-01-01, the value CoreFoundation returns.
/// Linux has a CoreFoundation module but not this symbol, and the store
/// timings only need one clock across both platforms.
func CFAbsoluteTimeGetCurrent() -> Double {
    Date.timeIntervalSinceReferenceDate
}

/// zlib-compressed length, or nil when compression threw. Callers fall back
/// to the uncompressed length.
func compressedByteCount(_ data: Data) -> Int? {
    try? zlibCompressed(data).count
}
#else
func compressedByteCount(_ data: Data) -> Int? {
    (try? (data as NSData).compressed(using: .zlib) as Data)?.count
}
#endif
