import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication

/// One hidden library. The random library key is stored wrapped by a key derived from the code,
/// so changing the code doesn't re-encrypt anything and a wrong code can't open it.
struct VaultRecord: Codable, Identifiable, Sendable {
    enum Role: String, Codable { case main, decoy }

    let id: UUID
    let role: Role
    var salt: Data
    var rounds: Int
    var wrappedKey: Data
    var codeLength: Int
}

struct UnlockedVault: Sendable {
    let record: VaultRecord
    let key: SymmetricKey
}

@MainActor @Observable
final class Passcodes {
    enum Status { case needsSetup, ready, unavailable }

    static let lengths = [4, 6, 8]
    private static let account = "vaults"
    private static let biometricAccount = "quick"
    nonisolated private static let rounds = 150_000

    private(set) var records: [VaultRecord] = []
    private(set) var status: Status = .unavailable

    /// Where every library folder lives. Its absence means the app was freshly installed.
    nonisolated static var root: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Data", isDirectory: true)
    }

    nonisolated static func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func load() {
        switch Keychain.read(Self.account) {
        case .missing:
            records = []
            status = .needsSetup
        case .unavailable:
            status = .unavailable
        case .found(let data):
            // The keychain survives deleting the app but the files don't: start over in that case.
            guard FileManager.default.fileExists(atPath: Self.root.path) else {
                Keychain.delete(Self.account)
                Keychain.delete(Self.biometricAccount)
                records = []
                status = .needsSetup
                return
            }
            if let decoded = try? JSONDecoder().decode([VaultRecord].self, from: data), !decoded.isEmpty {
                records = decoded
                status = .ready
            } else {
                status = .unavailable
            }
        }
    }

    private func save(_ new: [VaultRecord]) throws {
        try Keychain.write(JSONEncoder().encode(new), account: Self.account)
        records = new
        status = new.isEmpty ? .needsSetup : .ready
    }

    // MARK: Codes

    func create(role: VaultRecord.Role, code: String) async throws -> UnlockedVault {
        let id = UUID()
        let key = SymmetricKey(size: .bits256)
        let record = try await Self.wrap(key, id: id, role: role, code: code)
        try FileManager.default.createDirectory(at: Self.folder(id), withIntermediateDirectories: true)
        try save(records.filter { $0.role != role } + [record])
        return UnlockedVault(record: record, key: key)
    }

    func change(_ vault: UnlockedVault, to code: String) async throws {
        let record = try await Self.wrap(vault.key, id: vault.record.id, role: vault.record.role, code: code)
        try save(records.map { $0.id == record.id ? record : $0 })
    }

    func remove(_ id: UUID) throws {
        if let record = records.first(where: { $0.id == id }), record.role == .main { disableBiometrics() }
        try save(records.filter { $0.id != id })
        try? FileManager.default.removeItem(at: Self.folder(id))
    }

    func hasCode(ofLength length: Int) -> Bool { records.contains { $0.codeLength == length } }
    func hasLongerCode(than length: Int) -> Bool { records.contains { $0.codeLength > length } }

    func unlock(_ code: String) async -> UnlockedVault? {
        let candidates = records.filter { $0.codeLength == code.count }
        guard !candidates.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) {
            for record in candidates {
                let outer = Self.derive(code, salt: record.salt, rounds: record.rounds)
                if let box = try? AES.GCM.SealedBox(combined: record.wrappedKey),
                   let raw = try? AES.GCM.open(box, using: outer, authenticating: Data(record.id.uuidString.utf8)) {
                    return UnlockedVault(record: record, key: SymmetricKey(data: raw))
                }
            }
            return nil
        }.value
    }

    nonisolated private static func wrap(_ key: SymmetricKey, id: UUID, role: VaultRecord.Role,
                                         code: String) async throws -> VaultRecord {
        try await Task.detached(priority: .userInitiated) {
            let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            let outer = derive(code, salt: salt, rounds: rounds)
            let raw = key.withUnsafeBytes { Data($0) }
            guard let wrapped = try AES.GCM.seal(raw, using: outer, authenticating: Data(id.uuidString.utf8)).combined
            else { throw VaultError.saveFailed }
            return VaultRecord(id: id, role: role, salt: salt, rounds: rounds, wrappedKey: wrapped, codeLength: code.count)
        }.value
    }

    nonisolated static func derive(_ code: String, salt: Data, rounds: Int) -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let saltBytes = [UInt8](salt)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count,
                                          saltBytes, saltBytes.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                                          &out, out.count)
        precondition(status == kCCSuccess)
        return SymmetricKey(data: out)
    }

    // MARK: Face ID

    nonisolated static var biometricsAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    func enableBiometrics(_ vault: UnlockedVault) throws {
        let raw = vault.key.withUnsafeBytes { Data($0) }
        try Keychain.writeBiometric(raw, account: Self.biometricAccount)
    }

    func disableBiometrics() { Keychain.delete(Self.biometricAccount) }

    func unlockWithBiometrics() async -> UnlockedVault? {
        guard let record = records.first(where: { $0.role == .main }) else { return nil }
        let account = Self.biometricAccount
        return await Task.detached(priority: .userInitiated) {
            let context = LAContext()
            context.localizedReason = "Unlock"
            guard case .found(let raw) = Keychain.read(account, context: context) else { return nil }
            return UnlockedVault(record: record, key: SymmetricKey(data: raw))
        }.value
    }
}
