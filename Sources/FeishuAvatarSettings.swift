import AppKit
import CryptoKit
import SwiftUI

struct SettingsError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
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

struct FeishuInstallation {
    var app = URL(fileURLWithPath: "/Applications/Lark.app")
    let fm = FileManager.default
    var framework: URL {
        app.appendingPathComponent("Contents/Frameworks/Lark Framework.framework/Versions/Current").resolvingSymlinksInPath()
    }
    var archive: URL { framework.appendingPathComponent("Resources/webcontent/messenger.asar") }
    var updater: URL { framework.appendingPathComponent("Libraries/darwin_updater") }
    var version: String { Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知版本" }
    var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.electron.lark")
    }

    func assets(_ preset: AvatarPreset) throws -> [String: Data] {
        guard let resources = Bundle.main.resourceURL else { throw SettingsError("设置 App 缺少样式资源。") }
        let manifest = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resources.appendingPathComponent("assets.json")))
        return try Dictionary(uniqueKeysWithValues: manifest.map { key, path in
            (path, try Data(contentsOf: resources.appendingPathComponent("\(preset.rawValue)-\(key).asset")))
        })
    }

    func prepare(_ preset: AvatarPreset) throws -> Data? {
        var source = try Archive(archive)
        let stock = try assets(.original)
        let shape = try assets(.shape)
        let full = try assets(.full)
        let desired = switch preset { case .full: full; case .shape: shape; case .original: stock }
        var replacements: [String: Data] = [:]
        for (path, target) in desired {
            let current = try source.data(at: path)
            guard current == stock[path] || current == shape[path] || current == full[path] else {
                throw SettingsError("当前飞书的消息组件与内置样式不兼容，安装文件未改动。")
            }
            if current != target { replacements[path] = target }
        }
        return replacements.isEmpty ? nil : try source.replacing(replacements)
    }

    func apply(_ preset: AvatarPreset) throws -> Bool {
        guard running.isEmpty else { throw SettingsError("请先完全退出飞书，再应用设置。") }
        guard let patched = try prepare(preset) else { return false }
        let backupRoot = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("FeishuAvatarSettings/Backups")
        try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        let previous = try Data(contentsOf: archive)
        let backup = backupRoot.appendingPathComponent("\(digest(previous)).asar")
        if !fm.fileExists(atPath: backup.path) { try previous.write(to: backup, options: [.atomic]) }
        guard running.isEmpty else { throw SettingsError("飞书已重新启动，设置尚未写入。") }
        try patched.write(to: archive, options: [.atomic])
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
    @Published var busy = false
    @Published var status = ""
}

struct SettingsView: View {
    let installation = FeishuInstallation()
    @AppStorage("avatarPreset") private var preset: AvatarPreset = .full
    @StateObject private var state = SettingsState()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.square.filled.and.at.rectangle")
                    .font(.system(size: 32)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("lark-wechatUI").font(.title2.bold())
                    Text("飞书 \(installation.version) · 仅本机").foregroundStyle(.secondary)
                }
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("头像样式", selection: $preset) {
                        ForEach(AvatarPreset.allCases) { Text($0.title).tag($0) }
                    }
                    Text("会话列表 44 × 44，聊天头像沿用原尺寸。群拼图使用本地缓存，约 24 小时更新一次。")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("应用头像设置") {
                        run {
                            try installation.apply(preset) ? "头像设置已应用。打开飞书即可查看。" : "当前已是所选头像样式。"
                        }
                    }.buttonStyle(.borderedProminent)
                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("屏蔽飞书自动安装更新", isOn: Binding(
                        get: { state.blocked ?? false },
                        set: { enabled in
                            run {
                                try installation.setUpdateBlocked(enabled)
                                return enabled ? "已停止本机更新程序。" : "已恢复本机更新程序。"
                            }
                        }
                    )).disabled(state.blocked == nil)
                    Text("此开关控制本机更新程序。飞书仍可能显示更新提醒，也可以手动更换安装包。")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("退出飞书") {
                    let running = installation.running
                    if running.isEmpty { state.status = "飞书已退出。" }
                    else {
                        running.forEach { _ = $0.terminate() }
                        state.status = "已请求退出。若飞书弹出确认窗口，请确认后再应用。"
                    }
                }
                Button("打开飞书") {
                    NSWorkspace.shared.openApplication(at: installation.app, configuration: .init()) { _, err in
                        if let err { DispatchQueue.main.async { state.status = err.localizedDescription } }
                    }
                }
                Spacer()
                if state.busy { ProgressView().controlSize(.small) }
            }
            if !state.status.isEmpty { Text(state.status).font(.callout).textSelection(.enabled) }
            Text("飞书更新后可再次应用。遇到组件已变更的版本，App 会保留安装文件并提示适配。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 460)
        .disabled(state.busy)
        .onAppear { updateState() }
    }

    func updateState() { state.blocked = (try? installation.updateMode()).map { $0 & 0o111 == 0 } }

    func run(_ operation: @escaping () throws -> String) {
        state.busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result: String
            do { result = try operation() } catch { result = error.localizedDescription }
            DispatchQueue.main.async {
                state.status = result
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
                for preset in AvatarPreset.allCases {
                    guard let patched = try installation.prepare(preset) else { continue }
                    let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: temp) }
                    try patched.write(to: temp)
                    let result = try Archive(temp)
                    for (path, expected) in try installation.assets(preset) {
                        guard try result.data(at: path) == expected else { throw SettingsError("资源回读失败。") }
                    }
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
