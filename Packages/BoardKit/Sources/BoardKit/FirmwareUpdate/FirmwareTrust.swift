import CryptoKit
import Foundation

/// The firmware signing format: algorithms, ML-DSA-87 contexts, signature file
/// suffixes and sizes ("Signatures" in docs/release-manifest.md in the
/// firmware repository).
public enum FirmwareSigning {
    /// What a signature covers. ML-DSA-87 signs each kind of file with its own
    /// context string, so one never verifies as the other. Ed25519 has none.
    public enum Context: String, Sendable {
        case manifest = "ns-scout-firmware-manifest-v1"
        case image = "ns-scout-firmware-image-v1"

        /// The context as ML-DSA-87 takes it: the string's UTF-8 bytes.
        var bytes: Data { Data(rawValue.utf8) }
    }

    /// The signature algorithms, told apart by the raw signature's length
    /// (not by file name: the Files app can rename a file).
    public enum Algorithm: Sendable {
        case ed25519
        case mldsa87

        /// The file suffix added to the signed file's name.
        public var suffix: String {
            switch self {
            case .ed25519: ".sig"
            case .mldsa87: ".mldsa87.sig"
            }
        }

        public var signatureLength: Int {
            switch self {
            case .ed25519: 64
            case .mldsa87: 4627
            }
        }

        public var publicKeyLength: Int {
            switch self {
            case .ed25519: 32
            case .mldsa87: 2592
            }
        }

        public init?(signatureLength: Int) {
            switch signatureLength {
            case Self.ed25519.signatureLength: self = .ed25519
            case Self.mldsa87.signatureLength: self = .mldsa87
            default: return nil
            }
        }
    }

    /// This system can check ML-DSA-87 signatures (iOS and macOS 26 and later).
    public static var isPostQuantumAvailable: Bool {
        if #available(iOS 26, macOS 26, *) { return true }
        return false
    }
}

/// A named pair of public keys that signs firmware together: Ed25519 and
/// ML-DSA-87 (FIPS 204). A file is trusted only when both of its signatures
/// verify under the same pair; the pair is the signer the app reports.
public struct FirmwareSigner: Sendable, Hashable {
    public let name: String
    /// A development pair: signs local test builds, never releases.
    public let isDevelopment: Bool
    /// The raw 32-byte Ed25519 public key.
    public let ed25519: Data
    /// The raw 2592-byte ML-DSA-87 public key.
    public let mldsa87: Data

    /// Takes each key as base64 of its raw bytes; whitespace and line breaks
    /// (as in a wrapped .pub file) are ignored. Nil when a key is not valid.
    public init?(name: String, ed25519 ed25519Base64: String, mldsa87 mldsa87Base64: String, isDevelopment: Bool = false) {
        guard let ed25519 = Self.decodeKey(ed25519Base64, .ed25519),
              (try? Curve25519.Signing.PublicKey(rawRepresentation: ed25519)) != nil,
              let mldsa87 = Self.decodeKey(mldsa87Base64, .mldsa87)
        else { return nil }
        if #available(iOS 26, macOS 26, *) {
            guard (try? MLDSA87.PublicKey(rawRepresentation: mldsa87)) != nil else { return nil }
        }
        self.name = name
        self.isDevelopment = isDevelopment
        self.ed25519 = ed25519
        self.mldsa87 = mldsa87
    }

    public func isValidEd25519Signature(_ signature: Data, for data: Data) -> Bool {
        guard signature.count == FirmwareSigning.Algorithm.ed25519.signatureLength,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: ed25519)
        else { return false }
        return key.isValidSignature(signature, for: data)
    }

    /// False where ML-DSA-87 is not available.
    public func isValidMLDSA87Signature(_ signature: Data, for data: Data, context: FirmwareSigning.Context) -> Bool {
        guard signature.count == FirmwareSigning.Algorithm.mldsa87.signatureLength else { return false }
        if #available(iOS 26, macOS 26, *) {
            guard let key = try? MLDSA87.PublicKey(rawRepresentation: mldsa87) else { return false }
            return key.isValidSignature(signature, for: data, context: context.bytes)
        }
        return false
    }

    private static func decodeKey(_ base64: String, _ algorithm: FirmwareSigning.Algorithm) -> Data? {
        guard let raw = Data(base64Encoded: base64.filter { !$0.isWhitespace }), raw.count == algorithm.publicKeyLength
        else { return nil }
        return raw
    }
}

