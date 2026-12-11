import Foundation

enum ICloudDriveError: LocalizedError {
    case unavailable
    case nameConflict

    var errorDescription: String? {
        switch self {
        case .unavailable: "无法访问 iCloud Drive。请检查 Apple 账户和 iCloud Drive 是否已开启。"
        case .nameConflict: "iCloud Drive 中已有多个同名文件，请调整文件名后再试。"
        }
    }
}

enum ICloudDrive {
    static func containerURL(for containerID: String) throws -> URL {
        guard let url = FileManager.default.url(forUbiquityContainerIdentifier: containerID) else {
            throw ICloudDriveError.unavailable
        }
        return url
    }

    static func export(file: URL, title: String, format: BookFormat, containerID: String) throws -> String {
        let manager = FileManager.default
        let container = try containerURL(for: containerID)
        let documents = container.appending(path: "Documents", directoryHint: .isDirectory)
        try manager.createDirectory(at: documents, withIntermediateDirectories: true)

        let staging = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let stagedFile = staging.appending(path: file.lastPathComponent)
        try manager.copyItem(at: file, to: stagedFile)

        let base = fileStem(title)
        for number in 1...100 {
            let suffix = format.rawValue
            let name = number == 1 ? "\(base).\(suffix)" : "\(base) (\(number)).\(suffix)"
            let destination = documents.appending(path: name)
            if manager.fileExists(atPath: destination.path) { continue }
            do {
                try manager.setUbiquitous(true, itemAt: stagedFile, destinationURL: destination)
                return name
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw ICloudDriveError.nameConflict
    }

    private static func fileStem(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let safe = title.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var limited = ""
        for character in safe {
            let value = String(character)
            if limited.utf8.count + value.utf8.count > 220 { break }
            limited.append(character)
        }
        return limited.isEmpty ? "图书" : limited
    }
}
