import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:unitec_os_app/auth/auth_diag.dart';
import 'package:unitec_os_app/auth/secure_store.dart';
import 'package:unitec_os_app/config/device_identity.dart';

/// Credenciais offline (padrão FV), sem senha em texto claro.
///
/// - Verificador: SHA-256(deviceUuid + senha) no secure storage
/// - Token em cache: último JWT válido para restaurar sessão offline
class CredentialStore {
  CredentialStore._();

  static const _verifierKey = 'unitec_os_pwd_verifier';
  static const _cachedTokenKey = 'unitec_os_cached_token';
  static const _loginKey = 'unitec_os_cached_login';

  static FlutterSecureStorage get _storage => SecureStore.instance;

  static String _digest(String senha) {
    final salt = DeviceIdentity.uuid;
    return sha256.convert(utf8.encode('$salt\n$senha')).toString();
  }

  static Future<void> saveVerifier(String senha) async {
    await DeviceIdentity.ensureReady();
    final digest = _digest(senha);
    try {
      await _storage.write(key: _verifierKey, value: digest);
      final lido = await _storage.read(key: _verifierKey);
      final ok = lido == digest;
      AuthDiag.log('credential_store.saveVerifier', {
        'ok': ok,
        'key': _verifierKey,
        'verifyRead': ok,
      });
      if (!ok) {
        throw StateError('Falha ao confirmar verificador no secure storage.');
      }
    } catch (e) {
      AuthDiag.log('credential_store.saveVerifier', {
        'ok': false,
        'erro': e.runtimeType.toString(),
      });
      rethrow;
    }
  }

  static Future<bool> verifySenha(String senha) async {
    await DeviceIdentity.ensureReady();
    try {
      final saved = await _storage.read(key: _verifierKey);
      if (saved == null || saved.isEmpty) {
        AuthDiag.log('credential_store.verifySenha', {
          'resultado': 'sem_verificador',
          'key': _verifierKey,
        });
        return false;
      }
      final ok = saved == _digest(senha);
      AuthDiag.log('credential_store.verifySenha', {
        'resultado': ok ? 'ok' : 'hash_divergente',
        'saltDeviceUuidLen': DeviceIdentity.uuid.length,
      });
      return ok;
    } catch (e) {
      AuthDiag.log('credential_store.verifySenha', {
        'resultado': 'erro_leitura',
        'erro': e.runtimeType.toString(),
      });
      return false;
    }
  }

  static Future<bool> hasVerifier() async {
    try {
      final saved = await _storage.read(key: _verifierKey);
      return saved != null && saved.isNotEmpty;
    } catch (e) {
      AuthDiag.log('credential_store.hasVerifier', {
        'ok': false,
        'erro': e.runtimeType.toString(),
      });
      return false;
    }
  }

  static Future<void> saveCachedToken(String token) async {
    final t = token.trim();
    if (t.isEmpty) {
      await _storage.delete(key: _cachedTokenKey);
      AuthDiag.log('credential_store.saveCachedToken', {
        'ok': true,
        'acao': 'delete',
      });
      return;
    }
    try {
      await _storage.write(key: _cachedTokenKey, value: t);
      final lido = await _storage.read(key: _cachedTokenKey);
      final ok = lido != null && lido.trim() == t;
      AuthDiag.log('credential_store.saveCachedToken', {
        'ok': ok,
        'key': _cachedTokenKey,
        'len': t.length,
        'verifyRead': ok,
      });
      if (!ok) {
        throw StateError('Falha ao confirmar token em cache no secure storage.');
      }
    } catch (e) {
      AuthDiag.log('credential_store.saveCachedToken', {
        'ok': false,
        'erro': e.runtimeType.toString(),
      });
      rethrow;
    }
  }

  static Future<String?> readCachedToken() async {
    try {
      final t = await _storage.read(key: _cachedTokenKey);
      if (t == null || t.trim().isEmpty) {
        AuthDiag.log('credential_store.readCachedToken', {
          'resultado': 'ausente',
          'key': _cachedTokenKey,
        });
        return null;
      }
      AuthDiag.log('credential_store.readCachedToken', {
        'resultado': 'ok',
        'len': t.trim().length,
      });
      return t.trim();
    } catch (e) {
      AuthDiag.log('credential_store.readCachedToken', {
        'resultado': 'erro_leitura',
        'erro': e.runtimeType.toString(),
      });
      return null;
    }
  }

  static Future<void> saveLoginHint(String usuario) async {
    final u = usuario.trim().toUpperCase();
    if (u.isEmpty) {
      await _storage.delete(key: _loginKey);
      AuthDiag.log('credential_store.saveLoginHint', {
        'ok': true,
        'acao': 'delete',
      });
      return;
    }
    try {
      await _storage.write(key: _loginKey, value: u);
      final lido = await _storage.read(key: _loginKey);
      final ok = lido != null && lido.trim().toUpperCase() == u;
      AuthDiag.log('credential_store.saveLoginHint', {
        'ok': ok,
        'len': u.length,
        'verifyRead': ok,
      });
      if (!ok) {
        throw StateError('Falha ao confirmar login hint no secure storage.');
      }
    } catch (e) {
      AuthDiag.log('credential_store.saveLoginHint', {
        'ok': false,
        'erro': e.runtimeType.toString(),
      });
      rethrow;
    }
  }

  static Future<String?> readLoginHint() async {
    try {
      final u = await _storage.read(key: _loginKey);
      if (u == null || u.trim().isEmpty) return null;
      return u.trim().toUpperCase();
    } catch (e) {
      AuthDiag.log('credential_store.readLoginHint', {
        'ok': false,
        'erro': e.runtimeType.toString(),
      });
      return null;
    }
  }

  /// Confirma que token + verificador + hint estão legíveis após o login online.
  static Future<bool> verificarCredenciaisOfflineProntas() async {
    final hasV = await hasVerifier();
    final tok = await readCachedToken();
    final hint = await readLoginHint();
    final ok = hasV && tok != null && tok.isNotEmpty && hint != null;
    AuthDiag.log('credential_store.verificarProntas', {
      'ok': ok,
      'hasVerifier': hasV,
      'hasToken': tok != null,
      'hasHint': hint != null,
    });
    return ok;
  }

  static Future<void> clearAuthSecrets() async {
    AuthDiag.log('credential_store.clearAuthSecrets', {'motivo': 'chamado'});
    await _storage.delete(key: _verifierKey);
    await _storage.delete(key: _cachedTokenKey);
    await _storage.delete(key: _loginKey);
  }
}
