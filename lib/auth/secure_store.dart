import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Instância única do secure storage.
///
/// `resetOnError: false` evita apagar token/verificador se houver falha
/// pontual de descriptografia (comportamento padrão do plugin apagava a chave).
class SecureStore {
  SecureStore._();

  static const FlutterSecureStorage instance = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      migrateOnAlgorithmChange: true,
      migrateWithBackup: true,
    ),
    iOptions: IOSOptions(),
  );
}
