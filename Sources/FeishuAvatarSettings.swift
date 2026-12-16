import AppKit
import CryptoKit
import SwiftUI

struct SettingsError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

struct RuntimeRequirement {
    let name: String
    let minimum: [Int]
    let candidates: [String]

    func inspect() -> (path: String?, detail: String) {
        let minimumText = minimum.map(String.init).joined(separator: ".")
        var detected: [String] = []
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: path)
            task.arguments = ["--version"]
            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = pipe
            guard (try? task.run()) != nil else { continue }
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            let output = String(decoding: bytes, as: UTF8.self)
            guard task.terminationStatus == 0,
                  let match = output.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) else { continue }
            let version = String(output[match])
            let numbers = version.split(separator: ".").compactMap { Int($0) }
            let required = minimum + Array(repeating: 0, count: 3 - minimum.count)
            if !numbers.lexicographicallyPrecedes(required) { return (path, "\(name) \(version)，满足要求") }
            detected.append(version)
        }
        let found = detected.isEmpty ? "未找到可识别的版本" : "检测到 " + detected.joined(separator: "、")
        return (nil, "\(name) \(minimumText) 或更高（\(found)）")
    }
}

enum AvatarPreset: String, CaseIterable, Identifiable {
    case full, shape, original
    var id: String { rawValue }
    var title: String {
        switch self {
        case .full: "方形头像和群拼图"
        case .shape: "仅方形头像"
        case .original: "飞书原版头像"
        }
    }
}

struct Archive {
    typealias Tree = [String: Any]
    var tree: Tree
    let payload: Data

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.count >= 16 else { throw SettingsError("消息资源头不完整。") }
        func word(_ offset: Int) -> Int {
            (0..<4).reduce(0) { $0 | (Int(data[offset + $1]) << ($1 * 8)) }
        }
        let start = 8 + word(4)
        let size = word(12)
        guard word(0) == 4, start <= data.count, size <= start - 16,
              let header = try JSONSerialization.jsonObject(with: data[16..<16 + size]) as? Tree else {
            throw SettingsError("无法读取这个版本的消息资源。")
        }
        tree = header
        payload = Data(data[start...])
    }

    func entry(_ path: String) throws -> Tree {
        var result = tree
        for part in path.split(separator: "/") {
            guard let child = (result["files"] as? Tree)?[String(part)] as? Tree else {
                throw SettingsError("飞书更新了消息组件，此版本需要适配后才能应用。")
            }
            result = child
        }
        return result
    }

    func range(_ node: Tree) throws -> Range<Int> {
        guard let offset = node["offset"] as? String, let start = Int(offset),
              let size = node["size"] as? Int, start >= 0, size >= 0,
              start <= payload.count, size <= payload.count - start else {
            throw SettingsError("消息资源的位置无效。")
        }
        return start..<start + size
    }

    func data(at path: String) throws -> Data { try payload.subdata(in: range(entry(path))) }

    mutating func replacing(_ replacements: [String: Data]) throws -> Data {
        let changes = try replacements.map { (name, data) in
            (range: try range(entry(name)), data: data)
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var destinations: [Int: (Int, Data)] = [:]
        var position = 0
        var body = Data()
        for change in changes {
            guard position <= change.range.lowerBound else { throw SettingsError("消息资源条目重叠。") }
            body.append(payload[position..<change.range.lowerBound])
            destinations[change.range.lowerBound] = (body.count, change.data)
            body.append(change.data)
            position = change.range.upperBound
        }
        body.append(payload[position...])

        func rewrite(_ node: Tree) throws -> Tree {
            var output = node
            if let files = node["files"] as? Tree {
                output["files"] = try files.mapValues { value -> Any in
                    guard let child = value as? Tree else { throw SettingsError("消息资源目录无效。") }
                    return try rewrite(child)
                }
            } else if let value = node["offset"] as? String, let offset = Int(value) {
                if let (destination, data) = destinations[offset] {
                    output["offset"] = String(destination)
                    output["size"] = data.count
                    if var integrity = node["integrity"] as? Tree,
                       let blockSize = integrity["blockSize"] as? Int, blockSize > 0 {
                        integrity["hash"] = digest(data)
                        integrity["blocks"] = stride(from: 0, to: data.count, by: blockSize).map {
                            digest(Data(data[$0..<min($0 + blockSize, data.count)]))
                        }
                        output["integrity"] = integrity
                    }
                } else {
                    let shift = changes.prefix { $0.range.upperBound <= offset }
                        .reduce(0) { $0 + $1.data.count - $1.range.count }
                    output["offset"] = String(offset + shift)
                }
            }
            return output
        }

        tree = try rewrite(tree)
        let metadata = try JSONSerialization.data(withJSONObject: tree, options: [.sortedKeys, .withoutEscapingSlashes])
        let padded = (metadata.count + 3) & ~3
        var output = Data()
        for value in [4, padded + 8, padded + 4, metadata.count] {
            var word = UInt32(value).littleEndian
            withUnsafeBytes(of: &word) { output.append(contentsOf: $0) }
        }
        output.append(metadata)
        output.append(Data(count: padded - metadata.count))
        output.append(body)
        return output
    }
}

