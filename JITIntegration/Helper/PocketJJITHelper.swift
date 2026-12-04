import ExtensionFoundation
import Foundation
import StikJIT
import XPC

struct PocketJJITMessageHandler: XPCPeerHandler {
    func handleIncomingRequest(_ message: XPCDictionary) -> XPCDictionary? {
        let pairingData: Data? = message.withUnsafeUnderlyingDictionary { dictionary in
            var count = 0
            guard let bytes = xpc_dictionary_get_data(dictionary, "pairingData", &count), count > 0 else { return nil }
            return Data(bytes: bytes, count: count)
        }
        guard let targetPID = message["targetPID", as: Int32.self], targetPID > 0,
              let pairingData else {
            return PocketJJITXPC.response(success: false, message: "Invalid JIT Helper request.")
        }

        let manager = FileManager.default
        let root = manager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PocketJJIT", isDirectory: true)
        let requestDirectory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let pairingURL = requestDirectory.appendingPathComponent("pairingFile.plist")
        let incomingPaths = DDIPaths.default(in: requestDirectory)
        var stage = "pairing file"
        do {
            try manager.createDirectory(at: requestDirectory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: requestDirectory) }
            try pairingData.write(to: pairingURL, options: .atomic)

            stage = "DDI mount check"
            let mounted = try StikJIT.isDDIMounted(pairingFile: pairingURL)
            if !mounted {
                guard message["hasDDI", as: Bool.self] == true else {
                    return PocketJJITXPC.response(success: false, message: "", needsDDI: true)
                }
                stage = "DDI file transfer"
                try receiveDDI(message, paths: incomingPaths)
            }
            stage = "DDI preparation and JIT"
            try StikJIT.enableJIT(
                targetPID: targetPID,
                pairingFile: pairingURL,
                ddiPaths: incomingPaths,
                allowDDIDownload: false,
                script: .universal,
                preparationProgress: { NSLog("[PocketJJIT] %@", String(describing: $0)) },
                progress: { NSLog("[PocketJJIT] %@", $0) })
            return PocketJJITXPC.response(success: true, message: "JIT enabled by the built-in PocketJ Helper.")
        } catch {
            let failure = error as NSError
            return PocketJJITXPC.response(success: false,
                message: "JIT Helper \(stage): \(failure.localizedDescription) [\(failure.domain):\(failure.code)]")
        }
    }

    private func receiveDDI(_ message: XPCDictionary, paths: DDIPaths) throws {
        let destinations = [paths.imagePath, paths.trustcachePath, paths.manifestPath]
        let manager = FileManager.default
        try manager.createDirectory(atPath: (paths.imagePath as NSString).deletingLastPathComponent,
                                    withIntermediateDirectories: true)
        for (name, path) in zip(PocketJJITXPC.ddiFiles, destinations) {
            let descriptor = message.withUnsafeUnderlyingDictionary { xpc_dictionary_dup_fd($0, name) }
            var information = stat()
            guard descriptor >= 0 else {
                throw StikJITError.ddiFilesMissing(name)
            }
            let source = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            guard fstat(descriptor, &information) == 0,
                  information.st_mode & S_IFMT == S_IFREG, information.st_size > 0 else {
                throw StikJITError.ddiFilesMissing(name)
            }
            guard manager.createFile(atPath: path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let destination = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? destination.close() }
            var written: Int64 = 0
            while let chunk = try source.read(upToCount: 256 * 1024), !chunk.isEmpty {
                written += Int64(chunk.count)
                guard written <= information.st_size else { throw StikJITError.ddiFilesMissing(name) }
                try destination.write(contentsOf: chunk)
            }
            guard written == information.st_size else { throw StikJITError.ddiFilesMissing(name) }
        }
    }
}
