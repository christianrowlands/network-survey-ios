import CryptoKit
import Foundation
import Testing
@testable import BoardKit

/// The firmware repository's signing fixture (Fixtures/firmware-signing),
/// verified with the keys built into the app: proves the app accepts what
/// sign_release.py writes, for both algorithms.
@Suite("Firmware signing fixture")
struct FirmwareFixtureTests {
    static let base = "https://releases.example.com/fw/"
    static let manifestURL = URL(string: base + FirmwareReleaseFixture.manifestName)!

    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test func filesAreTheFirmwareRepositorysFixture() {
        #expect(FirmwareReleaseFixture.sha256.count == 9)
        for (name, sha256) in FirmwareReleaseFixture.sha256 {
            #expect(Self.hex(FirmwareReleaseFixture.file(name)) == sha256, "\(name)")
        }
    }

    @Test func syntheticImageMatchesTheFixtureImages() {
        for (name, chipID) in FirmwareReleaseFixture.images {
            #expect(FirmwareReleaseFixture.image(chipID: chipID) == FirmwareReleaseFixture.file(name), "\(name)")
        }
    }

    /// SHA-256 of each raw public key, as the firmware repository's
    /// scripts/keys/*.pub files hold them.
    @Test func embeddedKeysAreTheFirmwareRepositorysKeys() throws {
        let release = FirmwareTrust.releaseSigners
        try #require(release.count == 2)
        #expect(Self.hex(release[0].ed25519) == "61864349dc034f0adcf606675cae20f193cc81c89a0a865387c92cf4dcc8870e")
        #expect(Self.hex(release[0].mldsa87) == "fa63da8c7b7136ad5b3905a9b3c78de085d7f8e9a1892cba7b7fa2e3e90260c0")
        #expect(Self.hex(release[1].ed25519) == "2c999042ba2079b6b925b49f7fd408b1763d2e11daf62fe65fbba57893dcfbbb")
        #expect(Self.hex(release[1].mldsa87) == "edb684b52a91c14d224498c1e7f5157f96f9e5c4a84db386c9cf269fe3b8bf22")
        let development = FirmwareTrust.developmentSigner
        #expect(Self.hex(development.ed25519) == "2bb6b6df3eaa1d3aa88e01af5f4b65794bbb778f11f457ab88a31a7caa994fdb")
        #expect(Self.hex(development.mldsa87) == "8633aaf05c058dc9aeb29a4524449ea8f45fdbc0314856eedbe8c17ad872ae5e")
    }

