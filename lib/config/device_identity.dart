import 'dart:convert';
import 'dart:io';

import 'package:android_id/android_id.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:unitec_os_app/auth/auth_diag_buffer.dart';

/// ID estável do aparelho — validar 1x no ERP e pronto.
///
/// Prioridade:
/// 1) ANDROID_ID (sobrevive reinstall / flutter run)
/// 2) Arquivo sticky em /sdcard/UnitecOS (emulador)
/// 3) SharedPreferences + arquivo interno
class DeviceIdentity {
  static const _prefsUuidKey = 'unitec_os_device_uuid_v2';
  static const _prefsApprovedKey = 'unitec_os_device_approved';
  static const _prefsPairingKey = 'unitec_os_device_pairing';
  static const _prefsEmpresasKey = 'unitec_os_empresas_cache';
  static const _fileName = 'unitec_os_device_id.txt';

  static String? _uuid;
  static bool _ready = false;
  static bool approvedCached = false;
  static String? pairingCodeCached;
  static Future<void>? _loading;

  static Future<void> ensureReady() async {
    if (_ready && _uuid != null && _uuid!.isNotEmpty) return;
    _loading ??= _load();
    try {
      await _loading;
    } finally {
      _loading = null;
    }
  }

  static Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final prefsUuid = prefs.getString(_prefsUuidKey)?.trim();
    final androidId = await _androidStableId();
    final sticky = await _readStickyExternal();
    final internal = await _readInternalFile();

    // Prefere UUID já persistido (salt do verificador de senha offline).
    // Só cai para ANDROID_ID/sticky se ainda não houver identidade salva.
    String fonte;
    String? saved = prefsUuid;
    if (saved != null && saved.isNotEmpty) {
      fonte = 'prefs';
    } else if (androidId != null && androidId.isNotEmpty) {
      saved = androidId;
      fonte = 'android_id';
    } else if (sticky != null && sticky.isNotEmpty) {
      saved = sticky;
      fonte = 'sticky';
    } else if (internal != null && internal.isNotEmpty) {
      saved = internal;
      fonte = 'internal';
    } else {
      saved = 'gen-${const Uuid().v4()}';
      fonte = 'gerado';
    }

    final divergiuDePrefs = prefsUuid != null &&
        prefsUuid.isNotEmpty &&
        prefsUuid != saved;
    AuthDiagBuffer.add(
      '[unitec_os_auth] deviceIdentity.load | fonte=$fonte uuidLen=${saved.length} '
      'tinhaPrefs=${prefsUuid != null && prefsUuid.isNotEmpty} '
      'divergiuDePrefs=$divergiuDePrefs '
      'approved=${prefs.getBool(_prefsApprovedKey) ?? false}',
    );

    await prefs.setString(_prefsUuidKey, saved);
    await _writeInternalFile(saved);
    await _writeStickyExternal(saved);

    _uuid = saved;
    approvedCached = prefs.getBool(_prefsApprovedKey) ?? false;
    pairingCodeCached = prefs.getString(_prefsPairingKey);
    _ready = true;
  }

  static Future<String?> _androidStableId() async {
    if (!Platform.isAndroid) return null;

    try {
      final id = await const AndroidId().getId();
      final clean = (id ?? '').trim();
      if (clean.isNotEmpty) return 'android-$clean';
    } catch (_) {}

    try {
      final info = DeviceInfoPlugin();
      final a = await info.androidInfo;
      final id = a.id.trim();
      if (id.isNotEmpty) return 'android-$id';
      final fp = a.fingerprint.trim();
      if (fp.isNotEmpty) {
        return 'android-fp-${fp.hashCode.abs()}';
      }
    } catch (_) {}

    return null;
  }

  /// Fora do sandbox do app — sobrevive a uninstall no emulador.
  static Future<String?> _readStickyExternal() async {
    if (!Platform.isAndroid) return null;
    for (final path in const [
      '/sdcard/UnitecOS/device_id.txt',
      '/storage/emulated/0/UnitecOS/device_id.txt',
    ]) {
      try {
        final f = File(path);
        if (await f.exists()) {
          final t = (await f.readAsString()).trim();
          if (t.isNotEmpty) return t;
        }
      } catch (_) {}
    }
    return null;
  }

  static Future<void> _writeStickyExternal(String value) async {
    if (!Platform.isAndroid) return;
    for (final path in const [
      '/sdcard/UnitecOS/device_id.txt',
      '/storage/emulated/0/UnitecOS/device_id.txt',
    ]) {
      try {
        final f = File(path);
        await f.parent.create(recursive: true);
        await f.writeAsString(value, flush: true);
        return;
      } catch (_) {}
    }
  }

  static String get uuid {
    if (_uuid == null || _uuid!.isEmpty) {
      throw StateError('DeviceIdentity.ensureReady() deve ser chamado antes do uso.');
    }
    return _uuid!;
  }

  static String get shortId {
    final u = uuid.replaceAll('-', '');
    if (u.length <= 8) return u.toUpperCase();
    return u.substring(u.length - 8).toUpperCase();
  }

  static String get deviceName {
    if (Platform.isAndroid) return 'Android Unitec OS';
    if (Platform.isIOS) return 'iOS Unitec OS';
    return 'Windows Unitec OS';
  }

  static String get platform {
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return Platform.operatingSystem;
  }

  static Future<void> setApproved(bool value) async {
    approvedCached = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsApprovedKey, value);
  }

  static Future<void> setPairingCode(String? code) async {
    final clean = (code ?? '').trim();
    pairingCodeCached = clean.isEmpty ? null : clean;
    final prefs = await SharedPreferences.getInstance();
    if (pairingCodeCached == null) {
      await prefs.remove(_prefsPairingKey);
    } else {
      await prefs.setString(_prefsPairingKey, pairingCodeCached!);
    }
  }

  /// Cache das empresas (login offline com aparelho já autorizado).
  static Future<void> cacheEmpresas(List<Map<String, dynamic>> empresas) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsEmpresasKey, jsonEncode(empresas));
  }

  static Future<List<Map<String, dynamic>>> empresasEmCache() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsEmpresasKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<String?> _readInternalFile() async {
    try {
      final file = await _idFile();
      if (!await file.exists()) return null;
      final text = (await file.readAsString()).trim();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeInternalFile(String value) async {
    try {
      final file = await _idFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(value, flush: true);
    } catch (_) {}
  }

  static Future<File> _idFile() async {
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return File(p.join(appData, 'UnitecOS', _fileName));
      }
    }
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, _fileName));
  }
}
