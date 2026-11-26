#!/usr/bin/env bash
# Reproducibly build libhirsel_ios_bridge.a for macOS, iOS Simulator, and iOS Device
# and print their SHA-256 pins for package/hirsel.toml.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRIDGE="$ROOT/bridge"
OUT="$ROOT/package/native"
mkdir -p "$OUT"

DEV_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
LLVM_AR="${LLVM_AR:-/Users/gm/Downloads/hirsel/target/macos-release/llvm-23.1.5/bin/llvm-ar}"
if [[ ! -x "$LLVM_AR" ]]; then
  LLVM_AR="$(xcrun -f ar)"
fi

build_one() {
  local name="$1"
  local triple="$2"
  local sdk="$3"
  local sdk_path
  sdk_path="$(DEVELOPER_DIR="$DEV_DIR" xcrun --sdk "$sdk" --show-sdk-path)"
  local obj="$OUT/hirsel_ios_bridge-${name}.o"
  local lib="$OUT/libhirsel_ios_bridge-${name}.a"
  rm -f "$obj" "$lib"

  DEVELOPER_DIR="$DEV_DIR" xcrun --sdk "$sdk" clang \
    -target "$triple" \
    -isysroot "$sdk_path" \
    -std=c11 -O2 -fPIC -fno-ident -D_FORTIFY_SOURCE=0 \
    -c "$BRIDGE/hirsel_ios_bridge.c" -o "$obj"

  if [[ "$LLVM_AR" == *llvm-ar ]]; then
    "$LLVM_AR" --format=darwin rcs "$lib" "$obj"
  else
    "$LLVM_AR" rcs "$lib" "$obj"
  fi
  rm -f "$obj"

  local sha
  sha="$(shasum -a 256 "$lib" | awk '{print $1}')"
  echo "${name}: ${lib}"
  echo "  sha256 = \"${sha}\""
}

build_one "aarch64-apple-darwin"  "arm64-apple-macos26.0"           "macosx"
build_one "aarch64-apple-ios-sim" "arm64-apple-ios18.0-simulator"   "iphonesimulator"
build_one "aarch64-apple-ios"     "arm64-apple-ios18.0"             "iphoneos"
