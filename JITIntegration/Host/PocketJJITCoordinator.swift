import ExtensionFoundation
import Foundation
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

    @objc(enableJITWithTargetPID:pairingData:completion:)
    public static func enableJIT(targetPID: Int32, pairingData: Data,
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

            var stage = "extension registration"
            do {
                let helperID = try validateEmbeddedHelper()
                stage = "extension discovery"
                let monitor = try await AppExtensionPoint.Monitor(
                    appExtensionPoint: .pocketJJITHelper)
                guard let identity = monitor.identities.first(where: { $0.bundleIdentifier == helperID }) else {
                    throw NSError(domain: "PocketJJIT", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "The system did not register the installed JIT Helper (\(helperID))."
                    ])
                }

                var request = XPCDictionary()
                request["targetPID"] = targetPID
                request.withUnsafeUnderlyingDictionary { dictionary in
                    pairingData.withUnsafeBytes { bytes in
                        xpc_dictionary_set_data(dictionary, "pairingData", bytes.baseAddress, bytes.count)
                    }
                }
                stage = "helper request"
                var response = try await send(request, to: identity)
                if response["needsDDI", as: Bool.self] == true {
                    stage = "DDI download"
                    let support = try FileManager.default.url(for: .applicationSupportDirectory,
                        in: .userDomainMask, appropriateFor: nil, create: true)
                    let paths = DDIPaths.default(in: support.appendingPathComponent("PocketJJIT"))
                    postProgress("正在准备开发者磁盘映像…")
                    try await DeveloperDiskImageService.shared.downloadIfNeeded(to: paths) { fraction, detail in
                        NSLog("[PocketJJIT] %@", detail)
                        DispatchQueue.main.async {
                            postProgress("正在下载开发者磁盘映像… %d%%", percent: Int(fraction * 100))
                        }
                    }

                    stage = "DDI file transfer"
                    let sourcePaths = [paths.imagePath, paths.trustcachePath, paths.manifestPath]
                    let files = try sourcePaths.map { try FileHandle(forReadingFrom: URL(fileURLWithPath: $0)) }
                    defer { files.forEach { try? $0.close() } }
                    request["hasDDI"] = true
                    request.withUnsafeUnderlyingDictionary { dictionary in
                        for (name, file) in zip(PocketJJITXPC.ddiFiles, files) {
                            xpc_dictionary_set_fd(dictionary, name, file.fileDescriptor)
                        }
                    }
                    postProgress("正在挂载开发者磁盘映像…")
                    response = try await send(request, to: identity)
                }
                let success = response["success", as: Bool.self] ?? false
                let message = response["message", as: String.self] ?? ""
                completion(success, message.isEmpty ? "JIT Helper returned an incomplete result." : message)
            } catch {
                let failure = error as NSError
                NSLog("[JIT Helper] %@: %@ (%ld)", stage, failure.domain, failure.code)
                completion(false, "JIT Helper \(stage): \(failure.localizedDescription) [\(failure.domain):\(failure.code)]")
            }
        }
    }

    @available(iOS 26.0, *)
    @MainActor
    private static func send(_ request: XPCDictionary, to identity: AppExtensionIdentity) async throws -> XPCDictionary {
        let process = try await AppExtensionProcess(configuration: .init(
            appExtensionIdentity: identity, onInterruption: {}))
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

    private static func validateEmbeddedHelper() throws -> String {
        let extensions = Bundle.main.bundleURL.appendingPathComponent("Extensions", isDirectory: true)
        let helperURL = extensions.appendingPathComponent("PocketJJITHelper.appex", isDirectory: true)
        guard let host = Bundle.main.bundleIdentifier,
              let helper = Bundle(url: helperURL),
              let helperID = helper.bundleIdentifier,
              let executable = helper.executableURL,
              FileManager.default.fileExists(atPath: executable.path) else {
            throw NSError(domain: "PocketJJIT", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The installed package is missing its JIT Helper."
            ])
        }
        let extensionPoint = "\(host).PocketJJITHelper"
        let attributes = helper.infoDictionary?["EXAppExtensionAttributes"] as? [String: Any]
        let declared = attributes?["EXExtensionPointIdentifier"] as? String
        let definitions = try FileManager.default.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)
        let foundDefinition = definitions.contains { url in
            guard url.pathExtension == "appexpt",
                  let data = try? Data(contentsOf: url),
                  let definition = try? PropertyListSerialization.propertyList(
                    from: data, format: nil) as? [String: Any] else { return false }
            return definition[extensionPoint] != nil
        }
        guard helperID == "\(host).JITHelper", declared == extensionPoint, foundDefinition else {
            throw NSError(domain: "PocketJJIT", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Installed extension identifiers do not match. Expected \(extensionPoint); Helper is \(helperID) and declares \(declared ?? "none"). Reinstall with an installer that preserves matching extension identifiers."
            ])
        }
        return helperID
    }
}
