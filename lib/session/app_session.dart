import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sessão do técnico — token em armazenamento seguro; demais prefs locais.
class AppSession {
  static const _kToken = 'unitec_os_token';
  static const _kUsuario = 'unitec_os_usuario';
  static const _kUserId = 'unitec_os_user_id';
  static const _kVendedorId = 'unitec_os_vendedor_id';
  static const _kEmpresaId = 'unitec_os_empresa_id';
  static const _kEmpresaNome = 'unitec_os_empresa_nome';
  static const _kManter = 'unitec_os_manter_conectado';
  static const _kBloquearEstoqueNegativo = 'unitec_os_bloquear_estoque_negativo';

  static const _secure = FlutterSecureStorage(
    aOptions: AndroidOptions(),
  );

  static String usuario = 'USUÁRIO';
  static bool manterConectado = false;
  static String? token;
  static int? userId;
  static int? vendedorId;
  static int? empresaId;
  static String? empresaNome;
  /// Parâmetro da empresa (ERP). Baixa só no faturamento; app só alerta.
  static bool bloquearEstoqueNegativo = false;

  static bool get isLoggedIn => token != null && token!.isNotEmpty;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    // Migra token legado (prefs) → secure storage na 1ª abertura pós-update.
    final legado = prefs.getString(_kToken);
    final seguro = await _secure.read(key: _kToken);
    if ((seguro == null || seguro.isEmpty) && legado != null && legado.isNotEmpty) {
      await _secure.write(key: _kToken, value: legado);
      await prefs.remove(_kToken);
      token = legado;
    } else {
      token = (seguro != null && seguro.isNotEmpty) ? seguro : null;
      if (legado != null) {
        await prefs.remove(_kToken);
      }
    }

    usuario = prefs.getString(_kUsuario) ?? 'USUÁRIO';
    userId = prefs.getInt(_kUserId);
    vendedorId = prefs.getInt(_kVendedorId);
    empresaId = prefs.getInt(_kEmpresaId);
    empresaNome = prefs.getString(_kEmpresaNome);
    manterConectado = prefs.getBool(_kManter) ?? false;
    bloquearEstoqueNegativo = prefs.getBool(_kBloquearEstoqueNegativo) ?? false;
  }

  static Future<void> persist() async {
    final prefs = await SharedPreferences.getInstance();
    if (token == null || token!.isEmpty) {
      await clearPersisted();
      return;
    }
    await _secure.write(key: _kToken, value: token!);
    await prefs.remove(_kToken); // nunca deixar token em prefs
    await prefs.setString(_kUsuario, usuario);
    await prefs.setBool(_kManter, manterConectado);
    await prefs.setBool(_kBloquearEstoqueNegativo, bloquearEstoqueNegativo);
    if (userId != null) {
      await prefs.setInt(_kUserId, userId!);
    } else {
      await prefs.remove(_kUserId);
    }
    if (vendedorId != null) {
      await prefs.setInt(_kVendedorId, vendedorId!);
    } else {
      await prefs.remove(_kVendedorId);
    }
    if (empresaId != null) {
      await prefs.setInt(_kEmpresaId, empresaId!);
    } else {
      await prefs.remove(_kEmpresaId);
    }
    if (empresaNome != null) {
      await prefs.setString(_kEmpresaNome, empresaNome!);
    } else {
      await prefs.remove(_kEmpresaNome);
    }
  }

  static Future<void> clearPersisted() async {
    final prefs = await SharedPreferences.getInstance();
    await _secure.delete(key: _kToken);
    await prefs.remove(_kToken);
    await prefs.remove(_kUsuario);
    await prefs.remove(_kUserId);
    await prefs.remove(_kVendedorId);
    await prefs.remove(_kEmpresaId);
    await prefs.remove(_kEmpresaNome);
    await prefs.remove(_kManter);
    await prefs.remove(_kBloquearEstoqueNegativo);
  }

  static Future<void> clear() async {
    usuario = 'USUÁRIO';
    manterConectado = false;
    bloquearEstoqueNegativo = false;
    token = null;
    userId = null;
    vendedorId = null;
    empresaId = null;
    empresaNome = null;
    await clearPersisted();
  }
}
