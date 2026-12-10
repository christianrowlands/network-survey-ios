import BoardKit
import CryptoKit
import Foundation
import Testing
@testable import NetworkSurvey

/// Install from file: the picked image and its `.sig` and `.mldsa87.sig` files.
@MainActor
@Suite("Firmware install from file", .serialized)
struct FirmwareUpdateModelTests {
    /// A throwaway Ed25519 and ML-DSA-87 pair, trusted by nothing outside this test.
    struct Keys {
        let ed25519 = Curve25519.Signing.PrivateKey()
        let mldsa87Seed: Data

        init() throws {
            guard #available(iOS 26, *) else { throw CancellationError() }
            mldsa87Seed = try MLDSA87.PrivateKey().seedRepresentation
        }

        var trust: FirmwareTrust {
            get throws {
                guard #available(iOS 26, *) else { throw CancellationError() }
                let mldsa87 = try MLDSA87.PrivateKey(seedRepresentation: mldsa87Seed, publicKey: nil)
                let signer = try #require(FirmwareSigner(
                    name: "test", ed25519: ed25519.publicKey.rawRepresentation.base64EncodedString(),
                    mldsa87: mldsa87.publicKey.rawRepresentation.base64EncodedString()
                ))
                return FirmwareTrust(signers: [signer])
            }
        }

        /// The `.sig` and `.mldsa87.sig` file contents for `image`.
        func signatureFiles(_ image: Data) throws -> (ed25519: Data, mldsa87: Data) {
            guard #available(iOS 26, *) else { throw CancellationError() }
            let mldsa87 = try MLDSA87.PrivateKey(seedRepresentation: mldsa87Seed, publicKey: nil)
            let context = Data(FirmwareSigning.Context.image.rawValue.utf8)
            return (
                Data((try ed25519.signature(for: image).base64EncodedString() + "\n").utf8),
                Data((try mldsa87.signature(for: image, context: context).base64EncodedString() + "\n").utf8)
            )
        }
    }

    /// The smallest ESP32 app image the app reads: header, chip, app descriptor and version.
    static func appImage(chipID: UInt16 = 0x17, version: String = "0.3.0") -> Data {
        var bytes = [UInt8](repeating: 0, count: 1024)
        bytes[0] = 0xE9
        bytes[1] = 3
        bytes[12] = UInt8(chipID & 0xFF)
        bytes[13] = UInt8(chipID >> 8)
        bytes.replaceSubrange(32..<36, with: [0x32, 0x54, 0xCD, 0xAB])
        bytes.replaceSubrange(48..<(48 + version.utf8.count), with: Array(version.utf8))
        return Data(bytes)
    }

    private func makeModel() throws -> FirmwareUpdateModel {
        var options = LaunchOptions()
        options.uiTesting = true
        let app = AppModel(options: options, sharedStore: try .inMemory())
        let defaults = try #require(UserDefaults(suiteName: "firmware-file-test-\(UUID().uuidString)"))
        return FirmwareUpdateModel(boardID: BoardID(rawValue: "NS-TEST"), manager: app.boardManager, isDemo: false, defaults: defaults)
    }

    /// Writes `files` (name to contents) to a new temporary folder.
    private func write(_ files: [String: Data]) throws -> [String: URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [String: URL] = [:]
        for (name, data) in files {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            urls[name] = url
        }
        return urls
    }

    @Test("Takes the image with both signature files, in any order and under any name",
          .enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func bothSignatureFiles() throws {
        let keys = try Keys()
        let image = Self.appImage()
        let (ed25519, mldsa87) = try keys.signatureFiles(image)
        let urls = try write([
            "fw.bin": image, "fw.bin.sig": ed25519, "fw.bin.mldsa87.sig": mldsa87, "renamed.sig": mldsa87, "extra.sig": ed25519,
        ])
        let model = try makeModel()
        let trust = try keys.trust
        let signed = FirmwarePackage.Origin.signedFile(signer: "test", development: false)

        for picked in [["fw.bin", "fw.bin.sig", "fw.bin.mldsa87.sig"], ["fw.bin.mldsa87.sig", "fw.bin", "fw.bin.sig"], ["renamed.sig", "fw.bin.sig", "fw.bin"]] {
            model.loadFile(urls: picked.compactMap { urls[$0] }, trust: trust)
            guard case .ready(let package) = model.stage else {
                Issue.record("\(picked): \(model.stage)")
                continue
            }
            #expect(package.origin == signed)
            #expect(package.version == "0.3.0")
        }

        // One signature alone is refused; the image alone is unsigned.
        model.loadFile(urls: [urls["fw.bin"]!, urls["fw.bin.sig"]!], trust: trust)
        #expect(model.stage == .failed(.signatureInvalid))
        model.loadFile(urls: [urls["fw.bin"]!], trust: trust)
        if case .ready(let package) = model.stage {
            #expect(package.origin == .unsignedFile)
        } else {
            Issue.record("unsigned: \(model.stage)")
        }

        // More than two signature files, or no image.
        model.loadFile(urls: ["fw.bin", "fw.bin.sig", "fw.bin.mldsa87.sig", "extra.sig"].compactMap { urls[$0] }, trust: trust)
        #expect(model.stage == .failed(.fileChoice))
        model.loadFile(urls: ["fw.bin.sig", "fw.bin.mldsa87.sig"].compactMap { urls[$0] }, trust: trust)
        #expect(model.stage == .failed(.fileChoice))
    }
}
