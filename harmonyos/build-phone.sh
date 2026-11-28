#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cli=${HARMONY_CLI_HOME:-"$HOME/Library/Developer/HarmonyOS/command-line-tools"}
cache=${WHATSAQQ_BUILD_DIR:-"${XDG_CACHE_HOME:-$HOME/Library/Caches}/whatsaqq-build"}
mkdir -p -- "$cache"
cache=$(cd -- "$cache" && pwd)
export DEVECO_SDK_HOME=${DEVECO_SDK_HOME:-"$cli/sdk"}
export JAVA_HOME=${JAVA_HOME:-"$cli/jbr/Contents/Home"}
export PATH="$cli/bin:$HOME/.cargo/bin:$PATH"

target=aarch64-unknown-linux-ohos
ndk="$DEVECO_SDK_HOME/default/openharmony/native"
compiler="$ndk/llvm/bin/$target-clang"
if [[ ! -x "$compiler" ]]; then
    printf 'HarmonyOS SDK compiler missing: %s\n' "$compiler" >&2
    exit 1
fi

export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="$compiler"
export CC_aarch64_unknown_linux_ohos="$compiler"
export AR_aarch64_unknown_linux_ohos="$ndk/llvm/bin/llvm-ar"
export RANLIB_aarch64_unknown_linux_ohos="$ndk/llvm/bin/llvm-ranlib"
export CARGO_TARGET_DIR="$cache/native"
cargo rustc --locked --manifest-path "$project/native/Cargo.toml" --target "$target" \
    -- -C link-arg=-Wl,-soname,libwhatsaqq_core.so -C link-arg=-Wl,--no-undefined

stage=$(mktemp -d "$cache/project.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
cp -R -- "$project/AppScope" "$project/hvigor" "$stage/"
cp -- "$project/build-profile.json5" "$project/hvigorfile.ts" "$project/oh-package.json5" "$stage/"
mkdir -p -- "$stage/entry/libs/arm64-v8a"
cp -R -- "$project/entry/src" "$stage/entry/"
cp -- "$project/entry/build-profile.json5" "$project/entry/hvigorfile.ts" \
    "$project/entry/oh-package.json5" "$project/entry/oh-package-lock.json5" "$stage/entry/"

libs="$stage/entry/libs/arm64-v8a"
cp -- "$CARGO_TARGET_DIR/$target/debug/libwhatsaqq_core.so" "$libs/"
"$compiler" -std=c11 -fPIC -shared -Wall -Wextra -Werror -Wl,--no-undefined \
    -Wl,-soname,libwhatsaqq.so -o "$libs/libwhatsaqq.so" "$stage/entry/src/main/cpp/bridge.c" \
    -L"$libs" -lwhatsaqq_core -lace_napi.z

(
    cd -- "$stage"
    ohpm install
    hvigorw assembleHap --mode module -p module=entry@default -p product=default \
        -p buildMode=debug --no-daemon
)
out=${WHATSAQQ_HAP_OUTPUT:-"$cache/WhatsAqq-phone-unsigned.hap"}
cp -- "$stage/entry/build/default/outputs/default/entry-default-unsigned.hap" "$out"
printf 'WhatsAqq HAP: %s\n' "$out"
