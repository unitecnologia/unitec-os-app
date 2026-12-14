import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:unitec_os_app/config/erp_url.dart';
import 'package:unitec_os_app/services/auth_service.dart';
import 'package:unitec_os_app/config/device_identity.dart';
import 'package:unitec_os_app/data/local/app_database.dart';
import 'package:unitec_os_app/diag/app_diag.dart';
import 'package:unitec_os_app/models/ordem_servico.dart';
import 'package:unitec_os_app/models/peca_os.dart';
import 'package:unitec_os_app/services/api_client.dart';
import 'package:unitec_os_app/services/os_create_vinculo.dart';
import 'package:unitec_os_app/session/app_session.dart';

/// Resultado de uma sincronização.
class SyncResult {
  const SyncResult({
    required this.ok,
    this.pulled = 0,
    this.pushed = 0,
    this.pending = 0,
    this.message,
  });

  final bool ok;
  final int pulled;
  final int pushed;
  final int pending;
  final String? message;
}


/// Pull das OS do ERP + push da fila local.
/// Online só quando a API responde — Wi-Fi/4G sozinhos não bastam.
class SyncService extends ChangeNotifier with WidgetsBindingObserver {
  SyncService._();
  static final SyncService instance = SyncService._();

  static const _intervaloVerificacao = Duration(seconds: 25);
  static const _intervaloBackground = Duration(seconds: 30);

  final _client = ApiClient();
  final _db = AppDatabase.instance;
  final _auth = AuthService();
  final _random = Random();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  Timer? _timerBackground;
  Future<SyncResult>? _inFlight;
  bool _syncing = false;
  bool _semRede = false;
  bool _verificando = false;
  ErpAlcance _estado = ErpAlcance.verificando;
  DateTime? _ultimaVerificacao;
  int _pending = 0;
  int _bloqueados = 0;
  String? _lastError;
  DateTime? _lastSyncAt;

  /// Pendências em quarentena (erro permanente do ERP): mantidas, com o motivo gravado.
  int get bloqueados => _bloqueados;
  bool get comErro => _bloqueados > 0;

  bool get syncing => _syncing;
  bool get online => _estado == ErpAlcance.online;
  bool get semRede => _semRede;
  ErpAlcance get estado => _estado;
  bool get verificando => _estado == ErpAlcance.verificando;
  bool get podeTentarErp => _estado == ErpAlcance.online && !_semRede;
  int get pending => _pending;
  String? get lastError => _lastError;
  DateTime? get lastSyncAt => _lastSyncAt;

  String get estadoLabel => switch (_estado) {
        ErpAlcance.online => 'ERP online',
        ErpAlcance.offline => _semRede ? 'Sem internet' : 'ERP offline',
        ErpAlcance.verificando => 'Verificando ERP',
      };

  void marcarErpInalcancavel() {
    _definirAlcance(temInternet: !_semRede, apiRespondeu: false);
  }

  void marcarErpAlcancavel() {
    _semRede = false;
    _definirAlcance(temInternet: true, apiRespondeu: true);
  }

  void _definirAlcance({required bool temInternet, required bool? apiRespondeu}) {
    _estado = ErpUrl.avaliar(temInternet: temInternet, apiRespondeu: apiRespondeu);
    notifyListeners();
  }

  Future<void> start() async {
    try {
      await refreshPending();
    } catch (e) {
      // Banco local indisponível agora: não impede a partida (dados permanecem intactos).
      AppDiag.erro(operacao: 'sync.start.pendentes', message: '$e', error: e);
    }
    WidgetsBinding.instance.addObserver(this);
    _sub?.cancel();
    _sub = Connectivity().onConnectivityChanged.listen(_aplicarRede);
    try {
      final now = await Connectivity().checkConnectivity();
      _aplicarRede(now, tentarSync: false);
    } catch (_) {
      _semRede = false;
    }
    unawaited(verificarErp(forcar: true));
    _agendarProximoBackground();
  }

  void _agendarProximoBackground() {
    _timerBackground?.cancel();
    final jitter = Duration(milliseconds: _random.nextInt(5000));
    _timerBackground = Timer(_intervaloBackground + jitter, () async {
      if (AppSession.isLoggedIn) {
        if (podeTentarErp) {
          await sincronizarEmBackground();
        } else if (!_semRede) {
          unawaited(verificarErp(forcar: false));
        }
      }
      _agendarProximoBackground();
    });
  }

