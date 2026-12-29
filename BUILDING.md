# Building PDF Editor on your own computers

Each app is built on its own kind of computer: the Windows app on Windows, the Mac app on a Mac.
The Android app can be built on any of them (Linux is easiest).

## One-time setup

| Computer | Install |
|---|---|
| All | [Git](https://git-scm.com), [Flutter](https://docs.flutter.dev/get-started/install) (stable), Python 3 |
| Android (any computer) | Android Studio (gives the Android SDK and Java), then `flutter doctor --android-licenses` |
| DjVu, CBR, CB7 and KFX support | [Rust](https://rustup.rs); for Android also `cargo install cargo-ndk` and `rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android`. Without them the app still builds, but can’t open these formats |
| Windows | Visual Studio 2022 with **Desktop development with C++**; optional: `winget install JRSoftware.InnoSetup` for the installer |
| Mac | Xcode (from the App Store), then `sudo xcode-select --switch /Applications/Xcode.app` and `brew install cocoapods` |

Check with `flutter doctor` — the lines for the platforms you want should be ticked.

## Get the code

```
git clone https://github.com/ssingaram/pdf-editor.git
cd pdf-editor/app
```
(the repository is private: sign in when asked, or run `gh auth login` first)

Later, `git pull` brings in new changes.

## Build

Linux / Mac (Terminal):
```
./build_local.sh            # Android, plus the Mac app on a Mac
./build_local.sh android    # just Android
./build_local.sh macos      # just the Mac app
./build_local.sh linux      # Linux desktop app (not tested)
./build_local.sh test       # run the tests
```

Windows (PowerShell):
```
powershell -ExecutionPolicy Bypass -File .\build_local.ps1            # installer + portable zip
powershell -ExecutionPolicy Bypass -File .\build_local.ps1 android    # Android APK
```

The files appear in `pdf-editor/dist`. The version number is `0.1.<number of commits>`;
set `APP_VERSION` to choose another.

## Building on GitHub instead

Each change pushed to GitHub only runs the quick tests. To build the apps and publish a release:
GitHub → the repository → **Actions** → **Build PDF Editor** → **Run workflow**, tick the
platforms you want (Android, Windows and Mac are all ticked) and press **Run workflow**. The release appears under **Releases** when it finishes.
