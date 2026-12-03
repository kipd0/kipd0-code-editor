#!/bin/bash
# Produce libssh2 and its private crypto dependency alongside the Git SDK slices.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.git-build"
mkdir -p "$root"
fetch() {
    local repo=$1 rev=$2 hash=$3
    if [[ ! -d "$root/${repo##*/}-$rev" ]]; then
        curl -fsSL --retry 3 "https://codeload.github.com/$repo/tar.gz/$rev" -o "$root/$rev.tgz"
        echo "$hash  $root/$rev.tgz" | shasum -a 256 -c -
        tar xzf "$root/$rev.tgz" -C "$root"
    fi
}
ssl=8cf17aaeb4599f8af87fefd810b5b5fee90fe69e
ssh=a312b43325e3383c865a87bb1d26cb52e3292641
fetch openssl/openssl "$ssl" 03154360ff8808ac38da7530cd69d211e105683e077e9835e48161493c3d0050
fetch libssh2/libssh2 "$ssh" 2501e79b036b7fa50ac1f43d0151398049770fc5696d12bc8e4e293e082c545d
if ! grep -Fq 'session->open_channel->exit_status = -1;' "$root/libssh2-$ssh/src/channel.c"; then
    patch -d "$root/libssh2-$ssh" -p1 < scripts/ssh-exit-status.patch
fi
for sdk in "$@"; do
    prefix="$root/$sdk"
    mkdir -p "$prefix"/{lib,include}
    case "$sdk" in
        iphoneos) arches=(arm64); min=-miphoneos-version-min=16.0 ;;
        iphonesimulator) arches=(arm64 x86_64); min=-mios-simulator-version-min=16.0 ;;
        *) exit 2 ;;
    esac
    crypto=()
    transport=()
    for arch in "${arches[@]}"; do
        build="$root/crypto-$sdk-$arch"
        mkdir -p "$build"
        if [[ "$sdk" == iphoneos ]]; then target=ios64-xcrun; else target="iossimulator-$arch-xcrun"; fi
        (cd "$build"
         "$root/openssl-$ssl/Configure" "$target" "$min" no-shared no-tests no-apps no-module no-engine no-dso no-autoload-config
         make -j"$(sysctl -n hw.ncpu)" build_generated libcrypto.a)
        crypto+=("$build/libcrypto.a")
        headers="$build/merged/openssl"
        mkdir -p "$headers"
        cp "$root/openssl-$ssl"/include/openssl/*.h "$headers/"
        cp "$build"/include/openssl/*.h "$headers/"
        b="$root/ssh-$sdk-$arch"
        cmake -S "$root/libssh2-$ssh" -B "$b" -DCMAKE_SYSTEM_NAME=iOS \
            -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" -DCMAKE_OSX_ARCHITECTURES="$arch" \
            -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 -DCMAKE_BUILD_TYPE=Release -DCRYPTO_BACKEND=OpenSSL \
            -DOPENSSL_CRYPTO_LIBRARY="$build/libcrypto.a" -DOPENSSL_INCLUDE_DIR="$build/merged" \
            -DBUILD_SHARED_LIBS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_TESTING=OFF -DCMAKE_INSTALL_PREFIX="$b/install"
        cmake --build "$b" --parallel 4 --target install
        transport+=("$b/install/lib/libssh2.a")
        cp "$b"/install/include/libssh2*.h "$prefix/include/"
    done
    xcrun lipo -create "${crypto[@]}" -output "$prefix/lib/libcrypto.a"
    xcrun lipo -create "${transport[@]}" -output "$prefix/lib/libssh2.a"
done
