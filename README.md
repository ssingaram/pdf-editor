# PDF Editor

Suresh's personal PDF editor.

- `app/` — native Flutter app for Windows, Android and macOS (pdfrx/PDFium for rendering and page assembly, Syncfusion PDF for drawing annotations and forms — Syncfusion Community License).
- `web/` — version 1, the single-file web editor (reference implementation; build with `python build.py` after `npm i`).
- `.github/workflows/build.yml` — builds the Windows installer, Android APK and macOS app on every push to `main` and publishes them as a GitHub release.

Platform folders are generated in CI by `flutter create` and patched by `app/ci/patch_platforms.py` (file associations, app name, icons).
