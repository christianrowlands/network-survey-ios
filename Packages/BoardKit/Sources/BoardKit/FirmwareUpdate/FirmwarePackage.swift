import BoardProtocol
import CryptoKit
import Foundation

/// A verified firmware image, ready to send to a board.
public struct FirmwarePackage: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// From a signed release manifest.
        case release(signer: String, development: Bool)
        /// A local file with a valid signature from a trusted key.
        case signedFile(signer: String, development: Bool)
        /// A local file without a trusted signature (do-it-yourself build).
        case unsignedFile
    }

    public let image: Data
    public let sha256: Data
    /// The firmware version, from the manifest or the image header.
    public let version: String?
    public let origin: Origin
    public let header: EspAppImage
    /// A release newer than this one was verified before (the release host may
    /// be serving an old manifest).
    public let newerReleaseSeen: String?

    public var isSigned: Bool { origin != .unsignedFile }

    public var isRelease: Bool {
        if case .release = origin { true } else { false }
    }

    /// Checks a local file and up to two signature files (`.sig` and
    /// `.mldsa87.sig`, told apart by length, not by name). Signatures that are
    /// supplied must be valid. Where ML-DSA-87 is available a signed file needs
    /// both, from the same trusted pair, and one alone is refused; below iOS 26
    /// the Ed25519 signature decides and an ML-DSA-87 one is ignored. Without
    /// signatures the package is unsigned and needs the user's explicit consent.
    public static func file(
        _ data: Data, signatures: [Data] = [], trust: FirmwareTrust
    ) throws(FirmwareUpdateError) -> FirmwarePackage {
        guard data.count <= FirmwareLimits.maxImageBytes else { throw .imageTooLarge }
        guard let header = EspAppImage(data) else { throw .notAnAppImage }
        return FirmwarePackage(
            image: data, sha256: Data(SHA256.hash(data: data)), version: header.version,
            origin: try fileOrigin(data, signatures: signatures, trust: trust), header: header
        )
    }

    private static func fileOrigin(
        _ data: Data, signatures: [Data], trust: FirmwareTrust
    ) throws(FirmwareUpdateError) -> Origin {
        var ed25519: Data?
        var mldsa87: Data?
        for file in signatures {
            guard let raw = FirmwareTrust.decodeSignature(file), let algorithm = FirmwareSigning.Algorithm(signatureLength: raw.count)
            else { throw .signatureInvalid }
            switch algorithm {
            case .ed25519:
                guard ed25519 == nil else { throw .fileChoice }
                ed25519 = raw
            case .mldsa87:
                guard mldsa87 == nil else { throw .fileChoice }
                mldsa87 = raw
            }
        }
        if !trust.requiresPostQuantum { mldsa87 = nil }
        switch (ed25519, mldsa87) {
        case (nil, nil):
            return .unsignedFile
        case (nil, .some):
            throw .signatureInvalid  // An ML-DSA-87 signature alone.
        case (.some(let signature), _):
            guard let signer = trust.signer(of: data, signature: signature, postQuantumSignature: mldsa87, context: .image)
            else { throw .signatureInvalid }
            return .signedFile(signer: signer.name, development: signer.isDevelopment)
        }
    }

    init(
        image: Data, sha256: Data, version: String?, origin: Origin, header: EspAppImage, newerReleaseSeen: String? = nil
    ) {
        self.image = image
        self.sha256 = sha256
        self.version = version
        self.origin = origin
        self.header = header
        self.newerReleaseSeen = newerReleaseSeen
    }

    /// Refuses an image built for another chip than the board's.
    public func checkCompatible(with info: NSBBoardInfo) throws(FirmwareUpdateError) {
        guard header.chip == info.chip else {
            throw .wrongChip(board: info.chip.displayName, image: header.chipName)
        }
    }

    /// What the user must explicitly accept before this package goes to this
    /// board (protocol.md section 10: unsigned images, older versions, and
    /// files whose board model the app cannot check).
    public func requiredConsents(for info: NSBBoardInfo) -> [FirmwareConsent] {
        var consents: [FirmwareConsent] = []
        if origin == .unsignedFile { consents.append(.unsigned) }
        if !isRelease {
            // An app image does not name its board model; only the release manifest does.
            consents.append(.boardModel(info.modelName.isEmpty ? "this board" : info.modelName))
        }
        if let version {
            let comparison = FirmwareComparison(offered: version, installed: info.firmwareVersion)
            if comparison == .same || comparison == .older { consents.append(.notNewer(comparison)) }
        }
        if let newer = newerReleaseSeen { consents.append(.staleRelease(newer: newer)) }
        return consents
    }
}

/// Something the user must accept explicitly before an install.
public enum FirmwareConsent: Hashable, Sendable {
    /// Not signed by a trusted key.
    case unsigned
    /// A local file: the app cannot check that it was built for this board model.
    case boardModel(String)
    /// The same version or older than the board runs.
    case notNewer(FirmwareComparison)
    /// A newer release was verified before; this manifest may be stale.
    case staleRelease(newer: String)
}
