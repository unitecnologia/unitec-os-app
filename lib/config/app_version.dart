import 'package:package_info_plus/package_info_plus.dart';

/// Informações de versão do aplicativo (ponto único de controle).
///
/// Mantenha em sincronia com a linha `version:` do pubspec.yaml.
/// `ci/build_release_apk.ps1` **exige** essa sincronia e falha se divergir.
/// `kAppVersion` / `kAppBuild` alimentam a checagem de atualização (GitHub Release).
const String kAppName = 'Unitec OS';
const String kAppVersion = '1.0.20';
const int kAppBuild = 26;

/// Texto pronto para exibição (ex.: "v1.0.19 (25)").
const String kAppVersionLabel = 'v$kAppVersion ($kAppBuild)';

/// Versão do app (pubspec / PackageInfo / build do Codemagic).
class AppVersion {
  AppVersion._();

  static String name = kAppVersion;
  static String build = '$kAppBuild';

  /// Ex.: `1.0.19 (25)`
  static String get label => '$name ($build)';

  /// Ex.: `1.0.19+25` — envio ao ERP / registro de aparelho.
  static String get full => '$name+$build';

  static Future<void> load() async {
    try {
      final info = await PackageInfo.fromPlatform();
      name = info.version.isNotEmpty ? info.version : name;
      build = info.buildNumber.isNotEmpty ? info.buildNumber : build;
    } catch (_) {
      // Mantém defaults se a plataforma não informar.
    }
  }
}
