import EarbudCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Standard four-entry ZIP shared with the web tool. File access is user initiated.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw TransportError("无法读取文件。") }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
    static func read(_ url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let maximum = 16 * 1024 * 1024 + 16384
        var result = Data()
        while result.count <= maximum {
            guard let part = try handle.read(upToCount: min(1_048_576, maximum + 1 - result.count)),
                !part.isEmpty
            else { break }
            result.append(part)
        }
        guard result.count <= maximum else { throw TransportError("文件过大，请选择原始双耳备份。") }
        return result
    }
}

/// The choice survives alias rotation. This file is independent of pending.json.
enum FlowPreference {
    private static func location() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("Usage", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder.appendingPathComponent("choice.json")
    }
    static func read() -> Data? { try? Data(contentsOf: location()) }
    static func write(_ data: Data?) throws {
        let file = try location()
        if let data {
            try data.write(to: file, options: [.atomic, .completeFileProtection])
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}

/// Keep the minimum necessary receipt across a reboot or a lost callback.
/// Neither an unreadable receipt nor a write failure may authorize a new submit.
struct LicenseUse: Codable, Sendable {
    let license: String
    let nonce: String
    var proof: PendingInstallation?
    var verified = false

    private struct Answer: Decodable {
        let ok: Bool?
        let license, nonce, state, error: String?
    }
    private static func call(_ payload: [String:String]) async throws -> Answer {
        let data = try await LicenseEndpoint.shared.request(payload)
        return try JSONDecoder().decode(Answer.self, from: data)
    }
    static func reserve(_ input: String) async throws -> LicenseUse {
        let code = input.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard code.range(of: "^CDK[A-Z2-7]{32}$", options: .regularExpression) != nil else {
            throw TransportError("请核对 CDK 格式。")
        }
        let nonce = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let answer: Answer
        do {
            answer = try await call(["action":"reserve","code":code,"nonce":nonce,"platform":"ios"])
        } catch {
            throw TransportError("授权未确认，未开始写入。请联系管理员核对占用次数。")
        }
        guard answer.ok == true, answer.nonce == nonce, answer.state == "held",
              let id = answer.license, id.count == 64 else {
            throw TransportError(answer.error == "empty" ? "可用次数已用完，请核对待复核记录。" : "CDK 无效或已停用。")
        }
        return LicenseUse(license:id, nonce:nonce)
    }
    private static func directory() throws -> URL {
        try ReceiptStore.location().deletingLastPathComponent()
    }
    private static func save(_ value: LicenseUse, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        guard try Data(contentsOf:url) == data else { throw TransportError("无法保存授权记录。") }
    }
    func bind(_ proof: PendingInstallation) throws {
        var record = self
        record.proof = proof
        try Self.save(record, to: Self.directory().appendingPathComponent("cdk.json"))
    }
    static func markVerified(_ proof: PendingInstallation) throws {
        let dir = try directory()
        let file = dir.appendingPathComponent("cdk.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return }
        var value = try JSONDecoder().decode(Self.self, from: Data(contentsOf:file))
        guard value.proof == proof, proof.identified else { return }
        value.proof = nil
        value.verified = true
        try save(value, to: dir.appendingPathComponent("confirmed-" + value.nonce + ".json"))
        try FileManager.default.removeItem(at:file)
    }
    static func flush() async {
        guard let dir = try? directory(),
              let files = try? FileManager.default.contentsOfDirectory(at:dir, includingPropertiesForKeys:nil) else { return }
        for file in files where file.lastPathComponent.hasPrefix("confirmed-") {
            guard let data = try? Data(contentsOf:file),
                  let value = try? JSONDecoder().decode(Self.self, from:data), value.verified,
                  let ack = try? await call(["action":"confirm","license":value.license,"nonce":value.nonce]),
                  ack.ok == true, ack.nonce == value.nonce, ack.state == "used" else { continue }
            try? FileManager.default.removeItem(at:file)
        }
    }
}

enum ReceiptStore {
    static func location() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = base.appendingPathComponent("Verification", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try dir.setResourceValues(flags)
        return dir.appendingPathComponent("pending.json")
    }
    static func load() throws -> PendingInstallation? {
        let url = try location()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(PendingInstallation.self, from: Data(contentsOf: url))
    }
    static func reserve(_ pending: PendingInstallation) throws {
        let file = try location()
        guard try load() == nil else { throw TransportError("上次安装仍需复核。") }
        let data = try JSONEncoder().encode(pending)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        guard try load() == pending else { throw TransportError("无法核对安装记录，未提交。") }
    }
    static func verified(_ pending: PendingInstallation) throws {
        guard try load() == pending else { throw TransportError("安装记录发生变化。") }
        try FileManager.default.removeItem(at: location())
    }
}