func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct PatchEdit: Decodable {
    let start: Int
    let end: Int
    let data: Data
    init(from decoder: Decoder) throws {
        var item = try decoder.unkeyedContainer()
        start = try item.decode(Int.self)
        end = try item.decode(Int.self)
        data = try item.decode(Data.self)
    }
}

struct ResourceRecipe: Decodable {
    struct Variant: Decodable {
        let sha256: String
        let edits: [PatchEdit]
    }
    let path: String
    let sha256: String
    let variants: [String: Variant]
    let previousFull: String?

    func build(_ variant: Variant, from original: Data) throws -> Data {
        var result = Data()
        var cursor = 0
        for edit in variant.edits {
            guard cursor <= edit.start, edit.start <= edit.end, edit.end <= original.count else {
                throw SettingsError("补丁的字节范围无效。")
            }
            result.append(original[cursor..<edit.start])
            result.append(edit.data)
            cursor = edit.end
        }
        result.append(original[cursor...])
        guard digest(result) == variant.sha256 else { throw SettingsError("补丁校验失败。") }
        return result
    }
}

struct FeishuInstallation {
    var app = URL(fileURLWithPath: "/Applications/Lark.app")
    let fm = FileManager.default
    var framework: URL {
        app.appendingPathComponent("Contents/Frameworks/Lark Framework.framework/Versions/Current").resolvingSymlinksInPath()
    }
    var displayVersion: String {
        let manifest = framework.appendingPathComponent("Resources/manifest.json")
        guard let data = try? Data(contentsOf: manifest),
              let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let product = fields["appVersion"] as? String,
              let build = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else { return version }
        return "\(product)（\(build)）"
    }
    var archive: URL { framework.appendingPathComponent("Resources/webcontent/messenger.asar") }
    var updater: URL { framework.appendingPathComponent("Libraries/darwin_updater") }
    var version: String { Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知版本" }
    var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.electron.lark")
    }

