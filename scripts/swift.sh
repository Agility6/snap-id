#!/bin/bash
# Build Rust first. Pass the content-addressed archive to SwiftPM so changes
# to Rust alone invalidate its link command, even with a warm Swift build.
set -euo pipefail
cd "$(dirname "$0")/.."
case ${1:-} in
    build|test) ;;
    *) printf 'usage: scripts/swift.sh build|test [-c debug|release] [SwiftPM options]\n' >&2; exit 2 ;;
esac
if [[ -x build/rust-tools/cargo/bin/cargo ]]; then
    export CARGO_HOME="$PWD/build/rust-tools/cargo" RUSTUP_HOME="$PWD/build/rust-tools/rustup"
    export PATH="$CARGO_HOME/bin:$PATH"
fi
command -v cargo >/dev/null || { printf 'Install Rust with rustup (see rust-toolchain.toml).\n' >&2; exit 1; }
profile=debug
arch=$(uname -m)
prev=''
for arg in "$@"; do
    case "$prev" in
        -c|--configuration) profile=$arg ;;
        --arch) arch=$arg ;;
    esac
    case "$arg" in
        --configuration=*) profile=${arg#*=} ;;
        --arch=*) arch=${arg#*=} ;;
    esac
    prev=$arg
done
case $arch in
    arm64) target=aarch64-apple-darwin ;;
    x86_64) target=x86_64-apple-darwin ;;
    *) printf 'Unsupported macOS architecture: %s\n' "$arch" >&2; exit 2 ;;
esac
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --manifest-path rust/Cargo.toml --target-dir rust/target --locked --target "$target" --profile "${profile/debug/dev}"
dir="$PWD/rust/target/$target/$profile"
archive="$dir/libsnapid_core.a"
sum=$(shasum -a 256 "$archive" | cut -d ' ' -f 1)
link="$dir/snapid-$sum.a"
if [[ ! -f $link ]]; then ln "$archive" "$link"; fi
exec swift "$@" -Xlinker "$link"
