import CryptoKit
import Foundation

struct Payload: Encodable {
    let schema = 1
    let sequence: Int
    let sha: String
    let tag: String
    let sha256: String
    let size: Int
    let platform: String
    let protocolVersion = 1
}

struct Manifest: Encodable {
    let payload: Data
    let signature: Data
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("sign.swift: \(message)\n".utf8))
    exit(1)
}

func sign() throws {
    let arguments = CommandLine.arguments
    guard arguments.count == 5 else {
        fail("Usage: swift sign.swift <path-to-binary> <SHA> <sequence> <manifest-output-path>")
    }

    let sha = arguments[2]
    guard sha.utf8.count == 40, sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
        fail("Expected a 40-character lowercase hexadecimal upstream SHA.")
    }
    guard let sequence = Int(arguments[3]), sequence > 0, String(sequence) == arguments[3] else {
        fail("Expected a positive decimal sequence.")
    }

    guard let encodedKey = ProcessInfo.processInfo.environment["MURMO_ENGINE_SIGNING_KEY"],
          let keyBytes = Data(base64Encoded: encodedKey), keyBytes.count == 32,
          let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: keyBytes) else {
        fail("MURMO_ENGINE_SIGNING_KEY must contain a base64-encoded raw Ed25519 private key.")
    }
    guard let publicKeyText = try? String(contentsOfFile: "public-key.txt", encoding: .utf8),
          let publicKey = Data(base64Encoded: publicKeyText.trimmingCharacters(in: .whitespacesAndNewlines)),
          publicKey == privateKey.publicKey.rawRepresentation else {
        fail("The signing key does not match public-key.txt in the checkout.")
    }

    let binary = try FileHandle(forReadingFrom: URL(fileURLWithPath: arguments[1]))
    defer { try? binary.close() }
    var hasher = SHA256()
    var size = 0
    while let chunk = try binary.read(upToCount: 1024 * 1024), !chunk.isEmpty {
        hasher.update(data: chunk)
        size += chunk.count
        guard size <= 32 * 1024 * 1024 else { fail("Engine exceeds the 32 MiB client limit.") }
    }
    guard size > 0 else {
        fail("The engine binary is empty.")
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let payload = try encoder.encode(Payload(
        sequence: sequence,
        sha: sha,
        tag: "engine-\(sequence)",
        sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(),
        size: size,
        platform: URL(fileURLWithPath: arguments[1]).lastPathComponent == "murmo-engine.exe" ? "windows-x64" : "macos-arm64"
    ))
    let signature = try privateKey.signature(for: payload)
    let manifest = try encoder.encode(Manifest(payload: payload, signature: signature))
    try manifest.write(to: URL(fileURLWithPath: arguments[4]), options: .atomic)
}

do {
    try sign()
} catch {
    fail("Could not read the binary or write its signed manifest.")
}