    func assets(_ preset: AvatarPreset, at profile: URL? = nil) throws -> [String: Data] {
        guard let resources = profile ?? Bundle.main.resourceURL else { throw SettingsError("设置 App 缺少样式资源。") }
        let manifest = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resources.appendingPathComponent("assets.json")))
        return try Dictionary(uniqueKeysWithValues: manifest.map { key, path in
            (path, try Data(contentsOf: resources.appendingPathComponent("\(preset.rawValue)-\(key).asset")))
        })
    }

    func searchAssets(_ variant: String, at profile: URL?) throws -> [String: Data] {
        guard let resources = profile ?? Bundle.main.resourceURL else { return [:] }
        let manifest = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resources.appendingPathComponent("assets.json")))
        var result: [String: Data] = [:]
        for (key, path) in manifest {
            let file = resources.appendingPathComponent("\(variant)-\(key).asset")
            if fm.fileExists(atPath: file.path) { result[path] = try Data(contentsOf: file) }
        }
        return result
    }

    func quickSearchStatus() -> (supported: Bool, enabled: Bool) {
        guard let source = try? Archive(archive),
              let recipes = matchingRecipes(source, includePatched: true) else { return (false, false) }
        for recipe in recipes.values where recipe.variants["searchOnly"] != nil {
            let hash = (try? source.data(at: recipe.path)).map(digest)
            return (true, hash == recipe.variants["searchOnly"]?.sha256 ||
                hash == recipe.variants["full"]?.sha256 || hash == recipe.previousFull)
        }
        return (false, false)
    }

    func profileDirectory() throws -> URL {
        try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("FeishuAvatarSettings/Profiles")
    }

    func availableProfiles() -> [URL] {
        let cached = (try? fm.contentsOfDirectory(at: profileDirectory(), includingPropertiesForKeys: nil)) ?? []
        return [Bundle.main.resourceURL].compactMap { $0 }
            + cached.filter { $0.lastPathComponent.hasPrefix("profile-") }
    }

    func matchingRecipes(_ archive: Archive, includePatched: Bool = false) -> [String: ResourceRecipe]? {
        guard let root = Bundle.main.resourceURL else { return nil }
        for name in ["recipes-81010", "recipes-dec10", "recipes"] {
            let url = root.appendingPathComponent("Recipes/" + name + ".json")
            if let data = try? Data(contentsOf: url),
               let recipes = try? JSONDecoder().decode([String: ResourceRecipe].self, from: data),
               !recipes.isEmpty, recipes.values.allSatisfy({ recipe in
                   guard let bytes = try? archive.data(at: recipe.path) else { return false }
                   let hash = digest(bytes)
                   return hash == recipe.sha256 || (includePatched && (
                       hash == recipe.previousFull || recipe.variants.values.contains { $0.sha256 == hash }
                   ))
               }) { return recipes }
        }
        return nil
    }

    func materialize(_ recipes: [String: ResourceRecipe], from source: Archive, at destination: URL) throws {
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for (name, recipe) in recipes {
            let current = try source.data(at: recipe.path)
            let original: Data
            if digest(current) == recipe.sha256 {
                original = current
            } else if let cached = availableProfiles().lazy.compactMap({ profile in
                try? self.assets(.original, at: profile)[recipe.path]
            }).first(where: { digest($0) == recipe.sha256 }) {
                original = cached
            } else {
                throw SettingsError("找不到这一飞书构建的原始资源。请先恢复原版资源，再应用新样式。")
            }
            try original.write(to: destination.appendingPathComponent("original-\(name).asset"))
            for (preset, variant) in recipe.variants {
                try recipe.build(variant, from: original).write(to: destination.appendingPathComponent("\(preset)-\(name).asset"))
            }
        }
        try JSONEncoder().encode(recipes.mapValues(\.path)).write(to: destination.appendingPathComponent("assets.json"))
    }

    func inspectAvatarState() -> String {
        guard let source = try? Archive(archive) else { return "未找到飞书消息资源" }
        for profile in availableProfiles() {
            for preset in AvatarPreset.allCases {
                guard let expected = try? assets(preset, at: profile) else { continue }
                let overlay = try? searchAssets(
                    preset == .full ? "fullWithoutSearch" : "searchOnly", at: profile
                )
                if expected.allSatisfy({ path, target in
                    guard let current = try? source.data(at: path) else { return false }
                    return current == target || current == overlay?[path]
                }) {
                    return "当前样式 · " + preset.title
                }
            }
        }
        if matchingRecipes(source) != nil { return "当前样式 · 飞书原版头像（可直接应用）" }
        return "检测到未识别的消息资源 · 应用时会尝试适配"
    }

    static let python = RuntimeRequirement(name: "Python", minimum: [3, 8], candidates: [
        "/opt/homebrew/bin/python3", "/usr/local/bin/python3",
        "/Library/Developer/CommandLineTools/usr/bin/python3", "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"
    ])
    static let node = RuntimeRequirement(name: "Node.js", minimum: [18], candidates: [
        "/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"
    ])

    func assistantPrompt(status: String?, preset: AvatarPreset) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return """
        请帮我排查 lark-wechatUI 在 macOS 上的兼容性问题。
        - macOS：\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
        - 设置 App：\(version)
        - 飞书框架：\(self.version)
        - 想应用的样式：\(preset.title)
        - 检测结果：\(status ?? inspectAvatarState())
        已内置的飞书构建无需安装额外工具。只有自动适配未内置的构建才需要 Python 3.8+ 和 Node.js 18+。
        请先诊断具体原因；如果确实缺工具或版本过低，再给出适用于本机的安装步骤，优先使用当前受维护的版本。如果两个工具都已满足但仍然失败，请检查飞书构建兼容性和 GitHub 最新版本。请保留飞书安装及本机数据，并在任何安装、替换之前说明要做什么。
        项目：https://github.com/Eddy2023a/lark-wechatUI
        """
    }

    func prepare(_ preset: AvatarPreset, quickSearch: Bool = false) throws -> Data? {
        let profiles = try profileDirectory()
        try fm.createDirectory(at: profiles, withIntermediateDirectories: true)
        let name = UUID().uuidString
        let temporary = profiles.appendingPathComponent("tmp-" + name)
        let destination = profiles.appendingPathComponent("profile-" + name)
        defer { try? fm.removeItem(at: temporary) }
        let source = try Archive(archive)
        if let recipes = matchingRecipes(source, includePatched: true) {
            if quickSearch && !recipes.values.contains(where: { $0.variants["searchOnly"] != nil }) {
                throw SettingsError("当前飞书构建暂不支持消息栏快捷搜索。")
            }
            try materialize(recipes, from: source, at: temporary)
            let previous = Dictionary(uniqueKeysWithValues: recipes.values.compactMap { recipe in
                recipe.previousFull.map { (recipe.path, $0) }
            })
            let result = try patchForProfile(preset, at: temporary, previous: previous, quickSearch: quickSearch)
            if result == nil, availableProfiles().contains(where: { profile in
                guard (try? searchAssets("searchOnly", at: profile).isEmpty) == false else { return false }
                return (try? patchForProfile(preset, at: profile, quickSearch: quickSearch) == nil) == true
            }) {
                return nil
            }
            try fm.moveItem(at: temporary, to: destination)
            return result
        }
        if quickSearch { throw SettingsError("当前飞书构建暂不支持消息栏快捷搜索。") }
        for profile in availableProfiles() {
            if let result = try? compatibleProfile(preset, at: profile) { return result }
        }
        guard let resources = Bundle.main.resourceURL else { throw SettingsError("找不到本地补丁生成器。") }
        let script = resources.appendingPathComponent("Rebase/rebase_profile.py")
        guard fm.fileExists(atPath: script.path) else {
            throw SettingsError("设置 App 的适配脚本缺失。请从 GitHub Releases 重新下载安装包。")
        }
        let pythonCheck = Self.python.inspect()
        let nodeCheck = Self.node.inspect()
        guard let python = pythonCheck.path, let node = nodeCheck.path else {
            throw SettingsError("此飞书构建需要额外适配。\n\(pythonCheck.detail)\n\(nodeCheck.detail)")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: python)
        task.arguments = [script.path, archive.path, temporary.path, node]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0,
              let result = try? compatibleProfile(preset, at: temporary) else {
            let reason = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
                .last.map(String.init) ?? ""
            let detail = reason.contains("应唯一匹配") ? "\n" + reason : ""
            throw SettingsError("已有 \(pythonCheck.detail)；\(nodeCheck.detail)。飞书组件识别或校验失败，请查看 GitHub 是否有新版本。\(detail)")
        }
        try fm.moveItem(at: temporary, to: destination)
        return result
    }

    func compatibleProfile(_ preset: AvatarPreset, at profile: URL?) throws -> Data?? {
        return .some(try patchForProfile(preset, at: profile))
    }

    func patchForProfile(_ preset: AvatarPreset, at profile: URL?, previous: [String: String] = [:], quickSearch: Bool = false) throws -> Data? {
        var source = try Archive(archive)
        let stock = try assets(.original, at: profile)
        let shape = try assets(.shape, at: profile)
        let full = try assets(.full, at: profile)
        let fullWithoutSearch = try searchAssets("fullWithoutSearch", at: profile)
        let searchOnly = try searchAssets("searchOnly", at: profile)
        var desired = switch preset { case .full: full; case .shape: shape; case .original: stock }
        if preset == .full && !quickSearch {
            desired.merge(fullWithoutSearch) { _, replacement in replacement }
        } else if preset != .full && quickSearch {
            desired.merge(searchOnly) { _, replacement in replacement }
        }
        var replacements: [String: Data] = [:]
        for (path, target) in desired {
            let current = try source.data(at: path)
            guard current == stock[path] || current == shape[path] || current == full[path] ||
                current == fullWithoutSearch[path] || current == searchOnly[path] ||
                previous[path] == digest(current) else {
                throw SettingsError("当前飞书的消息组件与内置样式不兼容，安装文件未改动。")
            }
            if current != target { replacements[path] = target }
        }
        return replacements.isEmpty ? nil : try source.replacing(replacements)
    }

    func apply(_ preset: AvatarPreset, quickSearch: Bool) throws -> Bool {
        guard running.isEmpty else { throw SettingsError("请先完全退出飞书，再应用设置。") }
        let target = archive
        let previous = try Data(contentsOf: target)
        guard let patched = try prepare(preset, quickSearch: quickSearch) else { return false }
        let backupRoot = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("FeishuAvatarSettings/Backups")
        try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        let backup = backupRoot.appendingPathComponent("\(digest(previous)).asar")
        if !fm.fileExists(atPath: backup.path) { try previous.write(to: backup, options: [.atomic]) }
        guard running.isEmpty else { throw SettingsError("飞书已重新启动，设置尚未写入。") }
        guard target == archive, try Data(contentsOf: target) == previous else {
            throw SettingsError("飞书资源在检测期间发生变化，请重新应用。")
        }
        try patched.write(to: target, options: [.atomic])
        return true
    }

    func updateMode() throws -> Int {
        let attributes = try fm.attributesOfItem(atPath: updater.path)
        guard let mode = attributes[.posixPermissions] as? NSNumber else {
            throw SettingsError("无法读取飞书更新程序的权限。")
        }
        return mode.intValue
    }

    func setUpdateBlocked(_ blocked: Bool) throws {
        guard app.path != "/Applications/Lark.app" || running.isEmpty else { throw SettingsError("请先完全退出飞书，再修改自动更新设置。") }
        let mode = try updateMode()
        let key = "updaterOriginalMode:" + updater.path
        let preferences = UserDefaults.standard
        if blocked && mode & 0o111 != 0 {
            preferences.set(mode, forKey: key)
            try fm.setAttributes([.posixPermissions: mode & ~0o111], ofItemAtPath: updater.path)
        } else if !blocked && mode & 0o111 == 0 {
            guard let original = preferences.object(forKey: key) as? Int else {
                throw SettingsError("缺少原始权限记录，无法安全恢复。")
            }
            try fm.setAttributes([.posixPermissions: original], ofItemAtPath: updater.path)
            preferences.removeObject(forKey: key)
        }
    }
}

