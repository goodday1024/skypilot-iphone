//
//  DeveloperDiskImageService.swift
//  iPhoneUse
//

import Foundation

final class DeveloperDiskImageService {
    static let shared = DeveloperDiskImageService()
    static let directoryURL = URL.documentsDirectory.appendingPathComponent("DDI", isDirectory: true)

    static var filesAreReady: Bool {
        downloadItems.allSatisfy {
            FileManager.default.fileExists(atPath: directoryURL.appendingPathComponent($0.fileName).path)
        } && (try? String(contentsOf: mountMethodURL, encoding: .utf8)) == mountMethod.rawValue
    }

    static var usesCryptexDDI: Bool {
        mountMethod == .cryptex
    }

    private let fileManager: FileManager
    private let session: URLSession

    init(fileManager: FileManager = .default, session: URLSession = .shared) {
        self.fileManager = fileManager
        self.session = session
    }

    func downloadMissingFiles() async throws {
        let installedMethod = try? String(contentsOf: Self.mountMethodURL, encoding: .utf8)
        let replaceFiles = installedMethod != Self.mountMethod.rawValue

        if !Self.usesCryptexDDI {
            try removeCryptexOnlyFiles()
        }

        for item in Self.downloadItems {
            let destinationURL = Self.directoryURL.appendingPathComponent(item.fileName)
            guard replaceFiles || !fileManager.fileExists(atPath: destinationURL.path) else {
                continue
            }
            try await download(item: item, to: destinationURL)
        }
        try Self.mountMethod.rawValue.write(to: Self.mountMethodURL, atomically: true, encoding: .utf8)
    }

    /// Tries each mirror in order. A redirect from github.com to raw.githubusercontent.com
    /// caused NSURLErrorBadURL on some iOS networks, so the direct raw host is primary.
    private func download(item: DDIDownloadItem, to destinationURL: URL) async throws {
        var lastError: Error?
        for urlString in item.urlStrings {
            do {
                try await downloadFile(from: urlString, to: destinationURL)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? DDIDownloadError.invalidURL(item.urlStrings.first ?? "")
    }

    func downloadFile(from urlString: String, to destinationURL: URL) async throws {
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "https" else {
            throw DDIDownloadError.invalidURL(urlString)
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.setValue("SkyPilot/1.0 (iPhone)", forHTTPHeaderField: "User-Agent")
        let (temporaryURL, response) = try await session.download(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw DDIDownloadError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw DDIDownloadError.badStatus(httpResponse.statusCode)
        }

        try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.moveItem(at: temporaryURL, to: destinationURL)
    }

    func redownload(progressHandler: ((Double, String) -> Void)? = nil) async throws {
        let totalStages = Double(Self.downloadItems.count + 1)
        var completedStages = 0.0

        progressHandler?(0.0, "正在清理旧的开发者镜像…")
        if fileManager.fileExists(atPath: Self.mountMethodURL.path) {
            try fileManager.removeItem(at: Self.mountMethodURL)
        }
        if !Self.usesCryptexDDI {
            try removeCryptexOnlyFiles()
        }
        let completionMarker = Self.directoryURL.appendingPathComponent("Image.dmg.root_hash")
        if fileManager.fileExists(atPath: completionMarker.path) {
            try fileManager.removeItem(at: completionMarker)
        }
        for item in Self.downloadItems {
            let fileURL = Self.directoryURL.appendingPathComponent(item.fileName)
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.removeItem(at: fileURL)
            }
        }

        completedStages += 1.0
        progressHandler?(completedStages / totalStages, "开始下载开发者镜像…")

        for item in Self.downloadItems {
            progressHandler?(completedStages / totalStages, "正在下载 \(item.name)…")
            let destinationURL = Self.directoryURL.appendingPathComponent(item.fileName)
            try await download(item: item, to: destinationURL)
            completedStages += 1.0
            progressHandler?(completedStages / totalStages, "\(item.name) 已就绪")
        }

        try Self.mountMethod.rawValue.write(to: Self.mountMethodURL, atomically: true, encoding: .utf8)

        progressHandler?(1.0, "开发者镜像下载完成。")
    }

    private func removeCryptexOnlyFiles() throws {
        for fileName in Self.cryptexOnlyFileNames {
            let fileURL = Self.directoryURL.appendingPathComponent(fileName)
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.removeItem(at: fileURL)
            }
        }
    }

    private static var mountMethod: DDIMountMethod {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion > 26 || (version.majorVersion == 26 && version.minorVersion >= 4)
            ? .cryptex
            : .personalized
    }

    private static let mountMethodURL = directoryURL.appendingPathComponent("MountMethod")
    private static let cryptexOnlyFileNames = ["Image.dmg.cryptex_info", "Image.dmg.root_hash"]

    private static var downloadItems: [DDIDownloadItem] {
        switch mountMethod {
        case .cryptex:
            return cryptexDownloadItems
        case .personalized:
            return personalizedDownloadItems
        }
    }

    private static func item(_ name: String, _ fileName: String, _ path: String) -> DDIDownloadItem {
        DDIDownloadItem(name: name, fileName: fileName, urlStrings: [
            "https://fastly.jsdelivr.net/gh/doronz88/DeveloperDiskImage@main/\(path)",
            "https://cdn.jsdelivr.net/gh/doronz88/DeveloperDiskImage@main/\(path)",
            "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/refs/heads/main/\(path)",
            "https://github.com/doronz88/DeveloperDiskImage/raw/main/\(path)",
            "https://ghproxy.net/https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/refs/heads/main/\(path)"
        ])
    }

    private static let cryptexDownloadItems: [DDIDownloadItem] = [
        item("Build Manifest", "BuildManifest.plist", "PersonalizedImages/Xcode_iOS_DDI_Cryptex/BuildManifest.plist"),
        item("Image", "Image.dmg", "PersonalizedImages/Xcode_iOS_DDI_Cryptex/Image.dmg"),
        item("TrustCache", "Image.dmg.trustcache", "PersonalizedImages/Xcode_iOS_DDI_Cryptex/Image.dmg.trustcache"),
        item("Cryptex Info", "Image.dmg.cryptex_info", "PersonalizedImages/Xcode_iOS_DDI_Cryptex/Image.dmg.cryptex_info"),
        item("Root Hash", "Image.dmg.root_hash", "PersonalizedImages/Xcode_iOS_DDI_Cryptex/Image.dmg.root_hash")
    ]

    private static let personalizedDownloadItems: [DDIDownloadItem] = [
        item("Build Manifest", "BuildManifest.plist", "PersonalizedImages/Xcode_iOS_DDI_Personalized/BuildManifest.plist"),
        item("Image", "Image.dmg", "PersonalizedImages/Xcode_iOS_DDI_Personalized/Image.dmg"),
        item("TrustCache", "Image.dmg.trustcache", "PersonalizedImages/Xcode_iOS_DDI_Personalized/Image.dmg.trustcache")
    ]
}

private enum DDIMountMethod: String {
    case cryptex
    case personalized
}

private struct DDIDownloadItem {
    let name: String
    let fileName: String
    let urlStrings: [String]
}

enum DDIDownloadError: LocalizedError {
    case invalidURL(String)
    case invalidResponse
    case badStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let string):
            return "下载地址无效：\(string)"
        case .invalidResponse:
            return "开发者镜像服务器返回了无效响应。"
        case .badStatus(let statusCode):
            return "开发者镜像服务器返回 HTTP \(statusCode)。"
        }
    }
}
