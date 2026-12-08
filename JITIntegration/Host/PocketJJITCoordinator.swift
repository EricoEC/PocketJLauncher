import ExtensionFoundation
import Foundation
import StikJIT
import XPC

@available(iOS 26.0, *)
private final class PocketJJITSession {
    let process: AppExtensionProcess
    let session: XPCSession

    init(process: AppExtensionProcess, session: XPCSession) {
        self.process = process
        self.session = session
    }

    deinit {
        session.cancel(reason: "PocketJ JIT request finished")
        process.invalidate()
    }
}

@objc(PocketJJITCoordinator)
public final class PocketJJITCoordinator: NSObject {
    @MainActor private static var inProgress = false

    private static func mountOnHost(pairingData: Data, directory: String) async throws {
        try await Task.detached {
            let manager = FileManager.default
            let temporary = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: temporary, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: temporary) }
            let pairing = temporary.appendingPathComponent("pairing.plist")
            try pairingData.write(to: pairing, options: .atomic)
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            let image = root.appendingPathComponent("Image.dmg").path
            let paths = DDIPaths(imagePath: image,
                                 trustcachePath: root.appendingPathComponent("Image.dmg.trustcache").path,
                                 manifestPath: root.appendingPathComponent("BuildManifest.plist").path)
            if try !StikJIT.isDDIMounted(pairingFile: pairing) {
                try StikJIT.mountDDI(pairingFile: pairing, paths: paths) { fraction in
                    NSLog("[PocketJJIT] host DDI mount progress: %.0f%%", fraction * 100)
                }
            }
            guard try StikJIT.isDDIMounted(pairingFile: pairing) else {
                throw NSError(domain: "PocketJ.DDI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Mount completed but the device did not report a mounted DDI."])
            }
        }.value
    }

    @objc(mountDDIWithPairingData:directory:completion:)
    public static func mountDDI(pairingData: Data, directory: String, completion: @escaping (Bool, String) -> Void) {
        Task { @MainActor in
            guard !inProgress else { completion(false, "A JIT or DDI request is already in progress."); return }
            inProgress = true
            defer { inProgress = false }
            do {
                try await mountOnHost(pairingData: pairingData, directory: directory)
                completion(true, "开发者磁盘映像已挂载。")
            } catch {
                completion(false, PocketJJITXPC.errorMessage(error, stage: "host DDI mount"))
            }
        }
    }

    @objc(enableJITWithTargetPID:pairingData:prepareDDI:completion:)
    public static func enableJIT(targetPID: Int32, pairingData: Data,
                                 prepareDDI: @escaping (@escaping (String?, String?) -> Void) -> Void,
                                 completion: @escaping (Bool, String) -> Void) {
        guard #available(iOS 26.0, *) else {
            completion(false, "Built-in JIT requires iOS 26 or later.")
            return
        }

        Task { @MainActor in
            guard !inProgress else {
                completion(false, "A JIT request is already in progress.")
                return
            }
            inProgress = true
            defer { inProgress = false }
            var stage = "extension discovery"
            do {
                let identity = try await embeddedHelperIdentity()
                var request = pairingRequest(pairingData)
                request["targetPID"] = targetPID
                stage = "helper request"
                var response = try await send(request, to: identity)
                if response["needsDDI", as: Bool.self] == true {
                    stage = "DDI download"
                    postProgress("正在准备开发者磁盘映像…")
                    let directory: String = try await withCheckedThrowingContinuation { continuation in
                        prepareDDI { directory, error in
                            if let directory {
                                continuation.resume(returning: directory)
                            } else {
                                continuation.resume(throwing: NSError(domain: "PocketJ.DDI", code: 1, userInfo: [
                                    NSLocalizedDescriptionKey: error ?? "Developer Disk Image files are unavailable."
                                ]))
                            }
                        }
                    }

                    stage = "host DDI mount"
                    postProgress("正在挂载开发者磁盘映像…")
                    try await mountOnHost(pairingData: pairingData, directory: directory)
                    stage = "helper JIT request"
                    response = try await send(request, to: identity)
                }
                let success = response["success", as: Bool.self] ?? false
                let message = response["message", as: String.self] ?? ""
                completion(success, message.isEmpty ? "JIT Helper returned an incomplete result." : message)
            } catch {
                let description = PocketJJITXPC.errorMessage(error, stage: stage)
                NSLog("[PocketJJIT] %@", description)
                completion(false, description)
            }
        }
    }

    @objc(probeDDIWithPairingData:completion:)
    public static func probeDDI(pairingData: Data, completion: @escaping (Int, String) -> Void) {
        guard #available(iOS 26.0, *) else {
            completion(0, "Built-in JIT requires iOS 26 or later.")
            return
        }
        Task { @MainActor in
            guard !inProgress else {
                completion(0, "JIT preparation is in progress.")
                return
            }
            inProgress = true
            defer { inProgress = false }
            do {
                let identity = try await embeddedHelperIdentity()
                var request = pairingRequest(pairingData)
                request["probeDDI"] = true
                let response = try await send(request, to: identity)
                if let mounted = response["ddiMounted", as: Bool.self] {
                    completion(mounted ? 2 : 1, "")
                } else {
                    completion(0, response["message", as: String.self] ?? "Mount query returned no status.")
                }
            } catch {
                completion(0, PocketJJITXPC.errorMessage(error, stage: "DDI mount check"))
            }
        }
    }

    private static func pairingRequest(_ pairingData: Data) -> XPCDictionary {
        let request = XPCDictionary()
        request.withUnsafeUnderlyingDictionary { dictionary in
            pairingData.withUnsafeBytes { bytes in
                xpc_dictionary_set_data(dictionary, "pairingData", bytes.baseAddress, bytes.count)
            }
        }
        return request
    }

    @available(iOS 26.0, *)
    @MainActor
    private static func embeddedHelperIdentity() async throws -> AppExtensionIdentity {
        let helperID = try validateEmbeddedHelper()
        let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .pocketJJITHelperForCurrentInstall)
        guard let identity = monitor.identities.first(where: { $0.bundleIdentifier == helperID })
                ?? monitor.identities.first else {
            let registered = monitor.identities.map(\.bundleIdentifier).joined(separator: ", ")
            throw NSError(domain: "PocketJJIT", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The system did not register the installed JIT Helper (\(helperID)). Registered: \(registered.isEmpty ? "none" : registered)"
            ])
        }
        return identity
    }

    @available(iOS 26.0, *)
    @MainActor
    private static func send(_ request: XPCDictionary, to identity: AppExtensionIdentity) async throws -> XPCDictionary {
        let process = try await AppExtensionProcess(configuration: .init(
            appExtensionIdentity: identity, onInterruption: {
                NSLog("[PocketJJIT] Helper process was interrupted during a request.")
            }))
        let session = try process.makeXPCSession()
        let connection = PocketJJITSession(process: process, session: session)
        defer { withExtendedLifetime(connection) {} }
        try session.activate()
        return try await withCheckedThrowingContinuation { continuation in
            session.send(message: request) { result in
                continuation.resume(with: result.mapError { $0 as Error })
            }
        }
    }

    @MainActor
    private static func postProgress(_ key: String, percent: Int? = nil) {
        let format = Bundle.main.localizedString(forKey: key, value: key, table: nil)
        let message = percent.map { String(format: format, $0) } ?? format
        NotificationCenter.default.post(name: .init("PocketJJITPreparationProgress"),
                                        object: nil, userInfo: ["message": message])
    }

    /// The helper's bundle identifier and its declared extension point are the
    /// only identifiers that matter at runtime. A signing tool may rewrite the
    /// `CFBundleIdentifier` chain while leaving `EXExtensionPointIdentifier`
    /// untouched, so the old host-derived comparison rejected installs that the
    /// system had actually registered correctly.
    private static func validateEmbeddedHelper() throws -> String {
        let extensions = Bundle.main.bundleURL.appendingPathComponent("Extensions", isDirectory: true)
        let helperURL = extensions.appendingPathComponent("PocketJJITHelper.appex", isDirectory: true)
        guard let helper = Bundle(url: helperURL),
              let helperID = helper.bundleIdentifier,
              let executable = helper.executableURL,
              FileManager.default.fileExists(atPath: executable.path) else {
            throw NSError(domain: "PocketJJIT", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The installed package is missing its JIT Helper."
            ])
        }
        let attributes = helper.infoDictionary?["EXAppExtensionAttributes"] as? [String: Any]
        let declared = attributes?["EXExtensionPointIdentifier"] as? String ?? "none"
        // Diagnostics only: never reject on a stale identifier. The monitor
        // below uses the baked-in point and the system returns whatever it
        // actually registered.
        NSLog("[PocketJJIT] host=%@ helper=%@ declaredPoint=%@",
              Bundle.main.bundleIdentifier ?? "?", helperID, declared)
        return helperID
    }
}
