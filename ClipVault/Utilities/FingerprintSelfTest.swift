//
//  FingerprintSelfTest.swift
//  ClipVault
//
//  Debug-only check of keyed fingerprints and their migration.
//  Run: ClipVault.app/Contents/MacOS/ClipVault --selftest-fingerprint
//  Uses an in-memory store and a throwaway key; never touches the Keychain.
//

#if DEBUG
import CoreData
import CryptoKit
import Foundation

enum FingerprintSelfTest {
    static func run() -> Bool {
        EncryptionManager.shared.useEphemeralKeyForTesting()
        let manager = ClipItemManager.shared
        manager.configureForDemoMode()
        let context = manager.getDemoContext()

        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL")  \(name)")
            if !ok { failures += 1 }
        }
        func legacySHA256(_ s: String) -> String {
            SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        // Seed items the way older builds stored them: plain SHA-256 fingerprints.
        let secret = "sk-test-0123456789"
        let legacy = ClipItem(context: context)
        legacy.id = UUID()
        legacy.dateAdded = Date()
        legacy.isPinned = false
        legacy.contentHash = legacySHA256(secret)
        try? legacy.setEncryptedText(secret)

        let broken = ClipItem(context: context)
        broken.id = UUID()
        broken.dateAdded = Date()
        broken.isPinned = false
        broken.contentHash = legacySHA256("unreadable")
        broken.textContent = Data("not a valid ciphertext".utf8)

        do { try context.save() } catch {
            print("FAIL  seed save: \(error)")
            return false
        }

        manager.migrateContentHashesIfNeeded()

        let all = (try? context.fetch(ClipItem.fetchRequest())) ?? []
        let prefix = EncryptionManager.fingerprintPrefix
        check(all.count == 2, "2 seeded items present")
        check(all.allSatisfy { ($0.contentHash ?? "").hasPrefix(prefix) }, "every fingerprint migrated to \(prefix)")
        check(legacy.contentHash != legacySHA256(secret), "secret's plain SHA-256 is gone")
        check(broken.contentHash != legacySHA256("unreadable"), "undecryptable item's plain SHA-256 is gone")
        check(legacy.contentHash == (try? ClipItem.computeHash(for: secret)), "migrated fingerprint matches a fresh one")

        // Real save path: same secret again must dedupe onto the migrated item.
        let again = try? manager.saveClipItem(content: .text(secret), appBundleID: nil)
        let countAfterDupe = (try? context.count(for: ClipItem.fetchRequest())) ?? -1
        check(again?.objectID == legacy.objectID && countAfterDupe == 2, "copying the same secret again dedupes")

        let fresh = try? manager.saveClipItem(content: .text("hello"), appBundleID: nil)
        check((fresh?.contentHash ?? "").hasPrefix(prefix), "new clips get keyed fingerprints")
        check(fresh?.contentHash != legacySHA256("hello"), "new clip fingerprint is not plain SHA-256")

        // Different keys must give different fingerprints for the same content.
        let k1 = EncryptionManager.fingerprintKey(from: SymmetricKey(size: .bits256))
        let k2 = EncryptionManager.fingerprintKey(from: SymmetricKey(size: .bits256))
        check(EncryptionManager.fingerprint(Data(secret.utf8), using: k1)
              != EncryptionManager.fingerprint(Data(secret.utf8), using: k2), "fingerprint depends on the key")

        // Running the migration again changes nothing.
        let before = all.map { $0.contentHash }
        manager.migrateContentHashesIfNeeded()
        check(all.map { $0.contentHash } == before, "second migration is a no-op")

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        return failures == 0
    }
}
#endif