    @Test(arguments: [true, false])
    func developmentPairVerifiesTheManifest(postQuantum: Bool) throws {
        var trust = FirmwareTrust.development
        trust.requiresPostQuantum = postQuantum && FirmwareSigning.isPostQuantumAvailable
        let manifest = FirmwareReleaseFixture.manifest
        let name = FirmwareReleaseFixture.manifestName
        let signature = try #require(FirmwareTrust.decodeSignature(FirmwareReleaseFixture.signature(of: name)))
        let postQuantum = try #require(FirmwareTrust.decodeSignature(FirmwareReleaseFixture.postQuantumSignature(of: name)))
        #expect(signature.count == 64)
        #expect(postQuantum.count == 4627)
        let signer = trust.signer(of: manifest, signature: signature, postQuantumSignature: postQuantum, context: .manifest)
        #expect(signer == FirmwareTrust.developmentSigner)

        let decoded = try FirmwareManifest.decode(manifest)
        #expect(decoded.version == "0.1.0")
        #expect(decoded.minVersion == "0.1.0")
        #expect(decoded.images.map(\.file) == FirmwareReleaseFixture.images.map(\.name))
        for image in decoded.images {
            let data = FirmwareReleaseFixture.file(try #require(image.file))
            #expect(Self.hex(data) == image.sha256)
            #expect(data.count == image.size)
            let raw = try #require(FirmwareTrust.decodeSignature(Data(image.signature.utf8)))
            #expect(trust.ed25519Signer(of: data, signature: raw) == FirmwareTrust.developmentSigner)
        }
    }

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func developmentPairVerifiesEachImageFile() throws {
        for (name, _) in FirmwareReleaseFixture.images {
            let image = FirmwareReleaseFixture.file(name)
            let signatureFile = FirmwareReleaseFixture.signature(of: name)
            let postQuantumFile = FirmwareReleaseFixture.postQuantumSignature(of: name)
            let signature = try #require(FirmwareTrust.decodeSignature(signatureFile))
            let postQuantum = try #require(FirmwareTrust.decodeSignature(postQuantumFile))
            let signer = FirmwareTrust.development.signer(
                of: image, signature: signature, postQuantumSignature: postQuantum, context: .image
            )
            #expect(signer == FirmwareTrust.developmentSigner)
            // In either order, as the Files app may hand them over.
            for files in [[signatureFile, postQuantumFile], [postQuantumFile, signatureFile]] {
                let package = try FirmwarePackage.file(image, signatures: files, trust: .development)
                #expect(package.origin == .signedFile(signer: "Development key (test only)", development: true))
            }
        }
    }

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func eachContextVerifiesOnlyItsOwnKindOfFile() throws {
        let development = FirmwareTrust.developmentSigner
        let manifest = FirmwareReleaseFixture.manifest
        let manifestSignature = try #require(FirmwareTrust.decodeSignature(
            FirmwareReleaseFixture.postQuantumSignature(of: FirmwareReleaseFixture.manifestName)
        ))
        #expect(development.isValidMLDSA87Signature(manifestSignature, for: manifest, context: .manifest))
        #expect(!development.isValidMLDSA87Signature(manifestSignature, for: manifest, context: .image))

        let name = FirmwareReleaseFixture.c5ImageName
        let image = FirmwareReleaseFixture.file(name)
        let imageSignature = try #require(FirmwareTrust.decodeSignature(FirmwareReleaseFixture.postQuantumSignature(of: name)))
        #expect(development.isValidMLDSA87Signature(imageSignature, for: image, context: .image))
        #expect(!development.isValidMLDSA87Signature(imageSignature, for: image, context: .manifest))
        // One image's signature does not cover the other image.
        let other = FirmwareReleaseFixture.file(FirmwareReleaseFixture.c3ImageName)
        #expect(!development.isValidMLDSA87Signature(imageSignature, for: other, context: .image))
    }

    func fixtureHost() -> FixtureFetcher {
        var files: [String: Data] = [:]
        for name in FirmwareReleaseFixture.sha256.keys {
            files[Self.base + name] = FirmwareReleaseFixture.file(name)
        }
        return FixtureFetcher(files)
    }

    @Test func catalogInstallsTheFixtureRelease() async throws {
        let catalog = FirmwareCatalog(manifestURL: Self.manifestURL, trust: .development, fetcher: fixtureHost())
        for (info, name) in [
            (boardInfo(version: "0.0.9"), FirmwareReleaseFixture.c5ImageName),
            (boardInfo(model: .esp32C3Generic, chip: .esp32C3, version: "0.0.9"), FirmwareReleaseFixture.c3ImageName),
        ] {
            let offer = try await catalog.check(info)
            #expect(offer.signer == FirmwareTrust.developmentSigner)
            #expect(offer.comparison == .newer)
            let package = try await catalog.download(offer, for: info)
            #expect(package.image == FirmwareReleaseFixture.file(name))
            #expect(package.origin == .release(signer: "Development key (test only)", development: true))
        }
    }

    @Test func releaseTrustRefusesTheFixture() async {
        let catalog = FirmwareCatalog(manifestURL: Self.manifestURL, trust: .release, fetcher: fixtureHost())
        await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) { try await catalog.check(boardInfo()) }
    }
}
