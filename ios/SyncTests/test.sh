#!/bin/bash
# Use the same pinned libssh2 include/library paths as the OpenSSH bridge test.
set -euo pipefail
cd "$(dirname "$0")/.."
export BUILD_TEST_RUSTC="${BUILD_TEST_RUSTC:-$(command -v rustup >/dev/null && rustup which rustc || command -v rustc)}"
cargo build --locked --manifest-path ../server/Cargo.toml
export BUILD_TEST_HELPER="$(cd ../server && pwd)/target/debug/kipd0-helper"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cc -O2 -Wall -Wextra -Werror -c Sync/SyncIO.c -o "$temp/io.o"
cc -O2 -Wall -Wextra -Werror -c Connections/SSH.c -o "$temp/ssh.o"
swiftc -swift-version 5 -import-objc-header Sync/SyncIO.h \
    Sync/SyncFiles.swift Sync/SyncManifest.swift Sync/SyncEngine.swift Build/RemoteBuild.swift Build/PersistentJob.swift SyncTests/Integration.swift \
    "$temp/io.o" "$temp/ssh.o" -lssh2 -lcrypto -o "$temp/sync-tests"
"${PYTHON:-/usr/bin/python3}" ConnectionTests/openssh.py --sync-driver "$temp/sync-tests"
