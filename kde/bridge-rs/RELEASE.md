# Packaging the Linux x86-64 bridge

Build on the oldest supported Linux/glibc baseline you intend to support.
Use the Rust crate from the exact release source and do not enable native-only
CPU optimizations if you want to distribute one binary to different machines.

```sh
cargo build --locked --release --manifest-path kde/bridge-rs/Cargo.toml
python3 kde/bridge-rs/package-release.py v0.1.0-preview.1 \
  kde/bridge-rs/target/release/end4-kwin-bridge /path/to/new-release-assets
```

Use the intended version tag and a new output directory. The command writes
the ELF, the SHA-256 list, a version pin, and a copy of the project license.
Test that exact ELF in the target distributions before distributing it, and
record its actual glibc requirement. The Rust target's platform support
table is not a substitute for inspecting the resulting executable.

Copy `release-binary.json` from this directory into `kde/bridge-rs/` of the
checkout whose release tag matches the pin. Include that pin in the source
revision people will install or update to. Attach
`end4-kwin-bridge-linux-x86_64` and `SHA256SUMS` to the matching official
GitHub release. Keep the binary and checksum out of Git history.

For an offline rehearsal, copy the pin into the source checkout and run:

```sh
python3 kde/bin/end4-installer --dry-run --bridge-file /path/to/end4-kwin-bridge-linux-x86_64
python3 kde/bin/end4-installer --install --bridge-file /path/to/end4-kwin-bridge-linux-x86_64
```

The dry run does not fetch or read the binary. On install or update, the
installer verifies the bytes against the source pin before any transaction
writes. It will not substitute the Python bridge if a release download or
verification fails. To bypass the release asset deliberately, choose
`--build-from-source` or `--no-rust`.

The downloader uses the official public GitHub release URL; no credentials
are sent. An empty or private repository cannot exercise this URL yet.
The same digest is used for `--bridge-file` and the release download.
