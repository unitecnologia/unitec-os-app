import 'package:unitec_os_app/auth/credential_store.dart';
import 'package:unitec_os_app/config/device_identity.dart';
import 'package:unitec_os_app/diag/app_diag.dart';
import 'package:unitec_os_app/session/app_session.dart';

/// Logs de autenticação — encaminha ao [AppDiag] (sem senha/token/verificador).
class AuthDiag {
  AuthDiag._();

  static void log(String evento, [Map<String, Object?>? campos]) {
    AppDiag.auth(evento, campos);
  }

  static String dump() => AppDiag.dump();

  static String? get lastGate => AppDiag.lastAuthGate;

  static Future<void> clear() => AppDiag.clear();

  static String _mask(String? value) {
    if (value == null || value.isEmpty) return 'vazio';
    if (value.length <= 4) return 'len=${value.length}';
    return 'len=${value.length} head=${value.substring(0, 2)}…';
  }

  static String _tokenMeta(String? token) {
    if (token == null || token.isEmpty) return 'ausente';
    return 'presente len=${token.length}';
  }

  /// Instantâneo sem segredos — chamar no boot e antes/depois do login.
  static Future<void> snapshot(String momento) async {
    await DeviceIdentity.ensureReady();
    final hasVerifier = await CredentialStore.hasVerifier();
    final cached = await CredentialStore.readCachedToken();
    final hint = await CredentialStore.readLoginHint();
    final uuid = DeviceIdentity.uuid;
    log('snapshot:$momento', {
      'deviceApproved': DeviceIdentity.approvedCached,
      'deviceUuid': _mask(uuid),
      'manterConectado': AppSession.manterConectado,
      'offlineReady': AppSession.offlineReady,
      'isLoggedIn': AppSession.isLoggedIn,
      'tokenAtivo': _tokenMeta(AppSession.token),
      'cachedToken': _tokenMeta(cached),
      'hasVerifier': hasVerifier,
      'loginHint': hint == null ? 'ausente' : _mask(hint),
      'loginCampo': _mask(AppSession.loginCampo),
      'usuarioLogin': _mask(AppSession.usuarioLogin),
      'empresaId': AppSession.empresaId,
      'userId': AppSession.userId,
      'lastGate': AppDiag.lastAuthGate ?? 'nenhum',
    });
  }
}
