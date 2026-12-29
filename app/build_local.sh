#!/usr/bin/env bash
# Build PDF Editor on this computer (Linux or macOS).
#   ./build_local.sh            -> everything this computer can build (Android, plus macOS on a Mac)
#   ./build_local.sh android    -> Android APK only
#   ./build_local.sh macos      -> macOS app only (on a Mac)
#   ./build_local.sh linux      -> Linux desktop app (on Linux; not tested)
#   ./build_local.sh test       -> run the automated tests
# Results go to ../dist. Set APP_VERSION=0.1.99 to choose the version number.
set -euo pipefail
cd "$(dirname "$0")"
N=$(git rev-list --count HEAD 2>/dev/null || echo 1)
V="${APP_VERSION:-0.1.$N}"
DIST="$(cd .. && pwd)/dist"
mkdir -p "$DIST"
PY=$(command -v python3 || command -v python)

fresh() { # regenerate a platform folder exactly as the release build does
  rm -rf "$1"
  flutter create --platforms="$1" --org sg.tsk --project-name pdf_editor --no-pub .
  "$PY" ci/patch_platforms.py "$1"
  flutter pub get
  if [ -f "icons/$1.yaml" ]; then dart run flutter_launcher_icons -f "icons/$1.yaml"; fi
}

# The library that reads DjVu, RAR, 7z and KFX (needs Rust; without it the app still opens everything else)
core() { command -v cargo >/dev/null || { echo "Rust not found: DjVu, CBR, CB7 and KFX files won't open in this build"; return 1; }; }
CORE=../native/bookcore

android() {
  fresh android
  if core && command -v cargo-ndk >/dev/null; then
    local libs="$PWD/android/app/src/main/jniLibs"
    (cd $CORE && RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384" cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -o "$libs" build --release --locked)
  fi
  flutter build apk --release --build-name="$V" --build-number="$N" --dart-define=APP_VERSION="$V"
  cp build/app/outputs/flutter-apk/app-release.apk "$DIST/PDF-Editor-Android-$V.apk"
  echo "==> $DIST/PDF-Editor-Android-$V.apk"
}

macos() {
  fresh macos
  flutter build macos --release --build-name="$V" --build-number="$N" --dart-define=APP_VERSION="$V"
  if core; then
    cargo build --release --locked --manifest-path $CORE/Cargo.toml
    local app; app="$(ls -d build/macos/Build/Products/Release/*.app | head -1)"
    cp $CORE/target/release/libbookcore.dylib "$app/Contents/Frameworks/"
    codesign --force --sign - "$app/Contents/Frameworks/libbookcore.dylib"
    codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$app"
  fi
  (cd build/macos/Build/Products/Release && ditto -c -k --sequesterRsrc --keepParent "$(ls -d *.app | head -1)" "$DIST/PDF-Editor-macOS-$V.zip")
  echo "==> $DIST/PDF-Editor-macOS-$V.zip"
}

linux() {
  fresh linux
  flutter build linux --release --build-name="$V" --build-number="$N" --dart-define=APP_VERSION="$V"
  if core; then
    cargo build --release --locked --manifest-path $CORE/Cargo.toml
    cp $CORE/target/release/libbookcore.so build/linux/x64/release/bundle/lib/
  fi
  tar -C build/linux/x64/release -czf "$DIST/PDF-Editor-Linux-$V.tar.gz" bundle
  echo "==> $DIST/PDF-Editor-Linux-$V.tar.gz (run bundle/pdf_editor)"
}

tests() {
  flutter pub get
  cargo build --release --locked --manifest-path $CORE/Cargo.toml
  BOOKCORE_LIB="$(ls "$(cd $CORE && pwd)"/target/release/libbookcore.{so,dylib} 2>/dev/null | head -1)" flutter test test_unit
}

targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then
  targets=(android)
  [ "$(uname)" = "Darwin" ] && targets+=(macos)
fi
echo "PDF Editor $V"
for t in "${targets[@]}"; do
  case "$t" in
    android) android ;;
    macos) macos ;;
    linux) linux ;;
    test) tests ;;
    *) echo "unknown target: $t (android, macos, linux, test)"; exit 1 ;;
  esac
done
