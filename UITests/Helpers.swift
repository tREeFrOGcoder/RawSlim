import XCTest

/// In the simulator the folders of all apps lie next to each other.
enum AppFiles {
    static func journal() throws -> URL? {
        let apps = URL(filePath: NSHomeDirectory()).deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil).map { $0.appending(path: "Documents/journal.jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

extension XCTestCase {
    @MainActor func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
