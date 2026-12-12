import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:unitec_os_app/auth/auth_diag.dart';
import 'package:unitec_os_app/auth/credential_store.dart';
import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/config/erp_url.dart';
import 'package:unitec_os_app/config/app_version.dart';
import 'package:unitec_os_app/data/local/app_database.dart';
import 'package:unitec_os_app/services/api_client.dart';
import 'package:unitec_os_app/session/app_session.dart';

class EmpresaOption {
  const EmpresaOption({required this.id, required this.nome});

  final int id;
  final String nome;
}

class UserOption {
  const UserOption({
    required this.id,
    required this.name,
    this.empresaId,
    this.vendedorId,
  });

  final int id;
  final String name;
  final int? empresaId;
  final int? vendedorId;
}

class DeviceStatus {
  const DeviceStatus({
    required this.status,
    required this.approved,
    this.pairingCode,
  });

  final String status;
  final bool approved;
  final String? pairingCode;
}

class AuthService {
  AuthService({ApiClient? client}) : _client = client ?? ApiClient();

  final ApiClient _client;

  Future<bool> ping() async {
    try {
      final json = await _client.getJson(
        '/ping',
        auth: false,
        device: false,
        timeout: const Duration(seconds: 4),
      );
      return json['ok'] == true || json.isNotEmpty;
    } on ApiException catch (e) {
      // 401/403 são resposta do ERP, não queda de túnel.
      return e.isAuth;
    } catch (_) {
      return false;
    }
  }

  /// Testa o endereço informado. Túnel Cloudflare / unierp.uk não cai para 10.0.2.2/127.0.0.1.
  /// Em falha de URL pública, grava a URL pedida (sem voltar ao IP antigo) e retorna null.
  Future<String?> discoverDevServer({String? preferred}) async {
    final anterior = ApiConfig.erpBaseUrl;
    final preferidaNorm = ErpUrl.normalize(preferred ?? '');
    final candidatos = ErpUrl.candidatosProva(
      atual: anterior,
      preferida: preferred,
      locais: ApiConfig.devCandidates,
    );

    for (final url in candidatos) {
      ApiConfig.setErpBaseUrl(url);
      if (await ping()) {
        await ApiConfig.saveUrl();
        return ApiConfig.erpBaseUrl;
      }
    }

    // Usuário pediu um host público: mantém e salva para não “voltar ao IP antigo”.
    if (preferidaNorm.isNotEmpty && ErpUrl.ehPublicaUrl(preferidaNorm)) {
      ApiConfig.setErpBaseUrl(preferidaNorm);
      await ApiConfig.saveUrl();
      return null;
    }

    ApiConfig.setErpBaseUrl(anterior);
    return null;
  }

  Future<DeviceStatus> registerDevice() async {
    final json = await _client.postJson(
      '/devices/register',
      body: {
        'device_uuid': DeviceIdentity.uuid,
        'device_name': DeviceIdentity.deviceName,
        'platform': DeviceIdentity.platform,
        'app_version': AppVersion.full,
      },
      auth: false,
      device: false,
    );
    final status = DeviceStatus(
      status: '${json['status'] ?? 'desconhecido'}',
      approved: json['approved'] == true,
      pairingCode: json['pairing_code']?.toString(),
    );
    await _persistirStatusAparelho(status);
    return status;
  }

  Future<DeviceStatus> deviceStatus() async {
    final json = await _client.getJson(
      '/devices/status?device_uuid=${Uri.encodeComponent(DeviceIdentity.uuid)}',
      auth: false,
      device: false,
    );
    final status = DeviceStatus(
      status: '${json['status'] ?? 'desconhecido'}',
      approved: json['approved'] == true,
      pairingCode: json['pairing_code']?.toString(),
    );
    await _persistirStatusAparelho(status);
    return status;
  }

  Future<void> _persistirStatusAparelho(DeviceStatus status) async {
    await DeviceIdentity.setApproved(status.approved);
    if (status.pairingCode != null && status.pairingCode!.trim().isNotEmpty) {
      await DeviceIdentity.setPairingCode(status.pairingCode);
    }
  }

