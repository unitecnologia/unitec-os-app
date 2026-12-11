import 'package:flutter_test/flutter_test.dart';
import 'package:unitec_os_app/update/app_updater.dart';

void main() {
  test('parseRelease exige apk + sha256 e ignora draft/prerelease', () {
    expect(AppUpdater.parseRelease({'draft': true, 'tag_name': 'v1.0.2'}), isNull);
    expect(
      AppUpdater.parseRelease({'prerelease': true, 'tag_name': 'v1.0.2'}),
      isNull,
    );

    final ok = AppUpdater.parseRelease({
      'tag_name': 'v1.0.2',
      'draft': false,
      'prerelease': false,
      'body': 'versionCode 8\nCorrecoes etapa 1',
      'assets': [
        {
          'name': 'Unitec-OS-1.0.2.apk',
          'browser_download_url': 'https://example/a.apk',
          'size': 123,
        },
        {
          'name': 'Unitec-OS-1.0.2.apk.sha256',
          'browser_download_url': 'https://example/a.apk.sha256',
        },
      ],
    });
    expect(ok, isNotNull);
    expect(ok!.versionName, '1.0.2');
    expect(ok.versionCode, 8);
    expect(ok.apkName, 'Unitec-OS-1.0.2.apk');
  });

  test('ehMaisNova usa versionCode quando presente', () {
    final release = AppRelease(
      tag: 'v1.0.2',
      versionName: '1.0.2',
      versionCode: 8,
      apkName: 'a.apk',
      apkUrl: 'u',
      apkSize: 1,
      sha256Url: 's',
    );
    expect(AppUpdater.ehMaisNova(release, build: 7, versao: '1.0.1'), isTrue);
    expect(AppUpdater.ehMaisNova(release, build: 8, versao: '1.0.1'), isFalse);
  });
}
