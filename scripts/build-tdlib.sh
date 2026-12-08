#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root=$PWD
td_commit=96f502d3381f5b6b081c2c70a4dae8cfa09e3d56
openssl_version=3.5.10
minimum_ios=16.0

verify_binary() {
    if ! LC_ALL=C strings -a "$1" | awk -v ssl="$openssl_version" -v td="$td_commit" '
        $1 == "OpenSSL" && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ {
            if ($2 == ssl) found_ssl = 1; else wrong_ssl = 1
        }
        $0 == td { found_td = 1 }
        END { exit !(found_ssl && !wrong_ssl && found_td) }
    '; then
        echo "Expected TDLib $td_commit and only OpenSSL $openssl_version in $1" >&2
        return 1
    fi
    echo "Verified TDLib $td_commit and OpenSSL $openssl_version in $1"
}

case "${1:-}" in
    --verify) verify_binary "$2"; exit ;;
    --device-only) platforms=(iphoneos) ;;
    "") platforms=(iphoneos iphonesimulator) ;;
    *) echo "Usage: $0 [--device-only | --verify executable]" >&2; exit 2 ;;
esac

jobs=${TDLIB_JOBS:-4}
sources="$root/build/tdlib/sources"
work="$root/build/tdlib/$td_commit-$openssl_version"
framework="$root/build/TDLibFramework.xcframework"
mkdir -p "$sources" "$work"

fetch_source() {
    local url=$1 checksum=$2 archive="$sources/$3"
    if ! printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c --status; then
        curl --fail --location --retry 2 --connect-timeout 15 --max-time 180 --output "$archive.part" "$url"
        printf '%s  %s\n' "$checksum" "$archive.part" | shasum -a 256 -c
        mv -f "$archive.part" "$archive"
    fi
}

fetch_source "https://codeload.github.com/tdlib/td/tar.gz/$td_commit" \
    3170d45c41dd41a0d7386ab3eb3d8b6c45e7623ac0448cb445370cf8dc64a322 "tdlib-$td_commit.tar.gz"
fetch_source "https://github.com/openssl/openssl/releases/download/openssl-$openssl_version/openssl-$openssl_version.tar.gz" \
    809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03 "openssl-$openssl_version.tar.gz"

td_source="$work/td-$td_commit"
tar -xf "$sources/tdlib-$td_commit.tar.gz" -C "$work"
tar -xf "$sources/openssl-$openssl_version.tar.gz" -C "$work"

cmake -G Ninja -S "$td_source" -B "$work/host" -DTD_GENERATE_SOURCE_FILES=ON
cmake --build "$work/host" --parallel "$jobs" --target prepare_cross_compiling

headers="$work/headers"
mkdir -p "$headers/td/telegram"
cp "$td_source/td/telegram/td_json_client.h" "$headers/td/telegram/"
cat > "$headers/module.modulemap" <<'MODULE'
module TDLibFramework {
    header "td/telegram/td_json_client.h"
    export *
}
MODULE

framework_args=()
for platform in "${platforms[@]}"; do
    sdk=$(xcrun --sdk "$platform" --show-sdk-path)
    arch=arm64
    openssl_target=ios64-xcrun
    deployment="-miphoneos-version-min=$minimum_ios"
    if [[ $platform == iphonesimulator ]]; then
        arch=$(uname -m)
        openssl_target="iossimulator-$arch-xcrun"
        deployment="-mios-simulator-version-min=$minimum_ios"
    fi
    slice="$work/$platform-$arch"
    ssl_build="$slice/openssl"
    ssl_prefix="$slice/openssl-install"
    td_build="$slice/td"
    archive="$slice/libTDLibFramework.a"
    mkdir -p "$ssl_build"
    (
        cd "$ssl_build"
        export CC=$(xcrun --sdk "$platform" --find clang)
        export SDKROOT="$sdk"
        perl "$work/openssl-$openssl_version/Configure" "$openssl_target" \
            "$deployment" --prefix="$ssl_prefix" no-shared no-tests no-apps
        make -j"$jobs" install_dev
    )

    cmake -G Ninja -S "$td_source" -B "$td_build" \
        -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET="$minimum_ios" \
        -DCMAKE_BUILD_TYPE=Release -DTD_GIT_COMMIT_HASH="$td_commit" -DTD_ENABLE_PCH=ON \
        -DOPENSSL_FOUND=ON -DOPENSSL_CRYPTO_LIBRARY="$ssl_prefix/lib/libcrypto.a" \
        -DOPENSSL_SSL_LIBRARY="$ssl_prefix/lib/libssl.a" -DOPENSSL_LIBRARIES="$ssl_prefix/lib/libssl.a;$ssl_prefix/lib/libcrypto.a" \
        -DOPENSSL_INCLUDE_DIR="$ssl_prefix/include" -DZLIB_INCLUDE_DIR="$sdk/usr/include" \
        -DZLIB_LIBRARY="$sdk/usr/lib/libz.tbd"
    cmake --build "$td_build" --parallel "$jobs" --target tdjson_static
    cp "$td_build/td/telegram/tdjson_export.h" "$headers/td/telegram/"
    find "$td_build" -name 'libtd*.a' -print | LC_ALL=C sort > "$slice/libraries.txt"
    printf '%s\n' "$ssl_prefix/lib/libssl.a" "$ssl_prefix/lib/libcrypto.a" >> "$slice/libraries.txt"
    ZERO_AR_DATE=1 xcrun libtool -static -o "$archive" -filelist "$slice/libraries.txt"
    verify_binary "$archive"
    framework_args+=(-library "$archive" -headers "$headers")
done

# Build into a temporary directory so a failed rebuild preserves the last usable framework.
staging=$(mktemp -d "$root/build/tdlib-framework.XXXXXX")
trap 'rm -rf "$staging"' EXIT
xcodebuild -create-xcframework "${framework_args[@]}" -output "$staging/TDLibFramework.xcframework"
(
    cd "$staging"
    find TDLibFramework.xcframework -type f -print | LC_ALL=C sort | while IFS= read -r file; do
        shasum -a 256 "$file"
    done > TDLibFramework.xcframework.sha256
    shasum -a 256 -c TDLibFramework.xcframework.sha256
)
rm -rf "$framework"
mv "$staging/TDLibFramework.xcframework" "$framework"
mv "$staging/TDLibFramework.xcframework.sha256" "$framework.sha256"