  /// Confirma no ERP se o aparelho ainda está autorizado (quando a rede volta).
  /// Em falha de rede mantém a autorização local — não confunde com revogação.
  Future<DeviceStatus?> revalidarAparelho() async {
    await DeviceIdentity.ensureReady();
    try {
      return await deviceStatus();
    } on ApiException catch (e) {
      if (e.isDeviceBlocked) {
        await DeviceIdentity.setApproved(false);
        return DeviceStatus(
          status: e.code ?? 'revogado',
          approved: false,
          pairingCode: DeviceIdentity.pairingCodeCached,
        );
      }
      if (e.isOffline) return null;
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Invalida autorização local só quando o ERP confirma bloqueio do aparelho.
  /// Apaga credenciais offline (não a base/OS pendentes) — padrão FV sessão recusada.
  Future<bool> syncDeviceApprovalFromError(Object e) async {
    final blocked = e is ApiException
        ? e.isDeviceBlocked
        : '$e'.toLowerCase().contains('aguardando autoriza');
    if (!blocked) return false;
    if (DeviceIdentity.approvedCached) {
      await DeviceIdentity.setApproved(false);
    }
    await CredentialStore.clearAuthSecrets();
    AppSession.offlineReady = false;
    AppSession.manterConectado = false;
    AppSession.token = null;
    try {
      await AppSession.persist();
    } catch (_) {}
    AuthDiag.log('device.revogado_erp', {
      'credenciaisOfflineApagadas': true,
      'baseLocalIntacta': true,
    });
    return true;
  }

  Future<List<EmpresaOption>> listarEmpresas() async {
    final json = await _client.getJson('/info', auth: false);
    final list = json['empresas'];
    if (list is! List) return [];
    final empresas = list.whereType<Map>().map((e) {
      final m = Map<String, dynamic>.from(e);
      return EmpresaOption(
        id: m['id'] is int ? m['id'] as int : int.parse('${m['id']}'),
        nome: '${m['nome'] ?? ''}',
      );
    }).toList();
    if (empresas.isNotEmpty) {
      await DeviceIdentity.cacheEmpresas([
        for (final e in empresas) {'id': e.id, 'nome': e.nome},
      ]);
    }
    return empresas;
  }

  Future<List<EmpresaOption>> listarEmpresasCache() async {
    final cached = await DeviceIdentity.empresasEmCache();
    return cached.map((m) {
      final id = m['id'] is int ? m['id'] as int : int.tryParse('${m['id']}') ?? 0;
      return EmpresaOption(id: id, nome: '${m['nome'] ?? ''}');
    }).where((e) => e.id > 0).toList();
  }

  Future<List<UserOption>> listarUsuarios({required int empresaId}) async {
    final json = await _client.getJson('/users?empresa_id=$empresaId', auth: false);
    final list = json['users'];
    if (list is! List) return [];
    return list.whereType<Map>().map((e) {
      final m = Map<String, dynamic>.from(e);
      return UserOption(
        id: m['id'] is int ? m['id'] as int : int.parse('${m['id']}'),
        name: '${m['name'] ?? ''}',
        empresaId: m['empresa_id'] is int
            ? m['empresa_id'] as int
            : int.tryParse('${m['empresa_id'] ?? ''}'),
        vendedorId: m['vendedor_id'] is int
            ? m['vendedor_id'] as int
            : int.tryParse('${m['vendedor_id'] ?? ''}'),
      );
    }).toList();
  }

  /// Login offline-first (padrão FV): tenta cache local antes/depois da API.
  /// Não grava senha em texto claro — só verificador (hash) + token em secure storage.
  Future<void> login({
    required String usuario,
    required String senha,
    required int empresaId,
    int? userId,
    bool forcarOffline = false,
    bool? manterConectado,
  }) async {
    final usuarioNorm = usuario.trim();
    if (manterConectado != null) {
      AppSession.manterConectado = manterConectado;
    }
    AuthDiag.log('login.inicio', {
      'forcarOffline': forcarOffline,
      'empresaIdInformada': empresaId,
      'usuarioLen': usuarioNorm.length,
      'deviceApproved': DeviceIdentity.approvedCached,
      'manterConectado': AppSession.manterConectado,
    });
    await AuthDiag.snapshot('login.antes');

    if (!DeviceIdentity.approvedCached) {
      AuthDiag.log('login.bloqueado', {'motivo': 'aparelho_nao_aprovado'});
      throw ApiException(
        'Aparelho ainda não autorizado. Conecte online para liberar.',
      );
    }

    final semRede = forcarOffline || await _aparelhoSemRede();
    AuthDiag.log('login.rede', {
      'semRede': semRede,
      'forcarOffline': forcarOffline,
    });

    if (semRede) {
      final ok = await _loginOffline(
        usuario: usuarioNorm,
        senha: senha,
        empresaId: empresaId,
      );
      if (ok) {
        AuthDiag.log('login.ok', {'modo': 'offline'});
        await AuthDiag.snapshot('login.depois_offline');
        return;
      }
      AuthDiag.log('login.falha', {
        'modo': 'offline',
        'mensagem': 'sem_sessao_offline',
      });
      throw ApiException(
        'Sem sessão offline neste aparelho. Faça login online uma vez '
        'com Manter conectado para poder entrar sem rede.',
        statusCode: null,
      );
    }

    try {
      await _loginOnline(
        usuario: usuarioNorm,
        senha: senha,
        empresaId: empresaId,
        userId: userId,
      );
      AuthDiag.log('login.ok', {'modo': 'online'});
      await AuthDiag.snapshot('login.depois_online');
    } on ApiException catch (e) {
      if (e.isDeviceBlocked) {
        await syncDeviceApprovalFromError(e);
        AuthDiag.log('login.falha', {
          'modo': 'online',
          'motivo': 'device_blocked',
        });
        rethrow;
      }
      // ERP indisponível: não invalida sessão — tenta offline.
      if (e.isOffline) {
        AuthDiag.log('login.fallback_offline', {'motivo': 'api_offline'});
        final ok = await _loginOffline(
          usuario: usuarioNorm,
          senha: senha,
          empresaId: empresaId,
        );
        if (ok) {
          AuthDiag.log('login.ok', {'modo': 'offline_fallback'});
          return;
        }
        AuthDiag.log('login.falha', {
          'modo': 'offline_fallback',
          'mensagem': 'sem_sessao_offline',
        });
      }
      rethrow;
    } catch (e) {
      AuthDiag.log('login.fallback_offline', {
        'motivo': 'excecao',
        'tipo': e.runtimeType.toString(),
      });
      final ok = await _loginOffline(
        usuario: usuarioNorm,
        senha: senha,
        empresaId: empresaId,
      );
      if (ok) {
        AuthDiag.log('login.ok', {'modo': 'offline_fallback'});
        return;
      }
      rethrow;
    }
  }

  Future<bool> _loginOffline({
    required String usuario,
    required String senha,
    required int empresaId,
  }) async {
    final cached = await CredentialStore.readCachedToken();
    if (cached == null || cached.isEmpty) {
      AuthDiag.log('loginOffline.gate', {'falhou': 'cached_token_ausente'});
      return false;
    }
    if (!await CredentialStore.verifySenha(senha)) {
      AuthDiag.log('loginOffline.gate', {'falhou': 'verificador_senha'});
      return false;
    }

    if (AppSession.empresaId != null && AppSession.empresaId != empresaId) {
      AuthDiag.log('loginOffline.gate', {
        'falhou': 'empresa_divergente',
        'empresaSessao': AppSession.empresaId,
        'empresaInformada': empresaId,
      });
      return false;
    }

    final hint = await CredentialStore.readLoginHint();
    final loginLocal = (hint ?? AppSession.loginCampo).trim().toUpperCase();
    final informado = usuario.trim().toUpperCase();
    final campo = AppSession.loginCampo.toUpperCase();
    final sessaoLogin = AppSession.usuarioLogin.toUpperCase();
    if (loginLocal.isNotEmpty &&
        informado.isNotEmpty &&
        loginLocal != informado &&
        campo != informado &&
        sessaoLogin != informado) {
      AuthDiag.log('loginOffline.gate', {
        'falhou': 'usuario_divergente',
        'hintLen': loginLocal.length,
        'informadoLen': informado.length,
        'loginCampoLen': campo.length,
        'hintEqInformado': loginLocal == informado,
        'campoEqInformado': campo == informado,
      });
      return false;
    }

    AppSession.token = cached;
    AppSession.empresaId = empresaId;
    if (informado.isNotEmpty && AppSession.loginCampo.isEmpty) {
      AppSession.loginCampo = informado;
    }
    // Mantém flag da tela (como FV atualiza rememberUser no offline).
    AppSession.offlineReady = AppSession.manterConectado;
    await AppSession.persist();
    if (AppSession.manterConectado) {
      await CredentialStore.saveCachedToken(cached);
    }
    AuthDiag.log('loginOffline.gate', {'falhou': 'nenhum', 'ok': true});
    return true;
  }

  Future<void> _loginOnline({
    required String usuario,
    required String senha,
    required int empresaId,
    int? userId,
  }) async {
    final json = await _client.postJson(
      '/auth/login',
      body: {
        'usuario': usuario.trim(),
        'user_id': ?userId,
        'senha': senha,
        'empresa_id': empresaId,
        'device_uuid': DeviceIdentity.uuid,
        'device_name': DeviceIdentity.deviceName,
        'platform': DeviceIdentity.platform,
        'app_version': AppVersion.full,
      },
      auth: false,
    );

    final token = json['token']?.toString();
    if (token == null || token.isEmpty) {
      throw ApiException('Resposta de login inválida.');
    }

    final user = json['user'];
    final userMap = user is Map<String, dynamic> ? user : <String, dynamic>{};
    final emp = userMap['empresa_id'] is int
        ? userMap['empresa_id'] as int
        : int.tryParse('${userMap['empresa_id'] ?? ''}');

    if (emp == null || emp <= 0) {
      throw ApiException('Usuário sem empresa. Login bloqueado.');
    }

    final novoUserId = userMap['id'] is int
        ? userMap['id'] as int
        : int.tryParse('${userMap['id'] ?? ''}');

    // Perfil em memória (login digitado separado do nome de exibição).
    AppSession.token = token;
    AppSession.empresaId = emp;
    AppSession.loginCampo = usuario.trim().toUpperCase();
    final nomeExibicao = '${userMap['name'] ?? usuario}'.trim().toUpperCase();
    final nomeTecnico =
        '${userMap['tecnico'] ?? userMap['name'] ?? usuario}'.trim().toUpperCase();
    AppSession.usuarioLogin =
        nomeExibicao.isEmpty ? AppSession.loginCampo : nomeExibicao;
    AppSession.tecnico =
        nomeTecnico.isEmpty ? AppSession.usuarioLogin : nomeTecnico;
    AppSession.usuario = AppSession.tecnico; // legado das telas homologadas
    AppSession.userId = novoUserId;
    AppSession.vendedorId = userMap['vendedor_id'] is int
        ? userMap['vendedor_id'] as int
        : int.tryParse('${userMap['vendedor_id'] ?? ''}');
    final empNomeApi = '${userMap['empresa_nome'] ?? ''}'.trim();
    if (empNomeApi.isNotEmpty) {
      AppSession.empresaNome = empNomeApi.toUpperCase();
    }
    AppSession.estoqueId = userMap['estoque_id'] is int
        ? userMap['estoque_id'] as int
        : int.tryParse('${userMap['estoque_id'] ?? ''}');
    final estNome = '${userMap['estoque_nome'] ?? ''}'.trim();
    AppSession.estoqueNome = estNome.isEmpty ? null : estNome.toUpperCase();
    AppSession.bloquearEstoqueNegativo =
        userMap['bloquear_estoque_negativo'] == true ||
            userMap['bloquear_estoque_negativo'] == 1;

    // 1) Perfil + token ativo (padrão FV) — independente do cache offline.
    AppSession.offlineReady = false;
    await AppSession.persist();

    // 2) Credenciais offline só com Manter conectado (equiv. rememberUser + senha/cache FV).
    final manter = AppSession.manterConectado;
    if (manter) {
      await CredentialStore.saveVerifier(senha);
      await CredentialStore.saveCachedToken(token);
      await CredentialStore.saveLoginHint(usuario);
    } else {
      await CredentialStore.clearAuthSecrets();
    }

    final perfilOk = await AppSession.verificarPerfilPersistido();
    final credOk = !manter ||
        await CredentialStore.verificarCredenciaisOfflineProntas();
    if (!perfilOk || !credOk) {
      AuthDiag.log('loginOnline.persistencia_incompleta', {
        'perfilOk': perfilOk,
        'credOk': credOk,
        'manterConectado': manter,
      });
      throw ApiException(
        'Não foi possível gravar a sessão neste aparelho. '
        'Tente novamente ou reinstale o app.',
      );
    }

    AppSession.offlineReady = manter;
    await AppSession.persist();

    AuthDiag.log('loginOnline.sessao_confirmada', {
      'empresaId': AppSession.empresaId,
      'userId': AppSession.userId,
      'loginCampoLen': AppSession.loginCampo.length,
      'manterConectado': AppSession.manterConectado,
      'offlineReady': AppSession.offlineReady,
      'perfilOk': perfilOk,
      'credOk': credOk,
    });

    // Preserva ETag/since no mesmo usuário+empresa (meta sobrevive ao logout).
    try {
      final db = AppDatabase.instance;
      final prevUser =
          int.tryParse(await db.metaGet('sync_owner_user_id') ?? '');
      final prevEmp =
          int.tryParse(await db.metaGet('sync_owner_empresa_id') ?? '');
      final mesmoContexto = novoUserId != null &&
          prevUser == novoUserId &&
          prevEmp == emp;
      if (!mesmoContexto) {
        await db.metaSet('catalog_etag', '');
        await db.metaSet('catalog_synced_at', '');
        await db.metaSet('ordens_pulled_at', '');
      }
      if (novoUserId != null) {
        await db.metaSet('sync_owner_user_id', '$novoUserId');
      }
      await db.metaSet('sync_owner_empresa_id', '$emp');
    } catch (_) {}
  }

  Future<bool> _aparelhoSemRede() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return !results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  /// Sair (padrão FV `AppState.logout`):
  /// 1) Sessão local primeiro (não depende da rede).
  /// 2) Com Manter: só encerra token ativo; perfil + cache/verificador ficam.
  /// 3) Sem Manter: limpa perfil e segredos offline.
  /// 4) API logout em background (best-effort), como o FV.
  /// Bloqueio/revogação confirmados pelo ERP: [syncDeviceApprovalFromError].
  Future<void> logout() async {
    final manter = AppSession.manterConectado;
    AuthDiag.log('logout.inicio', {
      'tinhaToken': AppSession.isLoggedIn,
      'manterConectado': manter,
      'offlineReady': AppSession.offlineReady,
    });

    // Local primeiro — Sair não pode travar em timeout de rede (padrão FV).
    if (!manter) {
      await CredentialStore.clearAuthSecrets();
    }
    await AppSession.clearSession();

    AuthDiag.log('logout.fim', {
      'credenciaisApagadas': !manter,
      'sessaoAtivaEncerrada': true,
      'preservouOffline': manter,
      'isLoggedIn': AppSession.isLoggedIn,
    });
    await AuthDiag.snapshot('logout.depois');

    // Best-effort no ERP (não bloqueia a UI; token ativo já foi limpo).
    unawaited(() async {
      try {
        await _client.postJson('/auth/logout', auth: true);
        AuthDiag.log('logout.api', {'ok': true});
      } catch (_) {
        AuthDiag.log('logout.api', {'ok': false});
      }
    }());
  }
}
