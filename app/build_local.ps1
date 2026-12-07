# Build PDF Editor on Windows.
#   .\build_local.ps1            -> Windows installer + portable zip
#   .\build_local.ps1 android    -> Android APK (needs the Android SDK)
#   .\build_local.ps1 test       -> run the automated tests
# Results go to ..\dist. Set $env:APP_VERSION = "0.1.99" to choose the version number.
param([string[]]$Targets = @("windows"))
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$N = try { (git rev-list --count HEAD).Trim() } catch { "1" }
$V = if ($env:APP_VERSION) { $env:APP_VERSION } else { "0.1.$N" }
$env:APP_VERSION = $V
$Dist = Join-Path (Resolve-Path ..) "dist"
New-Item -ItemType Directory -Force $Dist | Out-Null

function Run($cmd) { Write-Host "> $cmd"; Invoke-Expression $cmd; if ($LASTEXITCODE -ne 0) { throw "failed: $cmd" } }

function Fresh($p) {
  if (Test-Path $p) { Remove-Item -Recurse -Force $p }
  Run "flutter create --platforms=$p --org sg.tsk --project-name pdf_editor --no-pub ."
  Run "python ci/patch_platforms.py $p"
  Run "flutter pub get"
  if (Test-Path "icons/$p.yaml") { Run "dart run flutter_launcher_icons -f icons/$p.yaml" }
}

Write-Host "PDF Editor $V"
foreach ($t in $Targets) {
  switch ($t) {
    "windows" {
      Fresh windows
      Run "flutter build windows --release --build-name=$V --build-number=$N --dart-define=APP_VERSION=$V"
      Compress-Archive -Path build\windows\x64\runner\Release\* -DestinationPath "$Dist\PDF-Editor-Windows-portable-$V.zip" -Force
      Write-Host "==> $Dist\PDF-Editor-Windows-portable-$V.zip"
      $iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
      if (-not (Test-Path $iscc)) { $iscc = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe" }
      if (Test-Path $iscc) {
        & $iscc installer\pdf_editor.iss
        if ($LASTEXITCODE -ne 0) { throw "installer failed" }
        Write-Host "==> installer in $Dist"
      } else {
        Write-Host "Inno Setup not found: skipped the installer (winget install JRSoftware.InnoSetup)"
      }
    }
    "android" {
      Fresh android
      Run "flutter build apk --release --build-name=$V --build-number=$N --dart-define=APP_VERSION=$V"
      Copy-Item build\app\outputs\flutter-apk\app-release.apk "$Dist\PDF-Editor-Android-$V.apk"
      Write-Host "==> $Dist\PDF-Editor-Android-$V.apk"
    }
    "test" { Run "flutter pub get"; Run "flutter test test_unit" }
    default { throw "unknown target: $t (windows, android, test)" }
  }
}
