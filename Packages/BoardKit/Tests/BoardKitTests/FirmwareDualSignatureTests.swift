import Foundation
import Testing
@testable import BoardKit

/// Ed25519 plus ML-DSA-87: both signatures from the same pair where ML-DSA-87
/// is available, Ed25519 alone below iOS 26 (`requiresPostQuantum` off). Tests
/// that sign with ML-DSA-87 run only where it is available.
@Suite("Firmware dual signatures")
struct FirmwareDualSignatureTests {

    static let base = "https://releases.example.com/fw/"
    static let manifestURL = URL(string: base + "firmware-manifest.json")!
    static let signatureURL = manifestURL.absoluteString + ".sig"
    static let postQuantumURL = manifestURL.absoluteString + ".mldsa87.sig"

    /// A release host with a manifest for one C5 image, signed by `signer`.
    func host(_ signer: TestSigner) -> (manifest: Data, fetcher: FixtureFetcher) {
        let image = FirmwareReleaseFixture.image(chipID: 0x17, version: "0.2.0")
        let manifest = signer.manifest(version: "0.2.0", images: [("ESP32_C5_DEVKITC_1", "ESP32_C5", image)])
        let fetcher = FixtureFetcher(signer.manifestFiles(manifest, at: Self.manifestURL))
        fetcher.set(Self.base + "ESP32_C5_DEVKITC_1.bin", image)
        return (manifest, fetcher)
    }

    func catalog(_ trust: FirmwareTrust, _ fetcher: FixtureFetcher) -> FirmwareCatalog {
        FirmwareCatalog(manifestURL: Self.manifestURL, trust: trust, fetcher: fetcher)
    }

    /// A signature file with one bit of the raw signature flipped.
    func tampered(_ file: Data) -> Data {
        var raw = FirmwareTrust.decodeSignature(file)!
        raw[raw.count / 2] ^= 0x01
        return Data((raw.base64EncodedString() + "\n").utf8)
    }

    @Test func contractNames() {
        #expect(FirmwareSigning.Algorithm.ed25519.suffix == ".sig")
        #expect(FirmwareSigning.Algorithm.mldsa87.suffix == ".mldsa87.sig")
        #expect(FirmwareSigning.Context.manifest.rawValue == "ns-scout-firmware-manifest-v1")
        #expect(FirmwareSigning.Context.image.rawValue == "ns-scout-firmware-image-v1")
        #expect(FirmwareSigning.Algorithm(signatureLength: 64) == .ed25519)
        #expect(FirmwareSigning.Algorithm(signatureLength: 4627) == .mldsa87)
        #expect(FirmwareSigning.Algorithm(signatureLength: 4626) == nil)
    }

    @Test func requiresPostQuantumDefaultsToAvailability() {
        #expect(FirmwareTrust(signers: []).requiresPostQuantum == FirmwareSigning.isPostQuantumAvailable)
        #expect(FirmwareTrust.release.requiresPostQuantum == FirmwareSigning.isPostQuantumAvailable)
        #expect(FirmwareTrust.development.requiresPostQuantum == FirmwareSigning.isPostQuantumAvailable)
    }

    // MARK: Manifest

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func bothManifestSignaturesAreChecked() async throws {
        let signer = TestSigner()
        let (manifest, fetcher) = host(signer)
        let catalog = catalog(signer.trust, fetcher)
        #expect(try await catalog.check(boardInfo()).signer == signer.signer)
        #expect(fetcher.requests.withLock { $0.contains(Self.postQuantumURL) })

        // Tampered Ed25519 signature, valid ML-DSA-87 signature.
        fetcher.set(Self.signatureURL, tampered(signer.signatureFile(manifest)))
        await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) { try await catalog.check(boardInfo()) }

