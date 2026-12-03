#!/bin/bash
# Run on macOS before opening the project. Keep generated code outside source control.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.git-build"
revision=49e408b3208bc3093757a1c2db938d3590f3f412
src="$root/libgit2-$revision"
mkdir -p "$root"
if [[ ! -d "$src" ]]; then
    curl --fail --location --retry 3 "https://codeload.github.com/libgit2/libgit2/tar.gz/$revision" -o "$root/source.tgz"
    echo "173c45822177d73bb1a97555d864ad04a3e0486eb0bc3455443a4669a35d8aa2  $root/source.tgz" | shasum -a 256 -c -
    tar xzf "$root/source.tgz" -C "$root"
fi
for sdk in "${@:-macosx}"; do
    platform=()
    case "$sdk" in
        macosx) arch=$(uname -m); platform=(-DCMAKE_OSX_DEPLOYMENT_TARGET="$(sw_vers -productVersion)") ;;
        iphoneos) arch=arm64; platform=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0) ;;
        iphonesimulator) arch="arm64;x86_64"; platform=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0) ;;
        *) exit 2 ;;
    esac
    cmake -S "$src" -B "$root/build-$sdk" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        "${platform[@]}" -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$root/$sdk" -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF \
        -DBUILD_CLI=OFF -DUSE_SSH=OFF -DUSE_HTTPS=SecureTransport -DUSE_NTLMCLIENT=OFF \
        -DUSE_GSSAPI=OFF -DUSE_ICONV=OFF -DREGEX_BACKEND=builtin
    cmake --build "$root/build-$sdk" --parallel 4 --target install
    if [[ "$sdk" == iphonesimulator ]]; then
        xcrun lipo "$root/$sdk/lib/libgit2.a" -verify_arch arm64 x86_64
    fi
done
