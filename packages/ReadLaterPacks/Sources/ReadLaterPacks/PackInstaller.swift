import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum PackDownloadError: Error, Sendable, Equatable {
    case network(reason: String)
    case registry(status: Int)
    case disk
}

extension PackDownloadError {
    public var installState: InstallState {
        switch self {
        case .network:
            return .failedNetwork
        case .registry:
            return .failedRegistry
        case .disk:
            return .failedDisk
        }
    }
}

public actor PackInstaller {
    public typealias Progress = @Sendable (Int, Int) -> Void

    public typealias DownloadFile = @Sendable (URL, URL, Int, Progress) async throws -> Void
    public typealias BuildIndex = @Sendable (URL, URL) async throws -> URL

    private let manifest: PackManifest
    private let download: @Sendable (URL) async throws -> Data
    private let downloadFile: DownloadFile
    private let buildIndex: BuildIndex
    private let freeSpace: @Sendable (URL) -> Int64?
    private(set) public var state: InstallState
    private(set) public var transferredBytes: Int = 0
    private(set) public var totalBytes: Int = 0
    private var cancelled = false
    private var storedData: Data?

    public init(
        manifest: PackManifest,
        initialState: InstallState = .offered,
        download: @escaping @Sendable (URL) async throws -> Data
    ) {
        self.manifest = manifest
        self.state = initialState
        self.download = download
        self.downloadFile = { _, _, _, _ in
            throw PackDownloadError.network(reason: "no file download configured")
        }
        self.buildIndex = { _, directory in directory }
        self.freeSpace = { _ in nil }
    }

    public init(
        manifest: PackManifest,
        initialState: InstallState = .offered,
        downloadFile: @escaping DownloadFile,
        freeSpace: @escaping @Sendable (URL) -> Int64? = PackDownloader.freeSpace(at:),
        buildIndex: @escaping BuildIndex = { archive, directory in
            try PackIndexBuilder.build(archiveURL: archive, directory: directory)
        }
    ) {
        self.manifest = manifest
        self.state = initialState
        self.download = { _ in
            throw PackDownloadError.network(reason: "no data download configured")
        }
        self.downloadFile = downloadFile
        self.buildIndex = buildIndex
        self.freeSpace = freeSpace
    }

    @discardableResult
    public func start(url: URL, progress: Progress = { _, _ in }) async -> InstallState {
        if state == .offered || isUpdateAvailable {
            storedData = nil
            transferredBytes = 0
            totalBytes = 0
        }
        cancelled = false
        return await run(url: url, progress: progress)
    }

    public func cancel() -> InstallState {
        if state == .downloading {
            cancelled = true
            state = tryAdvance(to: .paused)
        }
        return state
    }

    @discardableResult
    public func resume(url: URL, progress: Progress = { _, _ in }) async -> InstallState {
        guard state == .paused else { return state }
        cancelled = false
        return await run(url: url, progress: progress)
    }

    public func reportIndexFailure() -> InstallState {
        if state == .verifying {
            state = tryAdvance(to: .failedCorrupt)
        }
        return state
    }

    @discardableResult
    public func start(url: URL, directory: URL, progress: Progress = { _, _ in }) async -> InstallState {
        let resuming = state == .paused
        if !resuming {
            try? FileManager.default.removeItem(at: archiveURL(in: directory))
            transferredBytes = 0
            totalBytes = 0
        }
        cancelled = false
        return await runFile(url: url, directory: directory, resuming: resuming, progress: progress)
    }

    @discardableResult
    public func resume(url: URL, directory: URL, progress: Progress = { _, _ in }) async -> InstallState {
        guard state == .paused else { return state }
        cancelled = false
        return await runFile(url: url, directory: directory, resuming: true, progress: progress)
    }

    private func runFile(url: URL, directory: URL, resuming: Bool, progress: Progress) async -> InstallState {
        guard state.canTransition(to: .downloading) else { return state }
        state = (try? advance(to: .downloading)) ?? state

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archive = archiveURL(in: directory)
        var offset = 0
        if resuming, let kept = fileSize(at: archive), kept <= manifest.sizeBytes {
            offset = kept
        } else if resuming {
            try? FileManager.default.removeItem(at: archive)
        }
        transferredBytes = offset
        totalBytes = manifest.sizeBytes

        if let free = freeSpace(directory), free < Int64(manifest.sizeBytes - offset) {
            return move(to: .failedDisk)
        }

        do {
            try await downloadFile(url, archive, offset, progress)
        } catch let error as PackDownloadError {
            return move(to: error.installState)
        } catch is CancellationError {
            return move(to: .paused)
        } catch {
            return move(to: .failedNetwork)
        }
        if cancelled || Task.isCancelled {
            return move(to: .paused)
        }

        transferredBytes = fileSize(at: archive) ?? offset
        totalBytes = manifest.sizeBytes
        progress(transferredBytes, totalBytes)

        state = (try? advance(to: .verifying)) ?? state
        let result: VerificationResult
        do {
            result = try Verifier.verify(contentsOf: archive, expectedHex: manifest.sha256)
        } catch {
            discard(archive)
            return move(to: .failedCorrupt)
        }
        switch result {
        case .match:
            break
        case .mismatch:
            discard(archive)
            return move(to: .failedHash)
        }

        do {
            _ = try await buildIndex(archive, directory)
        } catch {
            discard(archive)
            return move(to: .failedCorrupt)
        }
        try? FileManager.default.removeItem(at: archive)
        return move(to: .installed(version: manifest.version))
    }

    private func archiveURL(in directory: URL) -> URL {
        directory.appendingPathComponent("\(manifest.id).pack.gz")
    }

    private func fileSize(at url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }

    private func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        transferredBytes = 0
    }

    private var isUpdateAvailable: Bool {
        if case .updateAvailable = state { return true }
        return false
    }

    private func run(url: URL, progress: Progress) async -> InstallState {
        guard state.canTransition(to: .downloading) else { return state }
        state = (try? advance(to: .downloading)) ?? state

        if storedData == nil {
            do {
                let data = try await download(url)
                storedData = data
                totalBytes = data.count
            } catch let error as PackDownloadError {
                switch error {
                case .network:
                    return move(to: .failedNetwork)
                case .registry:
                    return move(to: .failedRegistry)
                case .disk:
                    return move(to: .failedDisk)
                }
            } catch is CancellationError {
                return move(to: .paused)
            } catch {
                return move(to: .failedNetwork)
            }
        }

        guard let data = storedData else { return move(to: .failedNetwork) }

        let chunk = max(1, totalBytes / 8)
        while transferredBytes < totalBytes {
            if cancelled || Task.isCancelled {
                return move(to: .paused)
            }
            transferredBytes = min(totalBytes, transferredBytes + chunk)
            progress(transferredBytes, totalBytes)
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        if cancelled || Task.isCancelled {
            return move(to: .paused)
        }

        state = (try? advance(to: .verifying)) ?? state
        switch Verifier.verify(data: data, expectedHex: manifest.sha256) {
        case .match:
            return move(to: .installed(version: manifest.version))
        case .mismatch:
            storedData = nil
            return move(to: .failedHash)
        }
    }

    @discardableResult
    private func move(to next: InstallState) -> InstallState {
        state = (try? advance(to: next)) ?? state
        return state
    }

    private func advance(to next: InstallState) throws -> InstallState {
        var current = state
        try current.advance(to: next)
        return current
    }

    private func tryAdvance(to next: InstallState) -> InstallState {
        (try? advance(to: next)) ?? state
    }
}
