import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:unitec_os_app/auth/auth_diag.dart';
import 'package:unitec_os_app/auth/secure_store.dart';
import 'package:unitec_os_app/config/device_identity.dart';

/// Credenciais offline (padrão FV), sem senha em texto claro.
///
/// - Verificador: PBKDF2-HMAC-SHA256 com sal aleatório (+ deviceUuid) no secure storage.
///   Verificadores antigos (SHA-256 simples) continuam válidos e são migrados no
///   primeiro login offline bem-sucedido.
/// - Token em cache: último JWT válido para restaurar sessão offline
/// - Limite de tentativas offline com espera crescente e validade do acesso offline
///   (renovada a cada confirmação online).
class CredentialStore {
  CredentialStore._();

  static const _verifierKey = 'unitec_os_pwd_verifier';
  static const _cachedTokenKey = 'unitec_os_cached_token';
  static const _loginKey = 'unitec_os_cached_login';
  static const _falhasKey = 'unitec_os_off_fails';
  static const _bloqueioAteKey = 'unitec_os_off_lock_until';
  static const _confirmadoEmKey = 'unitec_os_off_confirmed_at';

  /// Tentativas erradas seguidas antes de a espera começar.
  static const maxTentativasOffline = 5;

  /// Quanto tempo o acesso offline vale sem nova confirmação online do ERP.
  static const validadeOffline = Duration(days: 30);

  static const _iteracoesKdf = 12000;

  static FlutterSecureStorage get _storage => SecureStore.instance;

  /// Formato legado (SHA-256 simples) — só para validar/migrar verificadores antigos.
  static String _digest(String senha) {
    final salt = DeviceIdentity.uuid;
    return sha256.convert(utf8.encode('$salt\n$senha')).toString();
  }

  static Future<String> _derivar(String senha, List<int> sal, int iteracoes) {
    final material = utf8.encode('${DeviceIdentity.uuid}\n$senha');
    return Isolate.run(() => base64.encode(_pbkdf2(material, sal, iteracoes)));
  }

  static List<int> _pbkdf2(List<int> senha, List<int> sal, int iteracoes) {
    final hmac = Hmac(sha256, senha);
    final bloco = hmac.convert([...sal, 0, 0, 0, 1]).bytes;
    final resultado = List<int>.from(bloco);
    var u = bloco;
    for (var i = 1; i < iteracoes; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < resultado.length; j++) {
        resultado[j] ^= u[j];
      }
    }
    return resultado;
  }

  static bool _iguais(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static Future<String> _novoVerificador(String senha) async {
    final rnd = Random.secure();
    final sal = List<int>.generate(16, (_) => rnd.nextInt(256));
    final hash = await _derivar(senha, sal, _iteracoesKdf);
    return 'v2:$_iteracoesKdf:${base64.encode(sal)}:$hash';
  }

  static Future<void> saveVerifier(String senha) async {
    await DeviceIdentity.ensureReady();
    final digest = await _novoVerificador(senha);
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
      var ok = false;
      var legado = false;
      if (saved.startsWith('v2:')) {
        final partes = saved.split(':');
        final iteracoes = partes.length == 4 ? int.tryParse(partes[1]) : null;
        if (iteracoes != null && iteracoes > 0) {
          final hash = await _derivar(senha, base64.decode(partes[2]), iteracoes);
          ok = _iguais(hash, partes[3]);
        }
      } else {
        legado = true;
        ok = _iguais(saved, _digest(senha));
      }
      AuthDiag.log('credential_store.verifySenha', {
        'resultado': ok ? 'ok' : 'hash_divergente',
        'formato': legado ? 'legado' : 'v2',
      });
      if (ok && legado) {
        // Migra o verificador antigo (SHA-256 simples) para o formato com KDF.
        try {
          await _storage.write(key: _verifierKey, value: await _novoVerificador(senha));
        } catch (_) {}
      }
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
    await _storage.delete(key: _falhasKey);
    await _storage.delete(key: _bloqueioAteKey);
    await _storage.delete(key: _confirmadoEmKey);
  }

  // ── Segurança do login offline ─────────────────────────────────────────────

  static DateTime? _ultimaConfirmacaoGravada;

  /// O ERP confirmou esta sessão agora (login online ou /auth/me): renova a validade
  /// do acesso offline e zera as tentativas erradas.
  static Future<void> marcarConfirmadoOnline({bool forcar = false}) async {
    final agora = DateTime.now();
    final ultima = _ultimaConfirmacaoGravada;
    if (!forcar && ultima != null && agora.difference(ultima) < const Duration(hours: 1)) {
      return;
    }
    try {
      await _storage.write(
        key: _confirmadoEmKey,
        value: agora.millisecondsSinceEpoch.toString(),
      );
      await _storage.delete(key: _falhasKey);
      await _storage.delete(key: _bloqueioAteKey);
      _ultimaConfirmacaoGravada = agora;
    } catch (_) {}
  }

  /// true quando o acesso offline passou da validade sem confirmação online.
  /// Instalação sem registro (anterior a esta regra): começa a contar agora.
  static Future<bool> acessoOfflineExpirado() async {
    try {
      final raw = await _storage.read(key: _confirmadoEmKey);
      final ms = int.tryParse(raw ?? '');
      if (ms == null) {
        await _storage.write(
          key: _confirmadoEmKey,
          value: DateTime.now().millisecondsSinceEpoch.toString(),
        );
        return false;
      }
      final confirmado = DateTime.fromMillisecondsSinceEpoch(ms);
      return DateTime.now().difference(confirmado) > validadeOffline;
    } catch (_) {
      return false;
    }
  }

  /// Espera restante do bloqueio por tentativas erradas (null = liberado).
  static Future<Duration?> bloqueioOfflineRestante() async {
    try {
      final ms = int.tryParse(await _storage.read(key: _bloqueioAteKey) ?? '');
      if (ms == null) return null;
      final resta = DateTime.fromMillisecondsSinceEpoch(ms).difference(DateTime.now());
      return resta > Duration.zero ? resta : null;
    } catch (_) {
      return null;
    }
  }

  /// Conta uma tentativa offline errada; a partir de [maxTentativasOffline] aplica espera
  /// crescente (1 min, 2, 4 … no máximo 1 h).
  static Future<void> registrarFalhaOffline() async {
    try {
      final falhas = (int.tryParse(await _storage.read(key: _falhasKey) ?? '') ?? 0) + 1;
      await _storage.write(key: _falhasKey, value: '$falhas');
      if (falhas >= maxTentativasOffline) {
        final extra = min(max(falhas - maxTentativasOffline, 0), 6);
        final minutos = min(1 << extra, 60);
        final ate = DateTime.now().add(Duration(minutes: minutos));
        await _storage.write(key: _bloqueioAteKey, value: '${ate.millisecondsSinceEpoch}');
      }
      AuthDiag.log('credential_store.falha_offline', {'falhas': falhas});
    } catch (_) {}
  }

  static Future<void> limparFalhasOffline() async {
    try {
      await _storage.delete(key: _falhasKey);
      await _storage.delete(key: _bloqueioAteKey);
    } catch (_) {}
  }
}
