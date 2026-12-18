// Run from the repository root with the system Swift interpreter on the release Mac.
// Only the public verification key goes into the checkout. The private key never leaves Keychain.
import CryptoKit
import Foundation
import Security

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
let bootstrap = args.count == 2 && args[1] == "--init"
if !bootstrap && args.count != 3 { fail("Usage: swift desktop/platform/sign-release.swift --init | VERSION DIST_DIRECTORY") }
let publicURL = URL(fileURLWithPath:"desktop/update-key.pub")
let lookup: [String:Any] = [
    kSecClass as String:kSecClassGenericPassword,
    kSecAttrService as String:"app.origin.spotifyimport.release.ed25519",
    kSecAttrAccount as String:"Origin desktop releases",
    kSecAttrSynchronizable as String:false
]
typealias Key = Curve25519.Signing.PrivateKey
var item: CFTypeRef?
var query = lookup
query[kSecReturnData as String] = true
let status = SecItemCopyMatching(query as CFDictionary, &item)
let key: Key
if status == errSecItemNotFound && bootstrap && !FileManager.default.fileExists(atPath:publicURL.path) {
    key = Key()
    var attributes = lookup
    attributes[kSecValueData as String] = key.rawRepresentation
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let result = SecItemAdd(attributes as CFDictionary,nil)
    guard result == errSecSuccess else { fail("Cannot store release key in Keychain (\(result))") }
} else if status == errSecSuccess, let bytes=item as? Data {
    key = try Key(rawRepresentation:bytes)
} else {
    fail("Release key unavailable in the login Keychain (\(status)). Check the signing account.")
}

let publicText = key.publicKey.rawRepresentation.base64EncodedString() + "\n"
if bootstrap && !FileManager.default.fileExists(atPath:publicURL.path) {
    try publicText.write(to:publicURL,atomically:true,encoding:.utf8)
}
guard try String(contentsOf:publicURL,encoding:.utf8) == publicText else {fail("Release key mismatch")}
if bootstrap { print("Origin update key ready in Keychain");exit(0) }

let version=args[1]
guard version.range(of:#"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"#,options:.regularExpression) != nil else {fail("Expected a stable version")}
let dist=URL(fileURLWithPath:args[2],isDirectory:true)
guard let app=Bundle(url:dist.appendingPathComponent("Origin.app")),
      app.bundleIdentifier == "app.origin.spotifyimport",
      app.infoDictionary?["CFBundleShortVersionString"] as? String == version else {fail("Unexpected bundle version")}
let signerFile = "desktop/release-signer.sha1"
if FileManager.default.fileExists(atPath:signerFile) {
    let signer = try String(contentsOfFile:signerFile,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
    guard signer.range(of:"^[0-9A-Fa-f]{40}$",options:.regularExpression) != nil else { fail("Invalid signing certificate pin") }
    let check = Process()
    check.executableURL = URL(fileURLWithPath:"/usr/bin/codesign")
    check.arguments = ["--verify","--deep","--strict","-R=certificate leaf = H\"" + signer + "\"","--",app.bundlePath]
    try check.run()
    check.waitUntilExit()
    guard check.terminationStatus == 0 else { fail("The release signer changed") }
}
let cargo=try String(contentsOfFile:"desktop/Cargo.toml",encoding:.utf8)
guard cargo.components(separatedBy:"\n").contains("version = \"\(version)\"") else {fail("Unexpected Rust version")}
struct Artifact: Codable {
    let size: Int
    let sha256: String
}
struct Release: Codable {
    let product: String
    let version: String
    let assets: [String:Artifact]
}
var assets=[String:Artifact]()
for name in ["Origin-Mac.dmg","Origin-Setup.exe","Origin-Mac.zip","Origin-Windows.exe"] {
    let data=try Data(contentsOf:dist.appendingPathComponent(name))
    guard data.count>1024*1024 && data.count<=128*1024*1024 else {fail("Invalid size for \(name)")}
    let hash=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    assets[name]=Artifact(size:data.count,sha256:hash)
}
let encoder=JSONEncoder()
encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
let payload=try encoder.encode(Release(product:"app.origin.spotifyimport",version:version,assets:assets))
let signature=try key.signature(for:payload)
guard key.publicKey.isValidSignature(signature,for:payload) else {fail("Signature verification failed")}
let envelope=try encoder.encode(["payload":payload.base64EncodedString(),"signature":signature.base64EncodedString()])
try envelope.write(to:dist.appendingPathComponent("Origin-update.json"),options:.atomic)
print("Signed Origin \(version) update metadata")