final class SettingsState: ObservableObject {
    @Published var blocked: Bool?
    @Published var searchSupported = false
    @Published var searchEnabled = false
    @Published var busy = false
    @Published var showSetup = false
    @Published var setupSection = 0
    @Published var needsTools = false
    @Published var environment = ""
    @Published var status = ""
    @Published var diagnostic: String?
    @Published var avatarState = "正在检测头像状态…"
}

struct SettingsView: View {
    private static let officialInstaller = URL(string: "https://sf3-cn.feishucdn.com/obj/ee-appcenter/3fd8c7d1/Feishu-darwin_arm64-8.10.10-signed.dmg")!
    private static let compatibleInstaller = URL(string: "https://github.com/Eddy2023a/lark-wechatUI/releases/download/v1.2.7/macOS-arm64-8.10.10.dmg")!
    let installation = FeishuInstallation()
    @AppStorage("quickSearch") private var quickSearch = false
    @AppStorage("avatarPreset") private var preset: AvatarPreset = .full
    @StateObject private var state = SettingsState()

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text("lark-wechatUI").font(.title.weight(.semibold))
                    Text("飞书设置 · \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知")")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { updateState() } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("重新检测")
            }

            VStack(spacing: 0) {
                setupRow(0, "第一步 · 飞书版本",
                         hasFeishu ? "飞书 \(installation.displayVersion)" : "未安装飞书",
                         icon: "shippingbox", tint: .teal, ready: hasFeishu)
                connector
                setupRow(1, "第二步 · 运行环境",
                         state.searchSupported ? "环境就绪" : state.needsTools ? "缺少头像适配依赖" : "查看兼容性",
                         icon: "gearshape", tint: .indigo, ready: state.searchSupported)
                connector
                setupRow(2, "第三步 · 设置",
                         state.searchEnabled ? "快捷搜索已启用" : "头像和快捷搜索",
                         icon: "slider.horizontal.3", tint: .purple, ready: state.searchEnabled)
            }
            .padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))

            HStack(spacing: 12) {
                Image(systemName: state.searchEnabled ? "checkmark.circle.fill" : "bolt.fill")
                    .font(.title2)
                    .foregroundStyle(state.searchEnabled ? Color.green : Color.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.searchEnabled ? "快捷搜索已生效" : state.searchSupported ? "可以应用设置" : "检查飞书兼容性")
                        .font(.headline)
                    if !state.status.isEmpty {
                        Text(state.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                Spacer()
                if state.busy { ProgressView().controlSize(.small) }
                Button(state.searchEnabled ? "打开飞书" : state.searchSupported ? "应用设置" : "查看详情") {
                    if state.searchEnabled { NSWorkspace.shared.open(installation.app) }
                    else { openSetup(state.searchSupported ? 2 : 0) }
                }.buttonStyle(.borderedProminent)
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(width: 540, height: 520)
        .disabled(state.busy)
        .sheet(isPresented: $state.showSetup) { setupSheet }
        .onAppear { updateState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !state.busy { updateState() }
        }
    }

    private var connector: some View {
        HStack {
            Image(systemName: "arrow.down").font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary).frame(width: 38)
            Spacer()
        }.accessibilityHidden(true)
    }

    private func setupRow(_ section: Int, _ title: String, _ value: String,
                          icon: String, tint: Color, ready: Bool) -> some View {
        Button { openSetup(section) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 38, height: 38)
                    .background(tint, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.callout).foregroundStyle(.secondary)
                    HStack(spacing: 7) {
                        Text(value).font(.headline)
                        if ready { Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true) }
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.frame(minHeight: 62).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func openSetup(_ section: Int) {
        state.setupSection = section
        state.showSetup = true
    }

    private var hasFeishu: Bool {
        FileManager.default.fileExists(atPath: installation.app.path)
    }

    private var installerLinks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Link("下载兼容版 8.10.10（Apple 芯片）", destination: Self.compatibleInstaller)
                .buttonStyle(.borderedProminent)
            Link("备用：飞书官方下载", destination: Self.officialInstaller)
        }
    }

    private var setupSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(["飞书版本", "运行环境", "设置"][state.setupSection]).font(.title2.weight(.semibold))
            if state.setupSection == 0 {
                Text(hasFeishu ? "当前版本：\(installation.displayVersion)" : "未检测到飞书")
                Text(state.searchSupported ? "此构建支持快捷搜索。" : "当前构建尚未匹配快捷搜索配方。")
                    .foregroundStyle(.secondary)
                if !state.searchSupported {
                    installerLinks
                }
            } else if state.setupSection == 1 {
                Text(state.environment)
                if state.needsTools {
                    Button("安装头像适配依赖") { installMissingTools() }
                }
            } else {
                GroupBox("头像") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("头像样式", selection: $preset) {
                            ForEach(AvatarPreset.allCases) { Text($0.title).tag($0) }
                        }
                        Button("应用头像并重启") { applySettings(enableSearch: state.searchEnabled) }
                            .disabled(!hasFeishu)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("快捷搜索") {
                    VStack(alignment: .leading, spacing: 8) {
                        if state.searchSupported {
                            Text(state.searchEnabled ? "快捷搜索已启用" : "当前飞书支持快捷搜索")
                                .foregroundStyle(.secondary)
                            Button(state.searchEnabled ? "关闭快捷搜索" : "启用快捷搜索") {
                                applySettings(enableSearch: !state.searchEnabled, keepAvatar: true)
                            }.buttonStyle(.borderedProminent)
                        } else {
                            Text("当前构建尚未匹配。可下载已验证的 8.10.10 构建。").foregroundStyle(.secondary)
                            installerLinks
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Toggle("屏蔽飞书自动安装更新", isOn: Binding(
                    get: { state.blocked ?? false },
                    set: { enabled in
                        runManaged {
                            try installation.setUpdateBlocked(enabled)
                            return enabled ? "已停止本机更新程序" : "已恢复本机更新程序"
                        }
                    }
                )).disabled(state.blocked == nil)
            }
            if !state.status.isEmpty {
                Text(state.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Divider()
            HStack {
                Button("关闭") { state.showSetup = false }
                Spacer()
                Button("重新检测") { updateState() }.buttonStyle(.bordered)
            }
        }
        .padding(24).frame(width: 420).disabled(state.busy)
    }

    private func applySettings(enableSearch: Bool, keepAvatar: Bool = false) {
        let selected = keepAvatar ? (AvatarPreset.allCases.first {
            state.avatarState == "当前样式 · " + $0.title
        } ?? preset) : preset
        runManaged {
            _ = try installation.apply(selected, quickSearch: enableSearch)
            DispatchQueue.main.async { quickSearch = enableSearch }
            if enableSearch {
                guard installation.quickSearchStatus().enabled else {
                    throw SettingsError("快捷搜索资源回读失败。")
                }
                return "设置已应用，快捷搜索资源验证通过"
            }
            return "已应用" + selected.title
        }
    }

    func updateState() {
        state.blocked = (try? installation.updateMode()).map { $0 & 0o111 == 0 }
        state.avatarState = installation.inspectAvatarState()
        let status = installation.quickSearchStatus()
        if UserDefaults.standard.object(forKey: "quickSearch") == nil { quickSearch = status.enabled }
        state.needsTools = false
        if !FileManager.default.fileExists(atPath: installation.app.path) {
            state.environment = "未检测到飞书"
        } else if status.supported {
            state.environment = "快捷搜索构建匹配，可直接应用"
        } else {
            let python = FeishuInstallation.python.inspect()
            let node = FeishuInstallation.node.inspect()
            state.needsTools = python.path == nil || node.path == nil
            state.environment = "快捷搜索构建未匹配。头像适配工具：\(python.detail)；\(node.detail)"
        }
        state.searchSupported = status.supported
        state.searchEnabled = status.enabled
    }

    func installMissingTools() {
        let brew = "/opt/homebrew/bin/brew"
        guard FileManager.default.isExecutableFile(atPath: brew) else {
            state.status = "自动安装依赖需要 Homebrew。安装 Homebrew 后可在这里重试。"
            return
        }
        state.busy = true
        state.status = "正在通过 Homebrew 安装缺失的头像适配依赖…"
        DispatchQueue.global(qos: .userInitiated).async {
            var packages: [String] = []
            if FeishuInstallation.python.inspect().path == nil { packages.append("python") }
            if FeishuInstallation.node.inspect().path == nil { packages.append("node") }
            let message: String
            do {
                if !packages.isEmpty {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: brew)
                    process.arguments = ["install"] + packages
                    try process.run()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        throw SettingsError("Homebrew 安装失败，退出码 \(process.terminationStatus)。")
                    }
                }
                guard FeishuInstallation.python.inspect().path != nil,
                      FeishuInstallation.node.inspect().path != nil else {
                    throw SettingsError("安装后仍无法检测到所需版本的 Python 或 Node.js。")
                }
                message = "头像适配依赖已就绪，可以应用头像设置。"
            } catch {
                message = error.localizedDescription
            }
            DispatchQueue.main.async {
                state.status = message
                updateState()
                state.busy = false
            }
        }
    }

    func runManaged(_ operation: @escaping () throws -> String) {
        guard !state.busy else { return }
        state.busy = true
        state.diagnostic = nil
        state.status = "正在检查飞书。如出现退出确认，请确认后等待应用完成。"
        let running = installation.running
        running.forEach { _ = $0.terminate() }
        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = Date().addingTimeInterval(35)
            while !installation.running.isEmpty && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.2)
            }
            guard installation.running.isEmpty else {
                DispatchQueue.main.async {
                    state.status = "飞书仍在运行。确认退出后，可再点一次应用。"
                    state.diagnostic = state.status
                    state.busy = false
                }
                return
            }
            let result: String
            let succeeded: Bool
            let diagnostic: String?
            do {
                result = try operation() + "。"
                succeeded = true
                diagnostic = nil
            } catch {
                result = error.localizedDescription
                succeeded = false
                let code = (error as NSError).code
                diagnostic = (error as? SettingsError)?.errorDescription ?? "应用失败，系统错误码 \(code)"
            }
            DispatchQueue.main.async {
                let shouldOpen = succeeded || !running.isEmpty
                let launchRequested = !shouldOpen || NSWorkspace.shared.open(installation.app)
                state.diagnostic = diagnostic
                state.status = launchRequested ? result : result + " 无法请求打开飞书，请用「打开飞书」重试。"
                updateState()
                state.busy = false
            }
        }
    }

}

