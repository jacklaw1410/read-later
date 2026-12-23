import Foundation
import Observation
import ReadLaterCore
import ReadLaterPacks

@MainActor
@Observable
final class PackRegistry: CapabilityPacks {
    private(set) var installedVersion: String?
    private(set) var isInstalling = false
    private(set) var offerDeclined = false
    private(set) var isPaused = false
    private(set) var failure: String?
    private(set) var downloadedBytes = 0
    private(set) var totalBytes = 0
    private(set) var updateVersion: String?
    private(set) var updateSizeBytes: Int?

    private var store: PackIndexStore?
    private var demo: DemoPack?
    private let defaults: UserDefaults
    private let installedKey = "rl-pack-installed-version"
    private let declinedKey = "rl-pack-offer-declined"
    private var installTask: Task<Void, Never>?
    private var installer: PackInstaller?
    private var installerVersion: String?
    private var lastUpdateCheck: Date?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let version = defaults.string(forKey: installedKey),
           let sqliteURL = Self.sqliteURL(),
           FileManager.default.fileExists(atPath: sqliteURL.path)
        {
            self.store = PackIndexStore(sqliteURL: sqliteURL)
            self.installedVersion = version
        }
        self.offerDeclined = defaults.bool(forKey: declinedKey)
    }

    var isInstalled: Bool { store != nil }

    static func packsDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Packs", isDirectory: true)
    }

    static func sqliteURL() -> URL? {
        packsDirectory()?.appendingPathComponent("\(RegistryClient.packID).sqlite")
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    func startInstall() {
        guard installTask == nil, !isInstalled else { return }
        installTask = Task { await runInstall() }
    }

    func cancelInstall() {
        installTask?.cancel()
    }

    func install() async {
        startInstall()
        await installTask?.value
    }

    func checkForUpdate() async {
        guard let installed = installedVersion, store != nil else { return }
        if let last = lastUpdateCheck, Date().timeIntervalSince(last) < 300 { return }
        lastUpdateCheck = Date()
        guard let manifest = try? await RegistryClient.fetchManifest(fetch: { url in
            try await PackDownloader.fetch(url: url)
        }) else { return }
        guard manifest.id == RegistryClient.packID else { return }
        guard case .allowed = PackAllowlist.check(manifest, appVersion: Self.appVersion) else { return }
        guard PackUpdate.isUpdateAvailable(installed: installed, remote: manifest.version) else {
            updateVersion = nil
            updateSizeBytes = nil
            return
        }
        updateVersion = manifest.version
        updateSizeBytes = manifest.sizeBytes
    }

    private func runInstall() async {
        isInstalling = true
        isPaused = false
        failure = nil
        downloadedBytes = 0
        totalBytes = 0
        defer {
            isInstalling = false
            installTask = nil
        }

        let manifest: PackManifest
        do {
            manifest = try await RegistryClient.fetchManifest(fetch: { url in
                try await PackDownloader.fetch(url: url)
            })
        } catch let error as PackDownloadError {
            failure = error.installState.settingsDescription
            return
        } catch {
            failure = InstallState.failedRegistry.settingsDescription
            return
        }

        guard case .allowed = PackAllowlist.check(manifest, appVersion: Self.appVersion) else {
            failure = InstallState.failedRegistry.settingsDescription
            return
        }
        guard let directory = Self.packsDirectory() else {
            failure = InstallState.failedDisk.settingsDescription
            return
        }

        if await installer?.state != .paused || installerVersion != manifest.version {
            installer = PackInstaller(
                manifest: manifest,
                downloadFile: { url, destination, offset, progress in
                    try await PackDownloader.download(
                        url: url,
                        destination: destination,
                        resumeOffset: offset,
                        progress: progress
                    )
                }
            )
            installerVersion = manifest.version
        }
        guard let installer else {
            failure = InstallState.failedDisk.settingsDescription
            return
        }
        let box = ProgressBox(registry: self)
        let progress: PackInstaller.Progress = { received, total in
            Task { @MainActor in
                box.registry?.reportProgress(received: received, total: total)
            }
        }
        let state: InstallState
        if await installer.state == .paused {
            state = await installer.resume(
                url: RegistryClient.archiveURL(manifest: manifest),
                directory: directory,
                progress: progress
            )
        } else {
            state = await installer.start(
                url: RegistryClient.archiveURL(manifest: manifest),
                directory: directory,
                progress: progress
            )
        }
        switch state {
        case .installed(let version):
            guard let sqliteURL = Self.sqliteURL() else {
                failure = InstallState.failedDisk.settingsDescription
                return
            }
            self.store = PackIndexStore(sqliteURL: sqliteURL)
            installedVersion = version
            defaults.set(version, forKey: installedKey)
            self.installer = nil
            installerVersion = nil
            updateVersion = nil
            updateSizeBytes = nil
        case .paused:
            isPaused = true
        default:
            failure = state.settingsDescription
        }
    }

    private func reportProgress(received: Int, total: Int) {
        downloadedBytes = received
        totalBytes = total
    }

    func remove() {
        store = nil
        installedVersion = nil
        defaults.removeObject(forKey: installedKey)
        installer = nil
        installerVersion = nil
        updateVersion = nil
        updateSizeBytes = nil
        isPaused = false
        downloadedBytes = 0
        totalBytes = 0
        if let directory = Self.packsDirectory() {
            for name in ["\(RegistryClient.packID).pack.gz", "\(RegistryClient.packID).sqlite"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    func declineOffer() {
        offerDeclined = true
        defaults.set(true, forKey: declinedKey)
    }

    func removePartial() {
        if let directory = Self.packsDirectory() {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent("\(RegistryClient.packID).pack.gz")
            )
        }
        installer = nil
        installerVersion = nil
        isPaused = false
        downloadedBytes = 0
        totalBytes = 0
    }

    func lookup(_ word: String) -> LookupResult? {
        if let display = store?.displayEntry(for: word) {
            return LookupResult(
                word: display.tapped,
                gloss: display.gloss,
                phonetic: display.phonetic,
                partOfSpeech: display.partOfSpeech,
                source: .pack,
                accentVariant: display.subtitle
            )
        }
        if demo == nil { demo = DemoPack.load() }
        return demo?.lookup(word)
    }
}

private extension InstallState {
    var settingsDescription: String {
        switch self {
        case .failedNetwork: return "The dictionary could not be downloaded."
        case .failedHash, .failedCorrupt: return "The dictionary failed its check."
        case .failedDisk: return "There is no room for the dictionary."
        case .failedRegistry: return "The dictionary list is unavailable."
        default: return "The dictionary could not be installed."
        }
    }
}

private struct ProgressBox: @unchecked Sendable {
    weak var registry: PackRegistry?
}
