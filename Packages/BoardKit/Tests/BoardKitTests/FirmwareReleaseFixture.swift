import BoardKit
import Foundation

/// Output of the firmware repository's scripts/sign_release.py, signed with the
/// DEV / TEST ONLY key pair (Ed25519 and ML-DSA-87) over two synthetic 1500-byte
/// app images, copied from its test/fixtures/firmware-signing/ (see
/// Fixtures/firmware-signing/README.md). Checks that the app verifies exactly
/// what the release tooling produces.
enum FirmwareReleaseFixture {
    static let directory = "Fixtures/firmware-signing"
    static let manifestName = "firmware-manifest.json"
    static let c5ImageName = "network-survey-board-esp32c5-devkitc1-0.1.0.bin"
    static let c3ImageName = "network-survey-board-esp32c3-devkitm1-0.1.0.bin"

    /// The images in the manifest's order, with the chip ID each was built for.
    static let images: [(name: String, chipID: UInt16)] = [(c5ImageName, 0x17), (c3ImageName, 0x05)]

    /// SHA-256 of every file, as listed in the firmware repository's README for the fixture.
    static let sha256: [String: String] = [
        "firmware-manifest.json": "ee3455ff677f3a34f656bfd93d709d3c22c10867ac05fea294d437e547ef5cd0",
        "firmware-manifest.json.mldsa87.sig": "d39e1445b006933aef67c7f6a78db449f2b60814c53a3bb6aa3bcee114e2300c",
        "firmware-manifest.json.sig": "9303dbf07c0382fe8f9907300e8c30f063336e096cd59faa5947b6c1db317ea6",
        "network-survey-board-esp32c3-devkitm1-0.1.0.bin": "7c54bfc54a13947cf12795c9321d60872e8ff209f7cf6cdb68c3ce57046e560c",
        "network-survey-board-esp32c3-devkitm1-0.1.0.bin.mldsa87.sig": "31c97fbaaa63d371bd4f8a54482858529cf28f8f410341e5539bf3eee9e2b97f",
        "network-survey-board-esp32c3-devkitm1-0.1.0.bin.sig": "bf0c6e2d21500841f2f65bf39eec42f9e540a831821b591a28f6620d30490ed9",
        "network-survey-board-esp32c5-devkitc1-0.1.0.bin": "74cc0b741c921c651c145809f40366c04f41c257711890b4d3ca3d073803b733",
        "network-survey-board-esp32c5-devkitc1-0.1.0.bin.mldsa87.sig": "61721766046ebac3e48464231071a0bb280cdd4b5e86aa856aec51abce4d7858",
        "network-survey-board-esp32c5-devkitc1-0.1.0.bin.sig": "d021fa44dc80c4b947599eb158505a885cafb425c6dda27ae9d8cfe985138500",
    ]

    /// A fixture file's bytes.
    static func file(_ name: String) -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: directory)!
        return try! Data(contentsOf: url)
    }

    static var manifest: Data { file(manifestName) }
    /// The Ed25519 signature file (`.sig`) of a fixture file.
    static func signature(of name: String) -> Data { file(name + FirmwareSigning.Algorithm.ed25519.suffix) }
    /// The ML-DSA-87 signature file (`.mldsa87.sig`) of a fixture file.
    static func postQuantumSignature(of name: String) -> Data { file(name + FirmwareSigning.Algorithm.mldsa87.suffix) }

    /// The synthetic image the fixture was signed over: an app image header
    /// for `chipID` and `version`, then a fixed byte pattern. The firmware
    /// repository's make_signing_fixture.py ports it byte for byte; other
    /// tests use it to make images of their own.
    static func image(chipID: UInt16, version: String = "0.1.0", size: Int = 1500) -> Data {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 0xE9
        bytes[1] = 3
        bytes[12] = UInt8(chipID & 0xFF)
        bytes[13] = UInt8(chipID >> 8)
        bytes.replaceSubrange(32..<36, with: [0x32, 0x54, 0xCD, 0xAB])
        bytes.replaceSubrange(48..<(48 + version.utf8.count), with: Array(version.utf8))
        let project = Array("network_survey_board".utf8)
        bytes.replaceSubrange(80..<(80 + project.count), with: project)
        for index in 112..<size {
            bytes.append(UInt8((index * 31 + 7) & 0xFF))
        }
        return Data(bytes)
    }
}