  /// Após login: retoma o ciclo de sync em segundo plano.
  void aposLogin() {
    _agendarProximoBackground();
    if (podeTentarErp) {
      unawaited(sincronizarEmBackground());
    } else {
      unawaited(verificarErp(forcar: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(verificarErp());
      _agendarProximoBackground();
    } else if (state == AppLifecycleState.paused) {
      _timerBackground?.cancel();
      _timerBackground = null;
    }
  }

  void _aplicarRede(List<ConnectivityResult> results, {bool tentarSync = true}) {
    final semRede = !results.any((r) => r != ConnectivityResult.none);
    final voltouRede = _semRede && !semRede;
    _semRede = semRede;
    if (semRede) {
      _definirAlcance(temInternet: false, apiRespondeu: null);
      return;
    }
    notifyListeners();
    if (tentarSync && voltouRede) {
      unawaited(verificarErp(forcar: true));
    }
  }

  /// Ping leve. Não faz logout, não apaga token nem fila.
  Future<void> verificarErp({
    bool forcar = false,
    bool sincronizarSeOnline = true,
  }) async {
    if (_verificando || _syncing) return;
    if (_semRede) {
      _definirAlcance(temInternet: false, apiRespondeu: null);
      return;
    }
    final agora = DateTime.now();
    if (!forcar &&
        _ultimaVerificacao != null &&
        agora.difference(_ultimaVerificacao!) < _intervaloVerificacao) {
      return;
    }

    _ultimaVerificacao = agora;
    _verificando = true;
    _definirAlcance(temInternet: true, apiRespondeu: null);

    final ok = await _auth.ping(conferirServidor: true);
    _verificando = false;
    if (!ok) {
      AppDiag.erro(
        operacao: 'sync.ping',
        endpoint: '/ping',
        message: 'ERP não respondeu ao ping',
        campos: {'semRede': _semRede},
      );
      _definirAlcance(temInternet: !_semRede, apiRespondeu: false);
      return;
    }

    marcarErpAlcancavel();
    // Rede/túnel voltou: revalida autorização do aparelho sem apagar sessão offline.
    unawaited(_revalidarAparelhoEmBackground());
    if (sincronizarSeOnline && AppSession.isLoggedIn) {
      // Segundo plano: UI já lê SQLite; não bloqueia abertura de telas.
      unawaited(sincronizarEmBackground());
    }
  }

  Future<void> _revalidarAparelhoEmBackground() async {
    if (!AppSession.isLoggedIn && !DeviceIdentity.approvedCached) return;
    try {
      final status = await _auth.revalidarAparelho();
      if (status != null && !status.approved) {
        // Só invalida quando o ERP confirma — não por queda de rede.
        notifyListeners();
      } else if (status != null && AppSession.isLoggedIn) {
        // Aparelho ok: confirma usuário ativo, permissão e vínculo do token.
        await _auth.revalidarSessao();
        notifyListeners();
      }
    } catch (_) {}
  }

  void _diagSyncErro(String operacao, Object e, {String? endpoint}) {
    if (e is ApiException) {
      AppDiag.erro(
        operacao: operacao,
        endpoint: endpoint,
        http: e.statusCode,
        code: e.code,
        message: e.message,
        campos: {
          'pending': _pending,
          'erpEstado': _estado.name,
        },
      );
    } else {
      AppDiag.erro(
        operacao: operacao,
        endpoint: endpoint,
        message: '$e',
        error: e,
        campos: {
          'pending': _pending,
          'erpEstado': _estado.name,
        },
      );
    }
  }

  /// Pedido do usuário: uma tentativa, mesmo se o ERP estava marcado offline.
  Future<SyncResult> tentarSincronizar() async {
    if (_semRede) {
      marcarErpInalcancavel();
      AppDiag.erro(
        operacao: 'sync.tentar',
        message: 'Sem internet no aparelho',
        campos: {'pending': _pending},
      );
      await refreshPending();
      return SyncResult(
        ok: false,
        pending: _pending,
        message: 'Sem internet no aparelho. As OS continuam salvas neste celular.',
      );
    }
    if (_estado != ErpAlcance.online) {
      await verificarErp(forcar: true, sincronizarSeOnline: false);
    }
    // Nova tentativa pedida pelo usuário: devolve à fila o que estava em quarentena
    // (conflitos de versão continuam aguardando a decisão dele).
    try {
      await _db.liberarQuarentena();
    } catch (_) {}
    return sincronizar();
  }

  /// Dispara sync sem await externo; coalescido via [_inFlight].
  Future<SyncResult> sincronizarEmBackground({
    bool pullOrdens = true,
    bool pullCatalogo = true,
  }) {
    return sincronizar(pullOrdens: pullOrdens, pullCatalogo: pullCatalogo);
  }

  Future<void> refreshPending() async {
    _pending = await _db.pendingCount();
    _bloqueados = await _db.blockedCount();
    notifyListeners();
  }

  /// Espera o ciclo de sync em andamento (se houver) terminar. Usado antes de um envio
  /// direto da tela, para os dois não enviarem a mesma OS ao mesmo tempo.
  Future<void> aguardarSyncEmCurso() async {
    final atual = _inFlight;
    if (atual == null) return;
    try {
      await atual;
    } catch (_) {}
  }

  /// Sync coalescido (padrão FV): chamadas simultâneas compartilham o mesmo Future.
  /// Ordem: pendências (create→update→mídias→faturar) → OS → catálogo.
  /// [forcePull] false = só envia fila (compatível com midias/criar OS).
  Future<SyncResult> sincronizar({
    bool forcePull = true,
    bool? pullOrdens,
    bool? pullCatalogo,
  }) async {
    if (_inFlight != null) return _inFlight!;
    _inFlight = _sincronizarInternal(
      pullOrdens: pullOrdens ?? forcePull,
      pullCatalogo: pullCatalogo ?? forcePull,
    );
    try {
      return await _inFlight!;
    } finally {
      _inFlight = null;
    }
  }

  Future<SyncResult> _sincronizarInternal({
    required bool pullOrdens,
    required bool pullCatalogo,
  }) async {
    if (!AppSession.isLoggedIn) {
      return const SyncResult(ok: false, message: 'Faça login para sincronizar.');
    }
    if (!podeTentarErp) {
      await refreshPending();
      return SyncResult(
        ok: false,
        pending: _pending,
        message: 'Sem conexão com o ERP.',
      );
    }

    _syncing = true;
    _lastError = null;
    notifyListeners();

    var pulled = 0;
    var pushed = 0;
    var catalogoOk = true;

    try {
      // 1) Envio das pendências — ordem preservada (create → update → mídias → fatura).
      pushed = await _pushQueue();
      await refreshPending();
      notifyListeners();

      // 2) Pull de OS (lista Minhas OS atualiza sem esperar o catálogo).
      if (pullOrdens && !await _temCriacaoPendente()) {
        pulled = await _pullOrdens();
        await refreshPending();
        notifyListeners();
      }

      // 3) Catálogo em fase separada (não atrasa a lista de OS).
      if (pullCatalogo) {
        catalogoOk = await _pullCatalogo();
      }

      await refreshPending();
      _lastSyncAt = DateTime.now();
      _syncing = false;
      marcarErpAlcancavel();
      final base = _pending > 0
          ? (_bloqueados > 0
              ? 'Parcial: $_pending pendente(s), $_bloqueados com erro.'
              : 'Parcial: $_pending pendente(s).')
          : 'Sincronizado.';
      return SyncResult(
        ok: true,
        pulled: pulled,
        pushed: pushed,
        pending: _pending,
        message: !pullCatalogo
            ? base
            : (catalogoOk
                ? '$base Catálogo atualizado.'
                : '$base Catálogo não baixou — tente sync de novo.'),
      );
    } on ApiException catch (e) {
      if (e.isOffline) marcarErpInalcancavel();
      _diagSyncErro('sync.geral', e);
      _lastError = e.message;
      await refreshPending();
      _syncing = false;
      notifyListeners();
      return SyncResult(
        ok: false,
        pulled: pulled,
        pushed: pushed,
        pending: _pending,
        message: e.message,
      );
    } catch (e) {
      _diagSyncErro('sync.geral', e);
      _lastError = '$e';
      await refreshPending();
      _syncing = false;
      notifyListeners();
      return SyncResult(
        ok: false,
        pulled: pulled,
        pushed: pushed,
        pending: _pending,
        message: 'Falha na sincronização.',
      );
    }
  }

  Future<int> _pullOrdens() async {
    final since = await _db.metaGet('ordens_pulled_at');
    var page = 1;
    var n = 0;
    String? pulledAt;
    String? cursor;
    var completo = false;
    const limit = 200;

    // Leitura por cursor (updated_at + id): sem teto de páginas, sem pular nem repetir.
    // `pulled_at` é o da PRIMEIRA página (anterior à consulta): o que mudar durante a
    // leitura entra na próxima. Só avança quando a leitura termina inteira.
    for (var i = 0; i < 1000; i++) {
      final qs = StringBuffer('/ordens?sync=1&limit=$limit&page=$page');
      if (since != null && since.isNotEmpty) {
        qs.write('&since=${Uri.encodeQueryComponent(since)}');
      }
      if (cursor != null) {
        qs.write('&cursor=${Uri.encodeQueryComponent(cursor)}');
      }
      final json = await _client.getJson(qs.toString(), timeout: const Duration(seconds: 60));
      final data = json['data'];
      if (data is! List) break;
      for (final item in data) {
        if (item is! Map) continue;
        final bruto = Map<String, dynamic>.from(item);
        final os = OrdemServico.fromJson(bruto);
        await _db.upsertFromServer(os, versao: AppDatabase.versaoDoJson(bruto));
        n++;
      }
      final meta = json['meta'];
      if (meta is! Map) {
        completo = true;
        break;
      }
      final pa = '${meta['pulled_at'] ?? ''}'.trim();
      if (pulledAt == null && pa.isNotEmpty) pulledAt = pa;
      if (meta['has_more'] != true) {
        completo = true;
        break;
      }
      final proximo = '${meta['next_cursor'] ?? ''}'.trim();
      if (proximo.isNotEmpty) {
        cursor = proximo;
      } else {
        page++; // ERP sem cursor: paginação antiga por página.
      }
    }

    if (completo) {
      await _db.metaSet(
        'ordens_pulled_at',
        pulledAt ?? DateTime.now().toUtc().subtract(const Duration(seconds: 2)).toIso8601String(),
      );
      await _reconciliarExcluidas(forcar: since == null || since.isEmpty);
    }
    return n;
  }

  /// OS excluídas ou reatribuídas no ERP saem do aparelho (exceto as com pendência local).
  Future<void> _reconciliarExcluidas({required bool forcar}) async {
    try {
      final ultimo = DateTime.tryParse(await _db.metaGet('ordens_ids_at') ?? '');
      if (!forcar &&
          ultimo != null &&
          DateTime.now().difference(ultimo) < const Duration(minutes: 10)) {
        return;
      }
      final json = await _client.getJson(
        '/ordens/ids',
        timeout: const Duration(seconds: 30),
      );
      await _db.metaSet('ordens_ids_at', DateTime.now().toIso8601String());
      if (json['scope_ok'] != true) return;
      final data = json['data'];
      if (data is! List) return;
      final ids = <int>{};
      for (final v in data) {
        final id = v is int ? v : int.tryParse('$v');
        if (id != null) ids.add(id);
      }
      final removidas = await _db.removerOrdensForaDoEscopo(ids);
      if (removidas > 0) {
        AppDiag.info(
          'sync.ordens.excluidas',
          message: 'OS excluídas/reatribuídas removidas do aparelho',
          campos: {'removidas': removidas},
        );
      }
    } on ApiException catch (e) {
      if ((e.statusCode == 401 && e.code != ApiException.codeRespostaNaoErp) || e.isSessaoRecusada) rethrow;
      // ERP sem este recurso ou indisponível: tenta de novo mais tarde.
      try {
        await _db.metaSet('ordens_ids_at', DateTime.now().toIso8601String());
      } catch (_) {}
    } catch (_) {}
  }

  bool _catalogoPulling = false;

  /// Retorna true se o catálogo está ok localmente (baixado ou 304).
  Future<bool> _pullCatalogo() async {
    if (!podeTentarErp || _catalogoPulling) {
      return await _db.catalogoSincronizado();
    }
    _catalogoPulling = true;
    try {
      final since = await _db.metaGet('catalog_synced_at');
      final etag = await _db.metaGet('catalog_etag');
      final headers = <String, String>{};
      if (etag != null && etag.isNotEmpty) {
        headers['If-None-Match'] = '"$etag"';
      }

      // Leitura paginada por id: nada fica de fora por teto de linhas. Só grava depois de
      // baixar TODAS as páginas (falha no meio não deixa catálogo pela metade).
      const fim = 2147483647;
      const porPagina = 1000;
      final clientes = <Map<String, dynamic>>[];
      final produtos = <Map<String, dynamic>>[];
      final gruposSet = <String>{};
      var clientesApos = 0;
      var produtosApos = 0;
      var full = since == null;
      var pulledAt = '';
      String? newEtag;
      bool? bloqueioEstoqueNegativo;
      bool? alterarPrecoPeca;

      for (var pagina = 0;; pagina++) {
        final qs = StringBuffer('/sync/pull?limit=$porPagina');
        if (since != null && since.isNotEmpty) {
          qs.write('&since=${Uri.encodeQueryComponent(since)}');
        }
        if (clientesApos > 0) qs.write('&clientes_apos=$clientesApos');
        if (produtosApos > 0) qs.write('&produtos_apos=$produtosApos');

        final res = await _client.getRaw(
          qs.toString(),
          timeout: const Duration(seconds: 90),
          headers: pagina == 0 ? headers : const <String, String>{},
        );

        if (res.isNotModified) {
          if (res.etag != null && res.etag!.isNotEmpty) {
            await _db.metaSet('catalog_etag', res.etag!);
          }
          return true;
        }

        final json = res.body;
        final data = json['data'];
        if (data is! Map) return false;
        final map = Map<String, dynamic>.from(data);
        if (map['clientes'] is List) {
          clientes.addAll(
            (map['clientes'] as List)
                .whereType<Map<String, dynamic>>(),
          );
        }
        if (map['produtos'] is List) {
          produtos.addAll(
            (map['produtos'] as List)
                .whereType<Map<String, dynamic>>(),
          );
        }
        if (map['grupos'] is List) {
          for (final g in map['grupos'] as List) {
            final nome = '$g'.trim();
            if (nome.isNotEmpty) gruposSet.add(nome);
          }
        }

        if (pagina == 0) {
          full = json['full'] == true || map['full'] == true || since == null;
          pulledAt = '${json['pulled_at'] ?? ''}'.trim();
          newEtag = res.etag;
          final config = map['config'];
          if (config is Map && config['bloquear_estoque_negativo'] is bool) {
            bloqueioEstoqueNegativo = config['bloquear_estoque_negativo'] as bool;
          }
          if (config is Map && config['alterar_preco_peca'] is bool) {
            alterarPrecoPeca = config['alterar_preco_peca'] as bool;
          }
        }

        final paging = map['paging'];
        if (paging is! Map) break; // ERP sem paginação: veio tudo de uma vez.
        final c = paging['clientes'];
        final p = paging['produtos'];
        final maisClientes = c is Map && c['has_more'] == true;
        final maisProdutos = p is Map && p['has_more'] == true;
        if (!maisClientes && !maisProdutos) break;
        clientesApos = maisClientes ? (int.tryParse('${c['next_after']}') ?? fim) : fim;
        produtosApos = maisProdutos ? (int.tryParse('${p['next_after']}') ?? fim) : fim;
        if (pagina >= 300) return false;
      }
      final grupos = gruposSet.toList();

      if (full || !(await _db.catalogoSincronizado())) {
        await _db.replaceCatalogo(
          clientes: clientes,
          produtos: produtos,
          grupos: grupos,
          pulledAt: pulledAt.isEmpty ? null : pulledAt,
          etag: newEtag,
        );
      } else {
        await _db.upsertCatalogo(
          clientes: clientes,
          produtos: produtos,
          grupos: grupos,
          replaceGrupos: grupos.isNotEmpty,
          pulledAt: pulledAt.isEmpty ? null : pulledAt,
          etag: newEtag,
        );
      }
      // Configuração do ERP que muda sem relogin (bloqueio de estoque negativo).
      if (bloqueioEstoqueNegativo != null) {
        await AppSession.atualizarBloqueioEstoqueNegativo(bloqueioEstoqueNegativo);
      }
      if (alterarPrecoPeca != null) {
        await AppSession.atualizarAlterarPrecoPeca(alterarPrecoPeca);
      }
      return true;
    } on ApiException catch (e) {
      if (e.isOffline) marcarErpInalcancavel();
      _diagSyncErro('sync.catalogo', e, endpoint: '/sync/pull');
      _lastError = e.message;
      return false;
    } catch (e) {
      _diagSyncErro('sync.catalogo', e, endpoint: '/sync/pull');
      _lastError = '$e';
      return false;
    } finally {
      _catalogoPulling = false;
    }
  }

  Future<int> _pushQueue() async {
    var done = 0;
    done += await _enviarCriacoes();
    if (!podeTentarErp) return done;
    done += await _enviarAtendimentos();
    if (!podeTentarErp) return done;
    done += await _enviarMidias();
    if (!podeTentarErp) return done;
    done += await _enviarFaturamentos();
    return done;
  }

  Future<bool> _temCriacaoPendente() async {
    final rows = await (await _db.db).query(
      'sync_queue',
      columns: ['id'],
      where: "tipo = 'create' AND blocked = 0",
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Lê o JSON de um item da fila; null se estiver corrompido.
  Map<String, dynamic>? _lerPayload(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  /// Decide o que fazer com a falha de UM item da fila.
  /// `true` = segue para os próximos itens; `false` = interrompe o laço (ERP/rede fora).
  /// Erro permanente do item → quarentena (mantém o dado, guarda o motivo, não trava os demais).
  Future<bool> _tratarFalhaItem(
    Map<String, dynamic> item,
    ApiException e, {
    required String operacao,
    String? endpoint,
  }) async {
    if ((e.statusCode == 401 && e.code != ApiException.codeRespostaNaoErp) || e.isSessaoRecusada) throw e;
    final id = item['id'] as int;
    _diagSyncErro(operacao, e, endpoint: endpoint);
    _lastError = e.message;
    if (e.isOffline) {
      marcarErpInalcancavel();
      return false;
    }
    if (e.isTransitorio) {
      await _db.registrarFalhaFila(id, e.message, code: e.code);
      return false;
    }
    if (e.isOsBloqueioTemporario) {
      // Trava fiscal passageira: dado intacto, tenta de novo no próximo ciclo.
      await _db.registrarFalhaFila(id, e.message, code: e.code);
      return true;
    }
    final tentativas = ((item['attempts'] as int?) ?? 0) + 1;
    if ((e.statusCode ?? 0) >= 500 && tentativas < 3) {
      await _db.registrarFalhaFila(id, e.message, code: e.code);
      return true;
    }
    await _db.quarentenar(
      id,
      e.message,
      code: e.isConflitoOs ? 'os_conflito' : (e.code ?? 'http_${e.statusCode}'),
    );
    return true;
  }

  /// Cria no ERP e só tira da fila depois de gravar `server_id` na mesma linha local.
  Future<int> _enviarCriacoes() async {
    final queue = await _db.pendingQueue();
    var done = 0;

    for (final item in queue) {
      if ('${item['tipo']}' != 'create') continue;
      final id = item['id'] as int;
      final localUuid = '${item['local_uuid']}';
      final payload = _lerPayload('${item['payload_json']}');
      if (payload == null) {
        await _db.quarentenar(id, 'Registro local ilegível.', code: 'payload_invalido');
        continue;
      }

      try {
        final gravou = await _enviarCreate(localUuid, payload);
        if (!gravou) continue;
        final local = await _db.getByKey('l:$localUuid');
        if (local?.id == null) continue;
        await _db.removeQueueItem(id);
        // Número oficial já gravado em vincularServidor; tira "Não enviada"/pendência.
        await _db.reconciliarPendingSync(localUuid);
        done++;
      } on ApiException catch (e) {
        if (!await _tratarFalhaItem(item, e, operacao: 'sync.os.create', endpoint: '/ordens')) {
          break;
        }
      }
    }
    return done;
  }

  Future<bool> _criarAindaNaFila(String localUuid) async {
    final rows = await (await _db.db).query(
      'sync_queue',
      columns: ['id'],
      where: "tipo = 'create' AND local_uuid = ?",
      whereArgs: [localUuid],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<int> _enviarAtendimentos() async {
    final queue = await _db.pendingQueue();
    var done = 0;

    for (final lido in queue) {
      final id = lido['id'] as int;
      if ('${lido['tipo']}' != 'update') continue;
      // Relê o item: o técnico pode ter salvado de novo depois que a fila foi lida.
      final item = await _db.itemDaFila(id);
      if (item == null || (item['blocked'] as int? ?? 0) == 1) continue;
      final localUuid = '${item['local_uuid']}';
      final payloadJson = '${item['payload_json']}';
      final map = _lerPayload(payloadJson);
      if (map == null) {
        await _db.quarentenar(id, 'Registro local ilegível.', code: 'payload_invalido');
        continue;
      }

      try {
        if (await _criarAindaNaFila(localUuid)) continue;

        final finalizar = map['finalizar'] == true;
        final temMidia = await _temMidiaPendente(localUuid);
        if (finalizar && temMidia) {
          // Envia dados do atendimento SEM finalizar e SEM status "Em faturamento".
          final enviou = await _enviarUpdate(
            localUuid,
            map,
            incluirFinalizar: false,
            itemId: id,
            payloadJson: payloadJson,
          );
          if (!enviou) continue;
          // Só troca o payload se não houve edição nova durante o envio.
          await (await _db.db).update(
            'sync_queue',
            {
              'payload_json': jsonEncode({
                'id': map['id'],
                'finalizar': true,
              }),
            },
            where: 'id = ? AND payload_json = ?',
            whereArgs: [id, payloadJson],
          );
          done++;
          continue;
        }
        if (finalizar) continue;

        final enviou = await _enviarUpdate(
          localUuid,
          map,
          incluirFinalizar: false,
          itemId: id,
          payloadJson: payloadJson,
        );
        if (!enviou) continue;
        // Se o técnico editou durante o envio, o item novo permanece na fila.
        await _db.removerItemSeIgual(id, payloadJson);
        await _db.reconciliarPendingSync(localUuid);
        done++;
      } on ApiException catch (e) {
        if (e.isOsBloqueada) {
          // Bloqueio definitivo: já reconciliado em _enviarUpdate — segue a fila.
          _lastError = e.message;
          continue;
        }
        if (!await _tratarFalhaItem(item, e, operacao: 'sync.os.update', endpoint: '/ordens/{id}')) {
          break;
        }
      }
    }
    return done;
  }

  Future<int> _enviarMidias() async {
    final queue = await _db.pendingQueue();
    var done = 0;

    for (final item in queue) {
      final tipo = '${item['tipo']}';
      if (tipo != 'foto' && tipo != 'assinatura') continue;
      final id = item['id'] as int;
      final localUuid = '${item['local_uuid']}';
      final map = _lerPayload('${item['payload_json']}');
      if (map == null) {
        await _db.quarentenar(id, 'Registro local ilegível.', code: 'payload_invalido');
        continue;
      }

      try {
        if (await _criarAindaNaFila(localUuid)) continue;
        final enviou = await _enviarMidia(localUuid, tipo, map);
        if (!enviou) continue;
        await _db.removeQueueItem(id);
        await _db.reconciliarPendingSync(localUuid);
        done++;
      } on ApiException catch (e) {
        if (e.isOsBloqueada) {
          // Bloqueio fiscal definitivo (OS faturada/cancelada): a mídia não tem mais destino.
          await _db.removeQueueItem(id);
          await _db.reconciliarPendingSync(localUuid);
          _lastError = e.message;
          continue;
        }
        if (!await _tratarFalhaItem(
          item,
          e,
          operacao: tipo == 'assinatura' ? 'sync.midia.assinatura' : 'sync.midia.foto',
          endpoint: tipo == 'assinatura' ? '/ordens/{id}/assinatura' : '/ordens/{id}/fotos',
        )) {
          break;
        }
      }
    }
    return done;
  }

  Future<int> _enviarFaturamentos() async {
    final queue = await _db.pendingQueue();
    var done = 0;

    for (final lido in queue) {
      if ('${lido['tipo']}' != 'update') continue;
      final id = lido['id'] as int;
      final item = await _db.itemDaFila(id);
      if (item == null || (item['blocked'] as int? ?? 0) == 1) continue;
      final localUuid = '${item['local_uuid']}';
      final payloadJson = '${item['payload_json']}';
      final map = _lerPayload(payloadJson);
      if (map == null) {
        await _db.quarentenar(id, 'Registro local ilegível.', code: 'payload_invalido');
        continue;
      }
      if (map['finalizar'] != true) continue;
      if (await _criarAindaNaFila(localUuid)) continue;
      if (await _temMidiaPendente(localUuid)) continue;

      try {
        final enviou = await _enviarUpdate(
          localUuid,
          map,
          incluirFinalizar: true,
          itemId: id,
          payloadJson: payloadJson,
        );
        if (!enviou) continue;
        await _db.removerItemSeIgual(id, payloadJson);
        await _db.reconciliarPendingSync(localUuid);
        done++;
      } on ApiException catch (e) {
        if (e.isOsBloqueada) {
          _lastError = e.message;
          continue;
        }
        if (!await _tratarFalhaItem(item, e, operacao: 'sync.os.faturar', endpoint: '/ordens/{id}')) {
          break;
        }
      }
    }
    return done;
  }

  Future<bool> _temMidiaPendente(String localUuid) async {
    final rows = await (await _db.db).query(
      'sync_queue',
      where: "local_uuid = ? AND tipo IN ('foto', 'assinatura')",
      whereArgs: [localUuid],
    );
    return rows.isNotEmpty;
  }

  String _numeroEndereco(Map<String, dynamic> map) {
    final rua = '${map['numero'] ?? ''}'.trim();
    if (rua.startsWith('OFF-')) return '';
    return rua;
  }

  /// Devolve true só depois que `server_id` e `numero_os` estão na linha do [localUuid].
  /// Não gera outro UUID. `200` e `201` são sucesso.
  Future<bool> _enviarCreate(String localUuid, Map<String, dynamic> map) async {
    if (localUuid.isEmpty) return false;

    final jaVinculada = await _db.getByKey('l:$localUuid');
    if (jaVinculada?.id != null) return true;

    await DeviceIdentity.ensureReady();
    final deviceUuid = '${map['device_uuid'] ?? ''}'.trim();
    final json = await _client.postJson(
      '/ordens',
      body: OsCreateVinculo.corpo(
        localUuid: localUuid,
        deviceUuid: deviceUuid.isNotEmpty ? deviceUuid : DeviceIdentity.uuid,
        campos: {
          if (map['cliente_id'] != null) 'cliente_id': map['cliente_id'],
          'cliente': '${map['cliente'] ?? ''}'.trim(),
          'nome_fantasia': '${map['nome_fantasia'] ?? ''}'.trim(),
          'telefone': '${map['telefone'] ?? ''}'.trim(),
          'email': '${map['email'] ?? ''}'.trim(),
          'cpf_cnpj': '${map['cpf_cnpj'] ?? ''}'.trim(),
          'cep': '${map['cep'] ?? ''}'.trim(),
          'endereco': '${map['endereco'] ?? ''}'.trim(),
          'numero': _numeroEndereco(map),
          'bairro': '${map['bairro'] ?? ''}'.trim(),
          'cidade': '${map['cidade'] ?? ''}'.trim(),
          'uf': '${map['uf'] ?? ''}'.trim(),
          'equipamento': '${map['equipamento'] ?? ''}'.trim(),
          'modelo': '${map['modelo'] ?? ''}'.trim(),
          'ano': '${map['ano'] ?? ''}'.trim(),
          'numero_serie': '${map['numero_serie'] ?? ''}'.trim(),
          'placa': '${map['placa'] ?? ''}'.trim(),
          if (map['km'] != null) 'km': map['km'],
          'cor': '${map['cor'] ?? ''}'.trim(),
          'chassi': '${map['chassi'] ?? ''}'.trim(),
          'descricao2': '${map['descricao2'] ?? ''}'.trim(),
          'problema': '${map['problema'] ?? ''}'.trim(),
          if ('${map['data_criacao'] ?? ''}'.trim().isNotEmpty)
            'data_criacao': '${map['data_criacao']}'.trim(),
        },
      ),
      auth: true,
    );
    final vinculo = OsCreateVinculo.lerResposta(json);
    if (vinculo == null) return false;

    final data = json['data'];
    final fallback = data is Map
        ? OrdemServico.fromJson(Map<String, dynamic>.from(data)).copyWith(
            localUuid: localUuid,
            id: vinculo.serverId,
            numero: vinculo.numeroOficial,
          )
        : null;
    await _db.vincularServidor(
      localUuid: localUuid,
      serverId: vinculo.serverId,
      numeroOficial: vinculo.numeroOficial,
      fallback: fallback,
      versao: AppDatabase.versaoDoJson(data),
    );
    final gravada = await _db.getByKey('l:$localUuid');
    return gravada?.id == vinculo.serverId && gravada?.localUuid == localUuid;
  }

  Future<bool> _enviarUpdate(
    String localUuid,
    Map<String, dynamic> map, {
    required bool incluirFinalizar,
    int? itemId,
    String? payloadJson,
  }) async {
    if (await _criarAindaNaFila(localUuid)) return false;
    final local = await _db.getByKey('l:$localUuid');
    final serverId = local?.id;
    if (serverId == null) return false;
    // Versão da OS na última leitura: o ERP recusa (409) se ela mudou por lá desde então.
    final base = await _db.versaoDe(serverId);

    final statusEnvio = _statusOperacionalParaEnvio(map['status']);
    final body = <String, dynamic>{
      if (statusEnvio != null) 'status': statusEnvio,
      if (map['hora_inicio'] != null) 'hora_inicio': map['hora_inicio'],
      if (map['servico_realizado'] != null) 'servico_realizado': map['servico_realizado'],
      if (map['observacoes'] != null) 'observacoes': map['observacoes'],
      if (map['equipamento'] != null) 'equipamento': map['equipamento'],
      if (map['modelo'] != null) 'modelo': map['modelo'],
      if (map['ano'] != null) 'ano': map['ano'],
      if (map['numero_serie'] != null) 'numero_serie': map['numero_serie'],
      if (map['placa'] != null) 'placa': map['placa'],
      if (map.containsKey('km')) 'km': map['km'],
      if (map['cor'] != null) 'cor': map['cor'],
      if (map['chassi'] != null) 'chassi': map['chassi'],
      if (map['descricao2'] != null) 'descricao2': map['descricao2'],
      if (map['problema'] != null) 'problema': map['problema'],
      if (map['pecas'] != null) 'pecas': map['pecas'],
      if (map['servicos'] != null) 'servicos': map['servicos'],
      if (map['iniciar_atendimento'] == true) 'iniciar_atendimento': true,
      if (incluirFinalizar && map['finalizar'] == true) 'finalizar': true,
      'base_updated_at': ?base,
    };

    try {
      final json = await _client.putJson('/ordens/$serverId', body: body);
      final data = json['data'];
      final versao = AppDatabase.versaoDoJson(data);
      if (data is Map && (incluirFinalizar || map['finalizar'] != true)) {
        // Edição nova durante o envio? Então a linha local (mais recente) não é trocada
        // pela resposta do ERP; só a versão base avança.
        var aindaIgual = true;
        if (itemId != null && payloadJson != null) {
          final atual = await _db.itemDaFila(itemId);
          aindaIgual = atual != null && '${atual['payload_json']}' == payloadJson;
        }
        if (aindaIgual) {
          final serverOs = OrdemServico.fromJson(Map<String, dynamic>.from(data));
          await _db.markSynced(localUuid, serverOs, versao: versao);
        } else {
          await _db.salvarVersao(serverId, versao);
        }
      } else {
        await _db.salvarVersao(serverId, versao);
      }
      return true;
    } on ApiException catch (e) {
      if (e.isConflitoOs &&
          await _conflitoJaAplicado(localUuid, serverId, map, itemId, payloadJson)) {
        return true;
      }
      if (e.isOsBloqueada) {
        await _reconciliarOsBloqueada(localUuid, serverId);
      }
      rethrow;
    }
  }

  /// Envio anterior que o ERP gravou mas cuja resposta se perdeu: a OS "mudou" por causa
  /// do próprio aparelho. Se peças/serviços no ERP já são os da fila, não é conflito.
  Future<bool> _conflitoJaAplicado(
    String localUuid,
    int serverId,
    Map<String, dynamic> map,
    int? itemId,
    String? payloadJson,
  ) async {
    try {
      final json = await _client.getJson('/ordens/$serverId');
      final data = json['data'];
      if (data is! Map) return false;
      final doErp = Map<String, dynamic>.from(data);
      for (final campo in const ['pecas', 'servicos']) {
        final enviados = map[campo];
        if (enviados is! List) continue;
        final noErp = doErp[campo];
        if (noErp is! List) return false;
        if (!_mesmosItens(enviados, noErp)) return false;
      }
      final versao = AppDatabase.versaoDoJson(doErp);
      var aindaIgual = true;
      if (itemId != null && payloadJson != null) {
        final atual = await _db.itemDaFila(itemId);
        aindaIgual = atual != null && '${atual['payload_json']}' == payloadJson;
      }
      if (aindaIgual) {
        await _db.markSynced(localUuid, OrdemServico.fromJson(doErp), versao: versao);
      } else {
        await _db.salvarVersao(serverId, versao);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _mesmosItens(List a, List b) {
    List<String> chaves(List itens) {
      final out = itens.map((raw) {
        final p = PecaOs.fromJson(raw);
        final ref = p.produtoId != null ? 'p${p.produtoId}' : 'd${p.descricao.toUpperCase()}';
        return '$ref|${p.qtd.toStringAsFixed(3)}|${p.desconto.toStringAsFixed(2)}';
      }).toList()
        ..sort();
      return out;
    }

    final ca = chaves(a);
    final cb = chaves(b);
    if (ca.length != cb.length) return false;
    for (var i = 0; i < ca.length; i++) {
      if (ca[i] != cb[i]) return false;
    }
    return true;
  }

  /// Só envia labels operacionais. "Em faturamento"/fechamento exigem fluxo oficial.
  String? _statusOperacionalParaEnvio(dynamic raw) {
    final status = '$raw'.trim();
    if (status == 'Pendente' || status == 'Em andamento') return status;
    return null;
  }

  /// OS faturada / trava fiscal: alinha cache local com o ERP e tira da fila.
  Future<void> _reconciliarOsBloqueada(String localUuid, int serverId) async {
    try {
      final json = await _client.getJson('/ordens/$serverId');
      final data = json['data'];
      if (data is Map) {
        final serverOs = OrdemServico.fromJson(Map<String, dynamic>.from(data));
        await _db.markSynced(localUuid, serverOs, versao: AppDatabase.versaoDoJson(data));
      }
    } catch (_) {
      // Mantém fila se o GET também falhar.
      return;
    }
    final database = await _db.db;
    await database.delete(
      'sync_queue',
      where: 'local_uuid = ? AND tipo = ?',
      whereArgs: [localUuid, 'update'],
    );
    await refreshPending();
  }

  /// Encaminha para faturamento na ordem: update → mídias → finalizar.
  /// Usado no caminho online para não adiantar `finalizar` às fotos/assinatura.
  Future<OrdemServico?> encaminharParaFaturamento(String localUuid) async {
    if (localUuid.isEmpty) return null;
    if (!podeTentarErp) {
      await refreshPending();
      return _db.getByKey('l:$localUuid');
    }
    await sincronizar(forcePull: false);
    return _db.getByKey('l:$localUuid');
  }

  /// Envia a mídia. `false` = ainda sem server_id, item permanece na fila.
  Future<bool> _enviarMidia(
    String localUuid,
    String tipo,
    Map<String, dynamic> map,
  ) async {
    if (await _criarAindaNaFila(localUuid)) return false;
    final local = await _db.getByKey('l:$localUuid');
    final serverId = local?.id;
    if (serverId == null) return false;

    final path = '${map['path'] ?? ''}';
    if (path.isEmpty) return true;
    final arquivo = File(path);
    final marcador = File('$path.ok');
    if (await marcador.exists()) return true;
    if (!await arquivo.exists()) {
      // Não some em silêncio: fica em quarentena com o motivo para o técnico decidir.
      throw ApiException(
        tipo == 'assinatura'
            ? 'O arquivo da assinatura não está mais neste aparelho.'
            : 'O arquivo da foto não está mais neste aparelho.',
        statusCode: 410,
        code: 'arquivo_ausente',
      );
    }

    final bytes = await arquivo.readAsBytes();
    final nome = arquivo.uri.pathSegments.isNotEmpty
        ? arquivo.uri.pathSegments.last
        : (tipo == 'assinatura' ? 'assinatura.png' : 'foto.jpg');
    try {
      await _client.postMultipart(
        tipo == 'assinatura' ? '/ordens/$serverId/assinatura' : '/ordens/$serverId/fotos',
        fieldName: tipo == 'assinatura' ? 'assinatura' : 'foto',
        bytes: bytes,
        filename: nome,
        contentType: tipo == 'assinatura' ? 'image/png' : 'image/jpeg',
      );
    } on ApiException catch (e) {
      if (e.isOsBloqueada) {
        await _reconciliarOsBloqueada(localUuid, serverId);
      }
      rethrow;
    }
    // Marcador é só reforço (o ERP já ignora foto repetida): falha ao gravá-lo não
    // pode transformar um envio bem-sucedido em erro.
    try {
      await marcador.writeAsString(DateTime.now().toIso8601String(), flush: true);
    } catch (_) {}
    return true;
  }

  // ── Resolução manual de pendências com erro (conflito, recusa do ERP) ─────────────

  /// Descarta o que ficou preso na OS: edição → volta a versão do ERP; mídia → some da fila.
  Future<void> descartarPendenciaDaOs(String localUuid) async {
    final erro = await _db.erroDaOs(localUuid);
    if (erro == null) return;
    if (erro.tipo == 'update') {
      await resolverConflito(localUuid, manterMinhas: false);
    } else {
      await _db.removeQueueItem(erro.id);
      await _db.reconciliarPendingSync(localUuid);
      await refreshPending();
    }
  }

  /// Nova tentativa do que está em quarentena nesta OS.
  Future<void> tentarNovamenteOs(String localUuid) async {
    await _db.liberarQuarentena(localUuid: localUuid, incluirConflitos: false);
    await refreshPending();
    if (podeTentarErp) unawaited(sincronizar(forcePull: false));
  }

  /// Conflito: a OS mudou no ERP depois da última leitura.
  /// [manterMinhas] = true reenvia as alterações do aparelho sobre a versão atual do ERP;
  /// false descarta as do aparelho e fica com a do ERP.
  Future<void> resolverConflito(String localUuid, {required bool manterMinhas}) async {
    final local = await _db.getByKey('l:$localUuid');
    final serverId = local?.id;
    if (serverId == null) return;
    try {
      final json = await _client.getJson('/ordens/$serverId');
      final data = json['data'];
      if (data is! Map) {
        throw ApiException('Resposta inválida do ERP ao consultar a OS.');
      }
      final versao = AppDatabase.versaoDoJson(data);
      if (manterMinhas) {
        await _db.salvarVersao(serverId, versao);
        await _db.liberarQuarentena(localUuid: localUuid, incluirConflitos: true);
      } else {
        await _db.descartarUpdatesDaOs(localUuid);
        await _db.markSynced(
          localUuid,
          OrdemServico.fromJson(Map<String, dynamic>.from(data)),
          versao: versao,
        );
        await _db.reconciliarPendingSync(localUuid);
      }
    } on ApiException catch (e) {
      // OS apagada/reatribuída no ERP: não há versão para trazer; só solta a edição local.
      if (!manterMinhas && e.statusCode == 404) {
        await _db.descartarUpdatesDaOs(localUuid);
        await _db.reconciliarPendingSync(localUuid);
      } else {
        rethrow;
      }
    }
    await refreshPending();
    if (manterMinhas && podeTentarErp) unawaited(sincronizar(forcePull: false));
  }
}
