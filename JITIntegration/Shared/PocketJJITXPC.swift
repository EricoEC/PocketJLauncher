import Foundation
import XPC

enum PocketJJITXPC {
    static var ddiFiles: [String] {
        let personalized = ["Image.dmg", "Image.dmg.trustcache", "BuildManifest.plist"]
        if #available(iOS 26.4, *) {
            return personalized + ["Image.dmg.cryptex_info", "Image.dmg.root_hash"]
        }
        return personalized
    }

    static func errorMessage(_ error: Error, stage: String) -> String {
        let failure = error as NSError
        var message = "JIT Helper \(stage): \(failure.localizedDescription) [\(failure.domain):\(failure.code)]"
        if let xpc = error as? XPCRichError, !xpc.debugDescription.isEmpty {
            message += "\n" + xpc.debugDescription
        }
        return message
    }

    static func response(success: Bool, message: String, needsDDI: Bool = false) -> XPCDictionary {
        var response = XPCDictionary()
        response["success"] = success
        response["message"] = message
        response["needsDDI"] = needsDDI
        return response
    }
}