        // Valid Ed25519 signature, tampered ML-DSA-87 signature.
        signer.publish(manifest, at: Self.manifestURL, on: fetcher)
        fetcher.set(Self.postQuantumURL, tampered(signer.postQuantumSignatureFile(manifest, context: .manifest)))
        await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) { try await catalog.check(boardInfo()) }

        // Not a signature, or the Ed25519 one in the ML-DSA-87 file.
        for file in [Data("not base64".utf8), signer.signatureFile(manifest), Data()] {
            fetcher.set(Self.postQuantumURL, file)
            await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) { try await catalog.check(boardInfo()) }
        }
    }

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func missingPostQuantumSignatureIsInvalid() async {
        let signer = TestSigner()
        let (_, fetcher) = host(signer)
        fetcher.fail(Self.postQuantumURL, status: 404)
        await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) {
            try await catalog(signer.trust, fetcher).check(boardInfo())
        }
    }

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func oversizedPostQuantumSignatureIsInvalid() async {
        let signer = TestSigner()
        let (_, fetcher) = host(signer)
        fetcher.set(Self.postQuantumURL, Data(count: FirmwareLimits.maxManifestBytes + 1))
        await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) {
            try await catalog(signer.trust, fetcher).check(boardInfo())
        }
    }

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func networkFailureOnThePostQuantumSignatureIsUnavailable() async {
        let signer = TestSigner()
        let (_, fetcher) = host(signer)
        fetcher.remove(Self.postQuantumURL)  // The fixture host fails like the network.
        await #expect {
            try await catalog(signer.trust, fetcher).check(boardInfo())
        } throws: { error in
            if case .manifestUnavailable = error as? FirmwareUpdateError { return true }
            return false
        }
    }

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func signaturesFromTwoPairsAreRefused() async {
        let first = TestSigner(name: "first")
        let second = TestSigner(name: "second")
        let trust = FirmwareTrust(signers: [first.signer, second.signer])
        let (manifest, fetcher) = host(first)
        fetcher.set(Self.postQuantumURL, second.postQuantumSignatureFile(manifest, context: .manifest))
        await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) { try await catalog(trust, fetcher).check(boardInfo()) }

        fetcher.set(Self.signatureURL, second.signatureFile(manifest))
        fetcher.set(Self.postQuantumURL, first.postQuantumSignatureFile(manifest, context: .manifest))
        await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) { try await catalog(trust, fetcher).check(boardInfo()) }
    }

    @Test func backupPairIsAccepted() async throws {
        let release = TestSigner(name: "release")
        let backup = TestSigner(name: "backup")
        let trust = FirmwareTrust(signers: [release.signer, backup.signer])
        let (_, fetcher) = host(backup)
        let catalog = catalog(trust, fetcher)
        let offer = try await catalog.check(boardInfo(version: "0.1.0"))
        #expect(offer.signer.name == "backup")
        let package = try await catalog.download(offer, for: boardInfo(version: "0.1.0"))
        #expect(package.origin == .release(signer: "backup", development: false))
    }

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func wrongOrEmptyContextIsRefused() async {
        let signer = TestSigner()
        let (manifest, fetcher) = host(signer)
        let catalog = catalog(signer.trust, fetcher)
        let wrong: [Data?] = [Data(FirmwareSigning.Context.image.rawValue.utf8), Data(), nil, Data("ns-scout-firmware-manifest-v2".utf8)]
        for context in wrong {
            let signature = signer.postQuantumSign(manifest, contextBytes: context)
            fetcher.set(Self.postQuantumURL, Data((signature.base64EncodedString() + "\n").utf8))
            await #expect(throws: FirmwareUpdateError.manifestSignatureInvalid) { try await catalog.check(boardInfo()) }
        }
    }

    @Test func ed25519AloneWhenPostQuantumIsNotRequired() async throws {
        let signer = TestSigner()
        let (_, fetcher) = host(signer)
        fetcher.fail(Self.postQuantumURL, status: 404)
        let catalog = catalog(signer.trust(postQuantum: false), fetcher)
        let offer = try await catalog.check(boardInfo(version: "0.1.0"))
        #expect(offer.signer == signer.signer)
        #expect(!fetcher.requests.withLock { $0.contains(Self.postQuantumURL) })
        let package = try await catalog.download(offer, for: boardInfo(version: "0.1.0"))
        #expect(package.isSigned)
    }

    @Test func releaseImagesNeedOnlyTheirEd25519Signature() async throws {
        let signer = TestSigner()
        let (_, fetcher) = host(signer)
        let catalog = catalog(signer.trust, fetcher)
        let offer = try await catalog.check(boardInfo(version: "0.1.0"))
        _ = try await catalog.download(offer, for: boardInfo(version: "0.1.0"))
        #expect(!fetcher.requests.withLock { $0.contains { $0.hasSuffix(".bin.mldsa87.sig") || $0.hasSuffix(".bin.sig") } })
    }

    // MARK: Local files

    @Test(.enabled(if: FirmwareSigning.isPostQuantumAvailable))
    func localFilesWithBothSignatures() throws {
        let signer = TestSigner()
        let other = TestSigner(name: "other")
        let image = FirmwareReleaseFixture.image(chipID: 0x17, version: "0.3.0")
        let trust = FirmwareTrust(signers: [signer.signer, other.signer])
        let ed25519 = signer.signatureFile(image)
        let mldsa87 = signer.postQuantumSignatureFile(image, context: .image)
        func origin(_ files: [Data]) throws -> FirmwarePackage.Origin {
            try FirmwarePackage.file(image, signatures: files, trust: trust).origin
        }

        #expect(try origin([]) == .unsignedFile)
        #expect(try origin([ed25519, mldsa87]) == .signedFile(signer: "test", development: false))
        // Told apart by length, so the order and the names do not matter.
        #expect(try origin([mldsa87, ed25519]) == .signedFile(signer: "test", development: false))
        // One valid signature alone.
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([ed25519]) }
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([mldsa87]) }
        // Two pairs, tampered, wrong context, or not a signature.
        #expect(throws: FirmwareUpdateError.signatureInvalid) {
            try origin([ed25519, other.postQuantumSignatureFile(image, context: .image)])
        }
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([ed25519, tampered(mldsa87)]) }
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([tampered(ed25519), mldsa87]) }
        #expect(throws: FirmwareUpdateError.signatureInvalid) {
            try origin([ed25519, signer.postQuantumSignatureFile(image, context: .manifest)])
        }
        let wrongLength = Data((Data(count: 100).base64EncodedString() + "\n").utf8)
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([wrongLength]) }
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([ed25519, mldsa87, wrongLength]) }
        // Two of one kind.
        #expect(throws: FirmwareUpdateError.fileChoice) { try origin([ed25519, ed25519]) }
        #expect(throws: FirmwareUpdateError.fileChoice) { try origin([ed25519, mldsa87, mldsa87]) }
    }

    @Test func localFilesWithEd25519Only() throws {
        let signer = TestSigner()
        let image = FirmwareReleaseFixture.image(chipID: 0x17, version: "0.3.0")
        let trust = signer.trust(postQuantum: false)
        let ed25519 = signer.signatureFile(image)
        let mldsa87 = signer.postQuantumSignatureFile(image, context: .image)
        func origin(_ files: [Data]) throws -> FirmwarePackage.Origin {
            try FirmwarePackage.file(image, signatures: files, trust: trust).origin
        }

        #expect(try origin([]) == .unsignedFile)
        #expect(try origin([ed25519]) == .signedFile(signer: "test", development: false))
        #expect(try origin([ed25519, mldsa87]) == .signedFile(signer: "test", development: false))
        // The ML-DSA-87 file is ignored: alone it leaves the file unsigned, and it is not checked.
        #expect(try origin([mldsa87]) == .unsignedFile)
        #expect(try origin([tampered(mldsa87), ed25519]) == .signedFile(signer: "test", development: false))
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([tampered(ed25519)]) }
        let wrongLength = Data((Data(count: 100).base64EncodedString() + "\n").utf8)
        #expect(throws: FirmwareUpdateError.signatureInvalid) { try origin([mldsa87, wrongLength]) }
    }
}
