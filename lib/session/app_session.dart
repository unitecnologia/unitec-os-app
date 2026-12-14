import 'package:shared_preferences/shared_preferences.dart';
import 'package:unitec_os_app/auth/auth_diag.dart';
import 'package:unitec_os_app/auth/credential_store.dart';
import 'package:unitec_os_app/auth/secure_store.dart';
import 'package:unitec_os_app/data/local/app_database.dart';

/// Sessão do técnico — alinhada ao FV (`AppConfig` + `clearSession`):
/// - [token] ativo = sessão logada ([isLoggedIn])
/// - [manterConectado] = `rememberUser` (perfil + cache offline após Sair)
/// - cachedToken/verificador ficam no [CredentialStore], NÃO restauram sessão sozinhos
class AppSession {
  static const _kToken = 'unitec_os_token';
  static const _kUsuario = 'unitec_os_usuario';
  static const _kUsuarioLogin = 'unitec_os_usuario_login';
  static const _kLoginCampo = 'unitec_os_login_campo';
  static const _kTecnico = 'unitec_os_tecnico';
  static const _kUserId = 'unitec_os_user_id';
  static const _kVendedorId = 'unitec_os_vendedor_id';
  static const _kEmpresaId = 'unitec_os_empresa_id';
  static const _kEmpresaNome = 'unitec_os_empresa_nome';
  static const _kEstoqueId = 'unitec_os_estoque_id';
  static const _kEstoqueNome = 'unitec_os_estoque_nome';
  static const _kManter = 'unitec_os_manter_conectado';
  static const _kBloquearEstoqueNegativo = 'unitec_os_bloquear_estoque_negativo';
  static const _kAlterarPrecoPeca = 'unitec_os_alterar_preco_peca';
  static const _kOfflineReady = 'unitec_os_offline_ready';
  static const _kServerUid = 'unitec_os_server_uid';

  static final _secure = SecureStore.instance;

  /// Nome de exibição legado (técnico) — mantido para telas já homologadas.
  static String usuario = 'USUÁRIO';
  /// Nome exibido / técnico (pode vir de user.name da API).
  static String usuarioLogin = 'USUÁRIO';
  /// Login digitado no campo (usado no offline) — separado do nome.
  static String loginCampo = '';
  /// Técnico/vendedor vinculado.
  static String tecnico = 'USUÁRIO';
  static bool manterConectado = false;
  static String? token;
  static int? userId;
  static int? vendedorId;
  static int? empresaId;
  static String? empresaNome;
  static int? estoqueId;
  static String? estoqueNome;
  /// Parâmetro da empresa (ERP). Baixa só no faturamento; app só alerta.
  static bool bloquearEstoqueNegativo = false;
  /// Parâmetro da empresa (ERP → Parâmetros → Ordem de Serviço): permite digitar o valor
  /// unitário das peças. Padrão desabilitado; vale também offline (último valor recebido).
  static bool alterarPrecoPeca = false;
  /// Credenciais offline gravadas (Manter conectado) — não implica sessão ativa.
  static bool offlineReady = false;

  /// Identificador do ERP que emitiu a sessão (estável entre LAN e túnel).
  static String? serverUid;

  static bool get isLoggedIn => token != null && token!.isNotEmpty;

  /// Escopo dos dados locais: servidor + empresa + usuário (null sem usuário).
  static String? get escopoDados {
    final u = userId;
    final e = empresaId;
    if (u == null || u <= 0 || e == null || e <= 0) return null;
    final s = (serverUid == null || serverUid!.trim().isEmpty)
        ? 'srv0'
        : serverUid!.trim();
    return '$s|$e|$u';
  }

  /// Aponta o banco/caches locais para o escopo atual da sessão.
  /// Chamar no boot e após qualquer mudança de usuário, empresa ou servidor.
  static Future<void> aplicarEscopoDados() async {
    await AppDatabase.instance.usarEscopo(
      escopoDados,
      userId: userId,
      empresaId: empresaId,
      nomesUsuario: [tecnico, usuario, usuarioLogin, loginCampo],
    );
  }

  /// Carrega perfil + token ATIVO. Nunca promove cachedToken → sessão
  /// (padrão FV: após Sair o app fica na tela de login até nova autenticação).
  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    // Migra token legado (prefs) → secure storage.
    final legado = prefs.getString(_kToken);
    String? seguro;
    try {
      seguro = await _secure.read(key: _kToken);
    } catch (e) {
      AuthDiag.log('session.load.token', {
        'erro': e.runtimeType.toString(),
      });
    }
    if ((seguro == null || seguro.isEmpty) &&
        legado != null &&
        legado.isNotEmpty) {
      try {
        await _secure.write(key: _kToken, value: legado);
      } catch (_) {}
      await prefs.remove(_kToken);
      token = legado;
    } else {
      token = (seguro != null && seguro.isNotEmpty) ? seguro : null;
      if (legado != null) {
        await prefs.remove(_kToken);
      }
    }