@main
struct AvatarSettingsApp: App {
    init() {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--verify-fixture" {
            do {
                let installation = FeishuInstallation(app: URL(fileURLWithPath: CommandLine.arguments[2]))
                let fixture = try Archive(installation.archive)
                let comparison = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: comparison) }
                let profile: URL?
                if let recipes = installation.matchingRecipes(fixture) {
                    try installation.materialize(recipes, from: fixture, at: comparison)
                    profile = comparison
                } else {
                    profile = nil
                }
                for preset in AvatarPreset.allCases {
                    var expected = try installation.assets(preset, at: profile)
                    if preset == .full {
                        expected.merge(try installation.searchAssets("fullWithoutSearch", at: profile)) { _, replacement in replacement }
                    }
                    let patched = try installation.prepare(preset)
                    if let patched {
                        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
                        defer { try? FileManager.default.removeItem(at: temp) }
                        try patched.write(to: temp)
                        let result = try Archive(temp)
                        for (path, bytes) in expected {
                            guard try result.data(at: path) == bytes else { throw SettingsError("资源回读失败。") }
                        }
                    } else {
                        guard try expected.allSatisfy({ try fixture.data(at: $0.key) == $0.value }) else {
                            throw SettingsError("缺少需要写入的补丁。")
                        }
                    }
                }
                if installation.quickSearchStatus().supported, let profile {
                    let stockArchive = try Data(contentsOf: installation.archive)
                    defer { try? stockArchive.write(to: installation.archive, options: .atomic) }
                    for preset in AvatarPreset.allCases {
                        for enabled in [true, false] {
                            guard let change = try installation.patchForProfile(preset, at: profile, quickSearch: enabled) else {
                                throw SettingsError("快捷搜索开关未修改消息资源。")
                            }
                            try change.write(to: installation.archive, options: .atomic)
                            guard installation.quickSearchStatus().enabled == enabled else {
                                throw SettingsError("快捷搜索状态回读失败。")
                            }
                        }
                    }
                    print("Quick search activation and removal verified for all avatar presets")
                }
                let mode = try installation.updateMode()
                try installation.setUpdateBlocked(true)
                guard try installation.updateMode() & 0o111 == 0 else { throw SettingsError("更新开关测试失败。") }
                try installation.setUpdateBlocked(false)
                guard try installation.updateMode() == mode else { throw SettingsError("更新权限恢复测试失败。") }
                print("Archive presets and reversible update blocker verified")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(error.localizedDescription.utf8))
                exit(1)
            }
        }
    }
    var body: some Scene {
        WindowGroup("lark-wechatUI") { SettingsView() }
            .windowResizability(.contentSize)
    }
}
