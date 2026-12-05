// Registers the Share Extension's App ID and App Store profile through the App Store Connect API.
//
//   swift scripts/asc-share-profile.swift
//
// Inputs, from ~/portty-signing (or $PORTTY_SIGNING_DIR): the single AuthKey_<keyid>.p8, asc_issuer_id
// and dist_cert_id. Finds or creates bundle ID app.portty.mobile.share (IOS, "Portty Share"), then finds
// or creates the IOS_APP_STORE profile "Portty Share App Store" for it with the distribution certificate,
// and saves it as Portty_Share_App_Store.mobileprovision (mode 600) in the signing directory.
// Output is step results only. It never prints the key, the issuer, the JWT or the profile bytes.
// Exit 3 when Apple refuses a call (HTTP status and Apple's error code are printed): 05-11 Task 2 then
// asks the user for the one portal step.

import CryptoKit
import Foundation

let bundleIdentifier = "app.portty.mobile.share"
let bundleName = "Portty Share"
let profileName = "Portty Share App Store"
let profileFile = "Portty_Share_App_Store.mobileprovision"
let api = "https://api.appstoreconnect.apple.com/v1"

func stop(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PORTTY_SIGNING_DIR"]
    ?? NSHomeDirectory() + "/portty-signing")

func readTrimmed(_ name: String) -> String {
    guard let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) else {
        stop("missing \(name) in the signing directory")
    }
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { stop("\(name) is empty") }
    return value
}

let keyFiles = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    .filter { $0.hasPrefix("AuthKey_") && $0.hasSuffix(".p8") }
guard keyFiles.count == 1 else { stop("expected exactly one AuthKey_*.p8, found \(keyFiles.count)") }
let keyID = String(keyFiles[0].dropFirst("AuthKey_".count).dropLast(".p8".count))
let issuer = readTrimmed("asc_issuer_id")
let certID = readTrimmed("dist_cert_id")
guard let signingKey = try? P256.Signing.PrivateKey(pemRepresentation: readTrimmed(keyFiles[0])) else {
    stop("the API key file is not a P-256 PEM key")
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func makeJWT() throws -> String {
    let now = Int(Date().timeIntervalSince1970)
    let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"])
    let claims = try JSONSerialization.data(withJSONObject: [
        "iss": issuer, "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1",
    ] as [String: Any])
    let input = base64URL(header) + "." + base64URL(claims)
    let signature = try signingKey.signature(for: Data(input.utf8))
    return input + "." + base64URL(signature.rawRepresentation)
}

let jwt: String
do { jwt = try makeJWT() } catch { stop("could not sign the API token") }

/// Calls the API and returns the decoded JSON body; any non-2xx exits 3 with status and Apple's error code.
func call(_ method: String, _ path: String, body: [String: Any]? = nil, step: String) async -> [String: Any] {
    guard let url = URL(string: api + path) else { stop("bad URL for \(step)") }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("Bearer " + jwt, forHTTPHeaderField: "Authorization")
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    }
    let data: Data
    let response: URLResponse
    do { (data, response) = try await URLSession.shared.data(for: request) } catch {
        stop("\(step): network error \(error.localizedDescription)")
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    guard (200..<300).contains(status) else {
        let first = (json["errors"] as? [[String: Any]])?.first
        let code = first?["code"] as? String ?? "none"
        let title = first?["title"] as? String ?? ""
        stop("\(step): HTTP \(status), Apple error code \(code) \(title)", code: 3)
    }
    return json
}

func items(_ json: [String: Any]) -> [[String: Any]] { json["data"] as? [[String: Any]] ?? [] }
func attributes(_ item: [String: Any]) -> [String: Any] { item["attributes"] as? [String: Any] ?? [:] }

// Bundle ID. The identifier filter is not an exact match, so compare it here.
let query = "filter%5Bidentifier%5D=\(bundleIdentifier)&limit=200"
let bundle: [String: Any]
if let found = items(await call("GET", "/bundleIds?" + query, step: "bundle id lookup")).first(where: {
    attributes($0)["identifier"] as? String == bundleIdentifier
}) {
    bundle = found
    print("bundle id: exists")
} else {
    let created = await call("POST", "/bundleIds", body: ["data": [
        "type": "bundleIds",
        "attributes": ["identifier": bundleIdentifier, "name": bundleName, "platform": "IOS"],
    ]], step: "bundle id create")
    guard let data = created["data"] as? [String: Any] else { stop("bundle id create: no data in response") }
    bundle = data
    print("bundle id: created")
}
guard let bundleID = bundle["id"] as? String else { stop("bundle id has no resource id") }

// Profile.
let profiles = items(await call("GET", "/bundleIds/\(bundleID)/profiles?limit=200", step: "profile lookup"))
var profile = profiles.first { attributes($0)["name"] as? String == profileName }
if let existing = profile {
    let state = attributes(existing)["profileState"] as? String ?? "unknown"
    guard state == "ACTIVE" else { stop("profile: exists but is \(state); delete it in the portal and re-run", code: 3) }
    print("profile: exists")
} else {
    let created = await call("POST", "/profiles", body: ["data": [
        "type": "profiles",
        "attributes": ["name": profileName, "profileType": "IOS_APP_STORE"],
        "relationships": [
            "bundleId": ["data": ["type": "bundleIds", "id": bundleID]],
            "certificates": ["data": [["type": "certificates", "id": certID]]],
        ],
    ]], step: "profile create")
    profile = created["data"] as? [String: Any]
    print("profile: created")
}

guard let content = profile.flatMap({ attributes($0)["profileContent"] as? String }),
      let bytes = Data(base64Encoded: content) else { stop("profile has no content") }
let path = dir.appendingPathComponent(profileFile).path
let fm = FileManager.default
guard fm.createFile(atPath: path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
    stop("could not write \(profileFile)")
}
try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) // createFile keeps an existing file's mode
print("saved: \(profileFile)")