/// The key pairs the app accepts for firmware releases and signed image files
/// (docs/release-manifest.md in the firmware repository).
public struct FirmwareTrust: Sendable {
    public var signers: [FirmwareSigner]
    /// Both signatures must verify, ML-DSA-87 as well as Ed25519. True where
    /// ML-DSA-87 is available; below iOS 26 the Ed25519 signature alone
    /// decides. Tests turn it off to check that path.
    var requiresPostQuantum: Bool

    public init(signers: [FirmwareSigner]) {
        self.signers = signers
        requiresPostQuantum = FirmwareSigning.isPostQuantumAvailable
    }

    /// The release and backup pairs. The firmware repository has the same
    /// public keys in scripts/keys/ (release-signing-key.pub with
    /// release-mldsa87-signing-key.pub, and the two release-backup files). The
    /// release pair's private halves are the release workflow's signing
    /// secrets. The backup pair is unused until the release pair is lost or
    /// replaced, so installed apps keep accepting new firmware after that; its
    /// private halves are kept offline.
    public static let releaseSigners: [FirmwareSigner] = [
        FirmwareSigner(
            name: "Release key", ed25519: "Ek1bybFsmuhEjknuauGaTa7N2zut111qFfKpziDEBwY=",
            mldsa87: """
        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
        """
        )!,
        FirmwareSigner(
            name: "Backup key", ed25519: "9Nf7h0z9KjJzQaIZ1GnO9n2ohErJqFwRYDTSzWu7r/c=",
            mldsa87: """
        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
        """
        )!,
    ]

    /// What Release builds trust.
    public static let release = FirmwareTrust(signers: releaseSigners)

    #if DEBUG
    /// DEV / TEST ONLY pair. Its private halves never leave the developer's
    /// machine and sign local test builds and the firmware repository's
    /// test/fixtures/firmware-signing/; that repository has the same public
    /// keys in scripts/keys/dev-signing-key.pub and
    /// dev-mldsa87-signing-key.pub. Compiled into Debug builds only, so a
    /// Release binary cannot accept it.
    public static let developmentSigner = FirmwareSigner(
        name: "Development key (test only)", ed25519: "evuUpyRhysZOTcGgbfLKP2o0q9SLScRUYCY8IDxAi+Y=",
        mldsa87: """
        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
        """,
        isDevelopment: true
    )!

    /// What Debug builds trust: the release pairs plus the development pair.
    public static let development = FirmwareTrust(signers: releaseSigners + [developmentSigner])
    #endif

    /// The trusted pair that made both signatures over `data`: `signature`
    /// (Ed25519) and, when post-quantum is required, `postQuantumSignature`
    /// (ML-DSA-87 with `context`). Nil when no single pair made both, so
    /// signatures from two different pairs are refused. Every trust decision
    /// for a manifest or a local file goes through here.
    public func signer(
        of data: Data, signature: Data, postQuantumSignature: Data?, context: FirmwareSigning.Context
    ) -> FirmwareSigner? {
        signers.first { signer in
            guard signer.isValidEd25519Signature(signature, for: data) else { return false }
            guard requiresPostQuantum else { return true }
            guard let postQuantumSignature else { return false }
            return signer.isValidMLDSA87Signature(postQuantumSignature, for: data, context: context)
        }
    }

    /// The trusted pair whose Ed25519 key made `signature` over `data`. Only
    /// for an image listed in a verified manifest: the manifest's ML-DSA-87
    /// signature covers the image's SHA-256, which binds the image.
    func ed25519Signer(of data: Data, signature: Data) -> FirmwareSigner? {
        signers.first { $0.isValidEd25519Signature(signature, for: data) }
    }

    /// Decodes a signature file or manifest field: base64 text (as written by
    /// sign_release.py) or the raw bytes, of either algorithm's length. Nil for
    /// anything else.
    public static func decodeSignature(_ data: Data) -> Data? {
        // Base64 is longer than the raw bytes (88 characters for Ed25519, 6172 for ML-DSA-87).
        if FirmwareSigning.Algorithm(signatureLength: data.count) != nil { return data }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: text), FirmwareSigning.Algorithm(signatureLength: raw.count) != nil else { return nil }
        return raw
    }
}
