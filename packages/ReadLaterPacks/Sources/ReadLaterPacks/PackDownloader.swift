import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum PackDownloader {
    public static func fetch(url: URL, session: URLSession = .shared) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw PackDownloadError.network(reason: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PackDownloadError.network(reason: "no HTTP response")
        }
        switch http.statusCode {
        case 200 ... 299:
            return data
        case 404, 410:
            throw PackDownloadError.registry(status: http.statusCode)
        default:
            throw PackDownloadError.network(reason: "HTTP \(http.statusCode)")
        }
    }

    public static func download(
        url: URL,
        destination: URL,
        resumeOffset: Int,
        progress: PackInstaller.Progress,
        session: URLSession = .shared
    ) async throws {
        var request = URLRequest(url: url)
        if resumeOffset > 0 {
            request.setValue("bytes=\(resumeOffset)-", forHTTPHeaderField: "Range")
        }
        let response: URLResponse
        #if canImport(Darwin)
        let bytes: URLSession.AsyncBytes
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw PackDownloadError.network(reason: error.localizedDescription)
        }
        #else
        let body: Data
        do {
            (body, response) = try await session.data(for: request)
        } catch {
            throw PackDownloadError.network(reason: error.localizedDescription)
        }
        #endif
        guard let http = response as? HTTPURLResponse else {
            throw PackDownloadError.network(reason: "no HTTP response")
        }
        let appending: Bool
        switch http.statusCode {
        case 206:
            appending = true
        case 200:
            appending = false
        case 404, 410:
            throw PackDownloadError.registry(status: http.statusCode)
        default:
            throw PackDownloadError.network(reason: "HTTP \(http.statusCode)")
        }
        if !FileManager.default.fileExists(atPath: destination.path) {
            _ = FileManager.default.createFile(atPath: destination.path, contents: nil)
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forUpdating: destination)
        } catch {
            throw PackDownloadError.disk
        }
        defer { try? handle.close() }
        do {
            if appending {
                try handle.seekToEnd()
            } else {
                try handle.truncate(atOffset: 0)
            }
        } catch {
            throw PackDownloadError.disk
        }
        var received = appending ? resumeOffset : 0
        let total = expectedTotal(from: http, resumeOffset: resumeOffset, appending: appending)
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        #if canImport(Darwin)
        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte)
                if buffer.count >= 1 << 16 {
                    try write(buffer, to: handle)
                    received += buffer.count
                    buffer.removeAll(keepingCapacity: true)
                    progress(received, total)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PackDownloadError {
            throw error
        } catch {
            throw PackDownloadError.network(reason: error.localizedDescription)
        }
        #else
        do {
            try Task.checkCancellation()
            for chunk in chunks(of: body, size: 1 << 16) {
                try Task.checkCancellation()
                try write(chunk, to: handle)
                received += chunk.count
                progress(received, total)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PackDownloadError {
            throw error
        } catch {
            throw PackDownloadError.network(reason: error.localizedDescription)
        }
        #endif
        if !buffer.isEmpty {
            try write(buffer, to: handle)
            received += buffer.count
            buffer.removeAll(keepingCapacity: true)
        }
        progress(received, total)
    }

    public static func freeSpace(at url: URL) -> Int64? {
        (try? FileManager.default.attributesOfFileSystem(forPath: url.path)[.systemFreeSize] as? NSNumber)?
            .int64Value
    }

    private static func write(_ data: Data, to handle: FileHandle) throws {
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw PackDownloadError.disk
        }
    }

    #if !canImport(Darwin)
    /// Linux FoundationNetworking has no `URLSession.AsyncBytes`, so the
    /// fallback body arrives at once and is written in the same 64 KiB
    /// chunks the streaming path uses.
    private static func chunks(of data: Data, size: Int) -> [Data] {
        stride(from: 0, to: data.count, by: size).map { start in
            let end = min(start + size, data.count)
            return data.subdata(in: start..<end)
        }
    }
    #endif

    static func expectedTotal(from http: HTTPURLResponse, resumeOffset: Int, appending: Bool) -> Int {
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/"),
           let total = Int(range[range.index(after: slash)...])
        {
            return total
        }
        if let lengthString = http.value(forHTTPHeaderField: "Content-Length"),
           let length = Int(lengthString)
        {
            return length + (appending ? resumeOffset : 0)
        }
        return max(resumeOffset, 1)
    }
}
