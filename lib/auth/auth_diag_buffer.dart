import 'package:unitec_os_app/diag/app_diag.dart';

/// Compat: encaminha para [AppDiag] (evita ciclos em imports antigos).
class AuthDiagBuffer {
  AuthDiagBuffer._();

  static String? get lastGate => AppDiag.lastAuthGate;

  static void add(String line) {
    // Linhas legadas (device identity etc.) entram como INFO.
    AppDiag.info('auth.buffer', message: line);
  }

  static String dump() => AppDiag.dump();

  static Future<void> clear() => AppDiag.clear();
}
