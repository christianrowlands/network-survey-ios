# Firmware signing fixture

Copied unchanged from `test/fixtures/firmware-signing/` in the
network-survey-esp32 repository at commit `d601523`. It is real
`scripts/sign_release.py` output, signed with the DEV / TEST ONLY key pair
(Ed25519 and ML-DSA-87) over two synthetic app images. The firmware
repository's README for the fixture lists the SHA-256 of every file, the
image layout and how to regenerate it.

`FirmwareReleaseFixture.swift` checks those SHA-256 values and that its
`image(chipID:version:size:)` builds the same images, and
`FirmwareFixtureTests.swift` verifies every signature with the development
pair built into Debug builds. Never trust the dev pair for real firmware.

ML-DSA-87 signing is randomized: when the fixture is regenerated, copy all
nine files again and update the hashes in `FirmwareReleaseFixture.swift`.
