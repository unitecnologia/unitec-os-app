# Build local do APK release assinado do Unitec OS.
# Nao publica no GitHub. Versao = pubspec.yaml (sem bump).
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

$env:JAVA_HOME = 'C:\Program Files\Android\Android Studio\jbr'
if (-not (Test-Path "$env:JAVA_HOME\bin\java.exe")) {
  throw "JAVA_HOME invalido: $env:JAVA_HOME"
}
$env:Path = "$env:JAVA_HOME\bin;$env:Path"

$pubspec = Get-Content (Join-Path $Root 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*([^\s]+)') {
  throw 'version nao encontrada em pubspec.yaml'
}
$full = $Matches[1].Trim()
$versionName = $full.Split('+')[0]
$versionCode = $full.Split('+')[1]
if (-not $versionCode) { throw "versionCode ausente em version: $full" }
if ($versionCode -notmatch '^\d+$') {
  throw "versionCode invalido em pubspec: $versionCode"
}

# Trava: app_version.dart deve espelhar pubspec (updater usa as constantes).
$appVersionPath = Join-Path $Root 'lib\config\app_version.dart'
if (-not (Test-Path $appVersionPath)) {
  throw "Falta $appVersionPath"
}
$appVersionSrc = Get-Content $appVersionPath -Raw
if ($appVersionSrc -notmatch "(?m)const String kAppVersion = '([^']+)'") {
  throw 'kAppVersion nao encontrado em app_version.dart'
}
$dartVersion = $Matches[1].Trim()
if ($appVersionSrc -notmatch '(?m)const int kAppBuild = (\d+);') {
  throw 'kAppBuild nao encontrado em app_version.dart'
}
$dartBuild = $Matches[1].Trim()
if ($dartVersion -ne $versionName -or $dartBuild -ne $versionCode) {
  throw @"
Divergencia de versao:
  pubspec.yaml        = $versionName+$versionCode
  app_version.dart    = $dartVersion+$dartBuild
Alinhe kAppVersion/kAppBuild com a linha version: do pubspec antes do build.
"@
}
Write-Host "==> Versao alinhada: $versionName+$versionCode (pubspec = app_version.dart)"

$keyProps = Join-Path $Root 'android\key.properties'
if (-not (Test-Path $keyProps)) {
  throw 'android/key.properties ausente - necessario para assinar com ci/unitecos-release.p12'
}

$keystore = Join-Path $Root 'ci\unitecos-release.p12'
if (-not (Test-Path $keystore)) {
  throw "Keystore ausente: $keystore"
}

$manifest = Join-Path $Root 'android\app\src\main\AndroidManifest.xml'
$xmlDir = Join-Path $Root 'android\app\src\main\res\xml'
foreach ($f in @(
  $manifest,
  (Join-Path $xmlDir 'backup_rules.xml'),
  (Join-Path $xmlDir 'data_extraction_rules.xml'),
  (Join-Path $xmlDir 'file_paths.xml')
)) {
  if (-not (Test-Path $f)) { throw "Android incompleto: falta $f" }
}
if (-not (Select-String -Path $manifest -Pattern 'android:allowBackup="false"' -Quiet)) {
  throw 'Manifest sem allowBackup=false'
}
if (-not (Select-String -Path $manifest -Pattern 'REQUEST_INSTALL_PACKAGES' -Quiet)) {
  throw 'Manifest sem REQUEST_INSTALL_PACKAGES'
}

Write-Host '==> flutter pub get'
flutter pub get

Write-Host "==> flutter build apk --release ($versionName+$versionCode)"
flutter build apk --release --build-name="$versionName" --build-number="$versionCode"

$apkCandidates = @(
  (Join-Path $Root "build\app\outputs\apk\release\Unitec-OS-$versionName.apk"),
  (Join-Path $Root "build\app\outputs\flutter-apk\app-release.apk"),
  (Join-Path $Root "build\app\outputs\apk\release\app-release.apk")
)
$apk = $apkCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $apk) {
  Get-ChildItem -Recurse (Join-Path $Root 'build\app\outputs') -Filter '*.apk' -ErrorAction SilentlyContinue |
    ForEach-Object { Write-Host "  encontrado: $($_.FullName)" }
  throw 'APK release nao encontrado apos o build'
}

# Copia com nome estavel para instalacao no telefone de testes.
$destDir = Join-Path $Root 'dist'
New-Item -ItemType Directory -Force -Path $destDir | Out-Null
$stable = Join-Path $destDir "Unitec-OS-$versionName.apk"
Copy-Item -Force $apk $stable

Write-Host "==> APK: $stable"
Write-Host "    versionName=$versionName versionCode=$versionCode"
Write-Host "    Canal de update: https://github.com/unitecnologia/unitec-os-app/releases"
Get-Item $stable | Format-List FullName, Length, LastWriteTime
