import Foundation
import XPC

enum PocketJJITXPC {
    static let ddiFiles = ["Image.dmg", "Image.dmg.trustcache", "BuildManifest.plist"]

    static func response(success: Bool, message: String, needsDDI: Bool = false) -> XPCDictionary {
        var response = XPCDictionary()
        response["success"] = success
        response["message"] = message
        response["needsDDI"] = needsDDI
        return response
    }
}
