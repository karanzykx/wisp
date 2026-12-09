// Tests for update/Sources. Run through tests/update.sh, which builds the disk images.
import Foundation
import CryptoKit

var passed = 0, failed = 0
func expect(_ what: String, _ ok: Bool) {
    if ok { passed += 1; print("  ✓ \(what)") } else { failed += 1; print("  ✗ \(what)") }
}
func outcome(_ body: () throws -> Void) -> UpdateError? {
    do { try body(); return nil } catch let e as UpdateError { return e } catch { return .failed("\(error)") }
}

@main struct UpdateTests {
    static func main() {
        let dir = CommandLine.arguments[1]
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        func sign(_ path: String) -> String {
            try! key.signature(for: FileManager.default.contents(atPath: path)!).base64EncodedString()
        }

        print("\nVersions and release data")
        expect("0.2.0 is newer than 0.1.0", Updates.isNewer("0.2.0", than: "0.1.0"))
        expect("0.10.0 is newer than 0.9.0", Updates.isNewer("0.10.0", than: "0.9.0"))
        expect("the same version is not newer", !Updates.isNewer("1.0.0", than: "1.0.0"))
        expect("an older version is not newer", !Updates.isNewer("0.1.9", than: "0.2.0"))
        let base = "https://github.com/karanzykx/wisp/releases"
        func feed(tag: String = "v0.2.0", pre: Bool = false, host: String = base) -> Data {
            Data("""
            {"tag_name":"\(tag)","prerelease":\(pre),"draft":false,"html_url":"\(base)/tag/v0.2.0","body":"notes",
             "assets":[{"name":"Wisp.dmg","browser_download_url":"\(host)/download/v0.2.0/Wisp.dmg"},
                       {"name":"Wisp.dmg.sig","browser_download_url":"\(host)/download/v0.2.0/Wisp.dmg.sig"}]}
            """.utf8)
        }
        let release = Updates.parse(feed())
        expect("a release is read", release?.version == "0.2.0" && release?.dmg != nil && release?.signature != nil)
        expect("a pre-release is ignored", Updates.parse(feed(pre: true)) == nil)
        expect("an odd tag is ignored", Updates.parse(feed(tag: "v2-beta")) == nil)
        expect("downloads from elsewhere are ignored", Updates.parse(feed(host: "https://example.com/x"))?.dmg == nil)
        expect("a look-alike repository is ignored",
               Updates.parse(feed(host: "https://github.com/karanzykx/wisp-evil/releases"))?.dmg == nil)

        print("\nSignatures and installing")
        let installed = dir + "/Applications/Wisp.app"
        func reset() {
            try? FileManager.default.removeItem(atPath: installed)
            try! FileManager.default.copyItem(atPath: dir + "/old/Wisp.app", toPath: installed)
        }
        func attempt(_ image: String, _ version: String, signature: String? = nil, key: String? = nil) -> UpdateError? {
            reset()
            let dmg = dir + "/" + image
            return outcome {
                try Updates.install(dmg: dmg, signature: signature ?? sign(dmg), publicKey: key ?? publicKey,
                                    version: version, over: installed)
            }
        }
        func current() -> String { Updates.version(of: installed) ?? "gone" }

        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        expect("another key's signature is refused", attempt("good.dmg", "0.2.0", key: other) == .badSignature)
        expect("a signature for a different file is refused",
               attempt("good.dmg", "0.2.0", signature: sign(dir + "/other.dmg")) == .badSignature)
        expect("an empty signature is refused", attempt("good.dmg", "0.2.0", signature: "") == .badSignature)
        expect("refusals leave the app alone", current() == "0.1.0")
        expect("an app with another bundle ID is refused", attempt("other.dmg", "0.2.0") == .wrongApp)
        expect("a version that is not the announced one is refused", attempt("good.dmg", "0.3.0") == .wrongApp)
        expect("a downgrade is refused", attempt("good.dmg", "0.0.9") == .notNewer)
        expect("a tampered app is refused", attempt("tampered.dmg", "0.2.0") == .damaged)
        expect("after all that the old app is still there", current() == "0.1.0")
        expect("a good update installs", attempt("good.dmg", "0.2.0") == nil)
        expect("the new version is in place", current() == "0.2.0")
        expect("a copy on a disk image is not replaced", Updates.obstacle(for: "/Volumes/Wisp/Wisp.app") != nil)

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
