import Foundation

public struct DDIPaths: Sendable {

    public var imagePath: String

    public var trustcachePath: String

    public var manifestPath: String

    public init(imagePath: String, trustcachePath: String, manifestPath: String) {
        self.imagePath = imagePath
        self.trustcachePath = trustcachePath
        self.manifestPath = manifestPath
    }

    public static func `default`(in directory: URL) -> DDIPaths {
        DDIPaths(
            imagePath: directory.appendingPathComponent("DDI/Image.dmg").path,
            trustcachePath: directory.appendingPathComponent("DDI/Image.dmg.trustcache").path,
            manifestPath: directory.appendingPathComponent("DDI/BuildManifest.plist").path)
    }

    var allFilesUsable: Bool {
        let fileManager = FileManager.default
        return allPaths.allSatisfy { path in
            guard fileManager.isReadableFile(atPath: path),
                  let attributes = try? fileManager.attributesOfItem(atPath: path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber else {
                return false
            }
            return size.int64Value > 0
        }
    }

    var allPaths: [String] {
        [imagePath, trustcachePath, manifestPath]
    }

    func removeCachedFiles() throws {
        let fileManager = FileManager.default
        for path in Set(allPaths) where fileManager.fileExists(atPath: path) {
            try fileManager.removeItem(atPath: path)
        }
    }
}

struct DDIDownloadItem {
    let name: String
    let destinationPath: String
    let url: URL
}

enum DDIDownloadCatalog {
    private static let baseURL = URL(string: "https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/Xcode_iOS_DDI_Personalized")!

    static func items(for paths: DDIPaths) -> [DDIDownloadItem] {
        [
            DDIDownloadItem(name: "BuildManifest.plist", destinationPath: paths.manifestPath, url: baseURL.appendingPathComponent("BuildManifest.plist")),
            DDIDownloadItem(name: "Image.dmg", destinationPath: paths.imagePath, url: baseURL.appendingPathComponent("Image.dmg")),
            DDIDownloadItem(name: "Image.dmg.trustcache", destinationPath: paths.trustcachePath, url: baseURL.appendingPathComponent("Image.dmg.trustcache")),
        ]
    }
}

@available(iOS 17.4, *)
public actor DeveloperDiskImageService {

    private static let sharedInstance: DeveloperDiskImageService = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 600
        return DeveloperDiskImageService(session: URLSession(configuration: configuration))
    }()

    public static var shared: DeveloperDiskImageService { sharedInstance }

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func downloadIfNeeded(to paths: DDIPaths, progress: @escaping (Double, String) -> Void = { _, _ in }) async throws {
        if paths.allFilesUsable, Self.hasValidManifest(at: paths.manifestPath) { return }
        try await download(to: paths, progress: progress)
    }

    public func download(to paths: DDIPaths, progress: @escaping (Double, String) -> Void = { _, _ in }) async throws {
        let items = DDIDownloadCatalog.items(for: paths)
        let manager = FileManager.default
        let directory = URL(fileURLWithPath: paths.imagePath).deletingLastPathComponent()
        let staging = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        let total = Double(items.count)
        for (index, item) in items.enumerated() {
            progress(Double(index) / total, "Downloading \(item.name)...")
            let destination = staging.appendingPathComponent(item.name)
            do {
                try await downloadFile(from: item.url, to: destination)
            } catch {
                let cause = error as NSError
                throw StikJITError.ddiDownload("\(item.name): \(cause.localizedDescription) [\(cause.domain):\(cause.code)]")
            }
            progress(Double(index + 1) / total, "\(item.name) ready")
        }
        guard Self.hasValidManifest(at: staging.appendingPathComponent("BuildManifest.plist").path) else {
            throw StikJITError.ddiFilesMissing("Invalid BuildManifest.plist")
        }
        for item in items {
            let source = staging.appendingPathComponent(item.name)
            let destination = URL(fileURLWithPath: item.destinationPath)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: source)
            } else {
                try manager.moveItem(at: source, to: destination)
            }
        }
    }

    private static func hasValidManifest(at path: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identities = dictionary["BuildIdentities"] as? [Any] else { return false }
        return !identities.isEmpty
    }

    private func downloadFile(from url: URL, to destinationURL: URL) async throws {
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (temporaryURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw StikJITError.ddiDownload("invalid response for \(url.absoluteString)")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw StikJITError.ddiDownload("HTTP \(httpResponse.statusCode) for \(url.absoluteString)")
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: temporaryURL.path)
        let length = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard length > 0, response.expectedContentLength <= 0 || length == response.expectedContentLength,
              response.mimeType?.lowercased() != "text/html" else {
            throw StikJITError.ddiFilesMissing("Incomplete or unexpected response for \(url.lastPathComponent)")
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)
    }
}
