import Foundation

/// The Live2D prototype's files on this Mac. Nothing from Live2D ships with DD Reader:
/// `Scripts/setup-live2d.sh` copies Cubism Core, the shaders and the sample models
/// from an SDK the reader downloaded and licensed themselves.
///
///     <root>/runtime/index.html, companion.js, live2dcubismcore.min.js, shaders/
///     <root>/models/<Name>/<Name>.model3.json …
struct Live2DLibrary: Sendable {
    struct Model: Equatable, Sendable {
        let name: String
        /// Path below the root, e.g. `models/Hiyori/Hiyori.model3.json`.
        let entry: String
        let bytes: Int64
    }

    static let scheme = "ddlive2d"
    static let host = "local"

    let root: URL

    static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_LIVE2D_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("DDReader/Live2D", isDirectory: true)
    }

    init(root: URL = Live2DLibrary.defaultRoot()) {
        self.root = root.standardizedFileURL
    }

    static let runtimeFiles = ["runtime/index.html", "runtime/companion.js", "runtime/live2dcubismcore.min.js"]

    /// Runtime files that are not there yet. Empty means the page can load.
    var missingRuntime: [String] {
        Self.runtimeFiles.filter { !FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }

    var isInstalled: Bool { missingRuntime.isEmpty && !models().isEmpty }

    func models() -> [Model] {
        let dir = root.appendingPathComponent("models", isDirectory: true)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.sorted().compactMap { (name: String) -> Model? in
            let folder = dir.appendingPathComponent(name, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
            let entries = files.filter { $0.hasSuffix(".model3.json") }.sorted()
            guard let entry = entries.first(where: { $0 == "\(name).model3.json" }) ?? entries.first else { return nil }
            return Model(name: name, entry: "models/\(name)/\(entry)", bytes: Self.size(of: folder))
        }
    }

    func url(for model: Model) -> String { "\(Self.scheme)://\(Self.host)/\(model.entry)" }

    static var pageURL: URL { URL(string: "\(scheme)://\(host)/runtime/index.html")! }

    /// Total size of the files under `folder`.
    static func size(of folder: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    /// Maps a request path such as `/models/Mao/Mao.moc3` to a file inside the root,
    /// or nil when it would leave the root or names a hidden file.
    func file(forRequestPath path: String) -> URL? {
        guard let decoded = path.removingPercentEncoding else { return nil }
        let parts = decoded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." || $0.hasPrefix(".") || $0.contains("\\") }) else { return nil }
        let target = parts.reduce(root) { $0.appendingPathComponent($1) }.standardizedFileURL
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard target.path.hasPrefix(base) else { return nil }
        return target
    }

    static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "json": "application/json"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "frag", "vert", "glsl", "txt": "text/plain; charset=utf-8"
        case "wav": "audio/wav"
        case "mp3": "audio/mpeg"
        default: "application/octet-stream"
        }
    }
}