    usuario = prefs.getString(_kUsuario) ?? 'USUÁRIO';
    usuarioLogin = prefs.getString(_kUsuarioLogin) ?? usuario;
    loginCampo = prefs.getString(_kLoginCampo) ?? '';
    tecnico = prefs.getString(_kTecnico) ?? usuario;
    userId = prefs.getInt(_kUserId);
    vendedorId = prefs.getInt(_kVendedorId);
    empresaId = prefs.getInt(_kEmpresaId);
    empresaNome = prefs.getString(_kEmpresaNome);
    estoqueId = prefs.getInt(_kEstoqueId);
    estoqueNome = prefs.getString(_kEstoqueNome);
    manterConectado = prefs.getBool(_kManter) ?? false;
    bloquearEstoqueNegativo = prefs.getBool(_kBloquearEstoqueNegativo) ?? false;
    alterarPrecoPeca = prefs.getBool(_kAlterarPrecoPeca) ?? false;
    offlineReady = prefs.getBool(_kOfflineReady) ?? false;
    serverUid = prefs.getString(_kServerUid);

    AuthDiag.log('session.load', {
      'isLoggedIn': isLoggedIn,
      'manterConectado': manterConectado,
      'offlineReady': offlineReady,
      'empresaId': empresaId,
      'userId': userId,
      'loginCampoLen': loginCampo.length,
      'usuarioLoginLen': usuarioLogin.length,
      'tokenAtivo': isLoggedIn ? 'presente' : 'ausente',
      'promoveuCache': false,
    });
  }

  /// Atualiza só o bloqueio de estoque negativo (vindo da sincronização do catálogo),
  /// sem reescrever o restante do perfil/sessão.
  static Future<void> atualizarBloqueioEstoqueNegativo(bool valor) async {
    if (bloquearEstoqueNegativo == valor) return;
    bloquearEstoqueNegativo = valor;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kBloquearEstoqueNegativo, valor);
  }

  /// Atualiza só o parâmetro "alterar valor unitário das peças" (vindo da sincronização
  /// do catálogo), sem reescrever o restante do perfil/sessão.
  static Future<void> atualizarAlterarPrecoPeca(bool valor) async {
    if (alterarPrecoPeca == valor) return;
    alterarPrecoPeca = valor;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAlterarPrecoPeca, valor);
  }

  /// Persiste perfil em prefs primeiro (como FV), depois o token ativo no secure.
  /// Com Manter conectado, espelha o token ativo no cachedToken (offline após Sair).
  /// Sem token ativo: remove só o token de sessão — não apaga o cache offline.
  static Future<void> persist() async {
    final prefs = await SharedPreferences.getInstance();

    await prefs.setBool(_kManter, manterConectado);
    await prefs.setBool(_kBloquearEstoqueNegativo, bloquearEstoqueNegativo);
    await prefs.setBool(_kAlterarPrecoPeca, alterarPrecoPeca);
    await prefs.setBool(_kOfflineReady, offlineReady);
    await prefs.setString(_kUsuario, usuario);
    await prefs.setString(_kUsuarioLogin, usuarioLogin);
    await prefs.setString(_kLoginCampo, loginCampo);
    await prefs.setString(_kTecnico, tecnico);

    if (serverUid != null && serverUid!.isNotEmpty) {
      await prefs.setString(_kServerUid, serverUid!);
    } else {
      await prefs.remove(_kServerUid);
    }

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
    if (estoqueId != null) {
      await prefs.setInt(_kEstoqueId, estoqueId!);
    } else {
      await prefs.remove(_kEstoqueId);
    }
    if (estoqueNome != null) {
      await prefs.setString(_kEstoqueNome, estoqueNome!);
    } else {
      await prefs.remove(_kEstoqueNome);
    }

    await prefs.reload();
    final empresaOk = prefs.getInt(_kEmpresaId) == empresaId;
    final userOk = prefs.getInt(_kUserId) == userId;
    AuthDiag.log('session.persist.perfil', {
      'empresaOk': empresaOk,
      'userOk': userOk,
      'manter': prefs.getBool(_kManter),
      'offlineReady': prefs.getBool(_kOfflineReady),
      'loginCampoLen': (prefs.getString(_kLoginCampo) ?? '').length,
    });

    if (token != null && token!.isNotEmpty) {
      await _secure.write(key: _kToken, value: token!);
      final lido = await _secure.read(key: _kToken);
      final tokenOk = lido != null && lido == token;
      AuthDiag.log('session.persist.token', {
        'ok': tokenOk,
        'len': token!.length,
        'manterConectado': manterConectado,
      });
      if (!tokenOk) {
        throw StateError('Falha ao confirmar token no secure storage.');
      }
      await prefs.remove(_kToken);
      // Espelha cache offline só com Manter (equiv. cachedToken do FV).
      if (manterConectado) {
        await CredentialStore.saveCachedToken(token!);
      }
    } else {
      await _secure.delete(key: _kToken);
      await prefs.remove(_kToken);
      AuthDiag.log('session.persist.token', {
        'ok': true,
        'acao': 'sem_token_ativo',
        'cacheOfflineIntacto': true,
      });
    }
  }

  /// Garante que o perfil essencial do login online está no SharedPreferences.
  static Future<bool> verificarPerfilPersistido() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final emp = prefs.getInt(_kEmpresaId);
    final uid = prefs.getInt(_kUserId);
    final login = prefs.getString(_kLoginCampo) ?? '';
    final ok = emp != null &&
        emp > 0 &&
        uid != null &&
        uid > 0 &&
        login.trim().isNotEmpty;
    AuthDiag.log('session.verificarPerfil', {
      'ok': ok,
      'empresaId': emp,
      'userId': uid,
      'loginCampoLen': login.length,
      'manter': prefs.getBool(_kManter),
      'offlineReady': prefs.getBool(_kOfflineReady),
    });
    return ok;
  }

  /// Encerra a sessão ativa (padrão FV `clearSession`).
  /// Usa [manterConectado] atual: com Manter, preserva perfil + cache offline;
  /// sem Manter, limpa perfil e segredos.
  static Future<void> clearSession() async {
    final manter = manterConectado;
    AuthDiag.log('session.clearSession', {
      'manterConectado': manter,
      'offlineReady': offlineReady,
    });

    token = null;
    try {
      await _secure.delete(key: _kToken);
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);

    if (!manter) {
      usuario = 'USUÁRIO';
      usuarioLogin = 'USUÁRIO';
      loginCampo = '';
      tecnico = 'USUÁRIO';
      manterConectado = false;
      bloquearEstoqueNegativo = false;
      alterarPrecoPeca = false;
      offlineReady = false;
      userId = null;
      vendedorId = null;
      empresaId = null;
      empresaNome = null;
      estoqueId = null;
      estoqueNome = null;
      await CredentialStore.clearAuthSecrets();
      await clearPersisted();
      serverUid = null;
      try {
        // Sem usuário identificado: banco do escopo anterior fica guardado (OS pendentes
        // intactas) e o app passa a usar o banco "sem escopo".
        await aplicarEscopoDados();
      } catch (_) {}
      AuthDiag.log('session.clearSession', {'preservouOffline': false});
      return;
    }

    // Perfil + Manter + offlineReady + CredentialStore permanecem.
    await prefs.setBool(_kManter, true);
    await prefs.setBool(_kOfflineReady, offlineReady);
    AuthDiag.log('session.clearSession.preservado', {
      'manterConectado': true,
      'offlineReady': offlineReady,
      'empresaId': empresaId,
      'userId': userId,
      'loginCampoLen': loginCampo.length,
    });
  }

  static Future<void> clearPersisted() async {
    final prefs = await SharedPreferences.getInstance();
    await _secure.delete(key: _kToken);
    await prefs.remove(_kToken);
    await prefs.remove(_kUsuario);
    await prefs.remove(_kUsuarioLogin);
    await prefs.remove(_kLoginCampo);
    await prefs.remove(_kTecnico);
    await prefs.remove(_kUserId);
    await prefs.remove(_kVendedorId);
    await prefs.remove(_kEmpresaId);
    await prefs.remove(_kEmpresaNome);
    await prefs.remove(_kEstoqueId);
    await prefs.remove(_kEstoqueNome);
    await prefs.remove(_kManter);
    await prefs.remove(_kBloquearEstoqueNegativo);
    await prefs.remove(_kAlterarPrecoPeca);
    await prefs.remove(_kOfflineReady);
    await prefs.remove(_kServerUid);
  }

  /// Limpeza total (sem Manter / desconectar).
  static Future<void> clear() async {
    manterConectado = false;
    await clearSession();
  }
}
