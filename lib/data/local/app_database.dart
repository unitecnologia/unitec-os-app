import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:unitec_os_app/diag/app_diag.dart';
import 'package:unitec_os_app/models/cliente_resumo.dart';
import 'package:unitec_os_app/models/ordem_servico.dart';
import 'package:unitec_os_app/models/peca_os.dart';
import 'package:unitec_os_app/models/produto_resumo.dart';
import 'package:uuid/uuid.dart';

class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();

  final _uuid = const Uuid();

  // ── Isolamento por servidor + empresa + usuário ────────────────────────────
  // Cada escopo tem o PRÓPRIO arquivo SQLite (OS, fila de sincronização, catálogo
  // e meta). Assim nada de um usuário/empresa/servidor aparece, é sincronizado ou
  // enviado com o token de outro, e OS pendentes continuam guardadas no arquivo do
  // seu dono até ele entrar de novo.
  static const _nomeLegado = 'unitec_os.db';
  static const _nomeSemEscopo = 'unitec_os_anon.db';
  static const _servidorDesconhecido = 'srv0';

  final _abertos = <String, Database>{};
  final _abrindo = <String, Future<Database>>{};
  String? _escopoKey;
  bool _legadoReivindicado = false;
  String _tagPasta = 'sc_anon';

  /// Escopo ativo (`servidor|empresa|usuário`) ou null sem usuário identificado.
  String? get escopoAtual => _escopoKey;

  /// Tag curta para separar caches em disco por escopo.
  String get escopoTag => _tagPasta;

  /// True quando este escopo herdou o arquivo anterior à separação por escopo.
  /// Nesse caso as pastas de mídia antigas (sem tag) continuam sendo as dele.
  bool get usaPastasLegadas => _legadoReivindicado;

  /// Subpasta de disco do escopo atual dentro de [base] ('' no escopo que herdou o legado).
  String get subpastaEscopo => _legadoReivindicado ? '' : _tagPasta;

  static String _hash8(String v) =>
      sha1.convert(utf8.encode(v)).toString().substring(0, 8);

  String _arquivoDoEscopo(String? key) {
    if (key == null) return _nomeSemEscopo;
    return 'unitec_os_${_hash8(key)}.db';
  }

  /// Ativa o banco do escopo informado (cria/migra se preciso).
  /// Deve ser chamado no boot e sempre que usuário/empresa/servidor mudarem.
  Future<void> usarEscopo(
    String? key, {
    int? userId,
    int? empresaId,
    List<String> nomesUsuario = const [],
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    if (key == _escopoKey &&
        _abertos.containsKey(p.join(dir.path, _arquivoDoEscopo(key)))) {
      return;
    }
    if (key != null) {
      await _migrarParaEscopo(
        dir.path,
        key,
        userId: userId,
        empresaId: empresaId,
        nomesUsuario: nomesUsuario,
      );
    }
    final database = await _abrirArquivo(p.join(dir.path, _arquivoDoEscopo(key)));
    var legado = false;
    try {
      final rows = await database.query(
        'sync_meta',
        where: 'key = ?',
        whereArgs: ['escopo_legado'],
        limit: 1,
      );
      legado = rows.isNotEmpty && '${rows.first['value']}' == '1';
    } catch (_) {}
    _legadoReivindicado = legado;
    _tagPasta = key == null ? 'sc_anon' : 'sc_${_hash8(key)}';
    _escopoKey = key;
    AppDiag.info(
      'sqlite.escopo',
      message: 'Escopo de dados ativado',
      campos: {
        'arquivo': _arquivoDoEscopo(key),
        'legado': legado,
        'comEscopo': key != null,
      },
    );
  }

  /// Traz para o escopo [key] dados já existentes que lhe pertencem:
  /// 1) mesmo usuário/empresa antes de o servidor ser identificado (`srv0`);
  /// 2) banco único anterior à separação, só se o último dono conhecido for este usuário.
  Future<void> _migrarParaEscopo(
    String dir,
    String key, {
    int? userId,
    int? empresaId,
    List<String> nomesUsuario = const [],
  }) async {
    final destino = p.join(dir, _arquivoDoEscopo(key));
    if (await File(destino).exists()) return;

    final partes = key.split('|');
    if (partes.length == 3 && partes[0] != _servidorDesconhecido) {
      final antigoKey = '$_servidorDesconhecido|${partes[1]}|${partes[2]}';
      final antigo = p.join(dir, _arquivoDoEscopo(antigoKey));
      if (await File(antigo).exists()) {
        await _fecharArquivo(antigo);
        await _moverBanco(antigo, destino);
        return;
      }
    }

    final legado = p.join(dir, _nomeLegado);
    if (!await File(legado).exists()) return;
    if (!await _legadoPertenceA(
      legado,
      userId: userId,
      empresaId: empresaId,
      nomesUsuario: nomesUsuario,
    )) {
      // Dono não confirmado: o arquivo antigo (e suas pendências) fica intacto,
      // à espera do usuário correto.
      return;
    }
    await _fecharArquivo(legado);
    await _moverBanco(legado, destino);
    // Marca o banco herdado (mantém pastas de mídia antigas e evita nova reivindicação).
    final herdado = await _abrirArquivo(destino);
    await herdado.insert(
      'sync_meta',
      {'key': 'escopo_legado', 'value': '1'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<bool> _legadoPertenceA(
    String caminho, {
    int? userId,
    int? empresaId,
    List<String> nomesUsuario = const [],
  }) async {
    Database? ro;
    try {
      ro = await openDatabase(caminho, readOnly: true, singleInstance: false);
      final rows = await ro.query('sync_meta');
      String? dono;
      String? emp;
      for (final r in rows) {
        if ('${r['key']}' == 'sync_owner_user_id') dono = '${r['value']}'.trim();
        if ('${r['key']}' == 'sync_owner_empresa_id') emp = '${r['value']}'.trim();
      }
      if (dono != null && dono.isNotEmpty) {
        if (userId == null || empresaId == null) return false;
        return dono == '$userId' && (emp == null || emp.isEmpty || emp == '$empresaId');
      }

      // Dono desconhecido (instalação antiga): NÃO entrega ao primeiro que entrar.
      // Só herda se TODAS as OS do arquivo tiverem como técnico este usuário.
      final nomes = nomesUsuario.map(_normalizarNome).where((n) => n.isNotEmpty).toSet();
      if (nomes.isEmpty) return false;
      final tecnicos = await ro.rawQuery(
        "SELECT DISTINCT tecnico FROM ordens WHERE TRIM(IFNULL(tecnico,'')) <> ''",
      );
      if (tecnicos.isEmpty) return false;
      for (final r in tecnicos) {
        if (!nomes.contains(_normalizarNome('${r['tecnico']}'))) return false;
      }
      return true;
    } catch (_) {
      // Sem conseguir ler o arquivo, preserva-o.
      return false;
    } finally {
      try {
        await ro?.close();
      } catch (_) {}
    }
  }

  static String _normalizarNome(String v) =>
      v.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');

  Future<void> _fecharArquivo(String caminho) async {
    final aberto = _abertos.remove(caminho);
    _abrindo.remove(caminho);
    try {
      await aberto?.close();
    } catch (_) {}
  }

  Future<void> _moverBanco(String origem, String destino) async {
    await File(origem).rename(destino);
    for (final sufixo in const ['-journal', '-wal', '-shm']) {
      final extra = File('$origem$sufixo');
      if (await extra.exists()) {
        try {
          await extra.rename('$destino$sufixo');
        } catch (_) {}
      }
    }
  }

  Future<Database> get db async {
    final dir = await getApplicationDocumentsDirectory();
    return _abrirArquivo(p.join(dir.path, _arquivoDoEscopo(_escopoKey)));
  }

  Future<Database> _abrirArquivo(String path) {
    final pronto = _abertos[path];
    if (pronto != null) return Future.value(pronto);
    final andamento = _abrindo[path];
    if (andamento != null) return andamento;
    final f = _abrirNovo(path).then((d) {
      _abertos[path] = d;
      _abrindo.remove(path);
      return d;
    }).catchError((Object e) {
      _abrindo.remove(path);
      throw e;
    });
    _abrindo[path] = f;
    return f;
  }

  /// Abre o arquivo; em falha passageira (arquivo em uso, I/O) tenta mais uma vez.
  /// Nunca apaga nem recria o arquivo: em falha persistente o erro sobe e os dados
  /// continuam no disco para uma próxima abertura.
  Future<Database> _abrirNovo(String path) async {
    try {
      return await _abrirNovoUmaVez(path);
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      return _abrirNovoUmaVez(path);
    }
  }

  Future<Database> _abrirNovoUmaVez(String path) async {
    try {
      return await openDatabase(
        path,
        version: 10,
        // App mais antigo abrindo um banco de versão maior: segue com o arquivo como está
        // (sem apagar nem recriar), em vez de falhar a abertura.
        onDowngrade: (db, oldVersion, newVersion) async {},
        onCreate: (db, version) async {
          await _createOrdens(db);
          await _createSyncQueue(db);
          await _createCatalogo(db);
          await _createOsVersao(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await _ensureColumn(db, 'ordens', 'servicos_json', 'TEXT');
          }
          if (oldVersion < 3) {
            await _ensureColumn(db, 'ordens', 'numero_offline', 'TEXT');
          }
          if (oldVersion < 4) {
            await _ensureColumn(db, 'ordens', 'servico_realizado', 'TEXT');
          }
          if (oldVersion < 5) {
            await _createCatalogo(db);
          }
          if (oldVersion < 6) {
            await _ensureColumn(db, 'ordens', 'modelo', 'TEXT');
            await _ensureColumn(db, 'ordens', 'ano', 'TEXT');
            await _ensureColumn(db, 'ordens', 'numero_serie', 'TEXT');
            await _ensureColumn(db, 'ordens', 'placa', 'TEXT');
            await _ensureColumn(db, 'ordens', 'km', 'INTEGER');
            await _ensureColumn(db, 'ordens', 'cor', 'TEXT');
            await _ensureColumn(db, 'ordens', 'chassi', 'TEXT');
            await _ensureColumn(db, 'ordens', 'descricao2', 'TEXT');
          }
          if (oldVersion < 7) {
            await _ensureColumn(db, 'ordens', 'vl_desc_pecas', 'REAL NOT NULL DEFAULT 0');
            await _ensureColumn(db, 'ordens', 'vl_desc_servicos', 'REAL NOT NULL DEFAULT 0');
          }
          if (oldVersion < 8) {
            await _ensureColumn(db, 'ordens', 'cliente_id', 'INTEGER');
          }
          if (oldVersion < 9) {
            await _upgradeOrdensV9(db);
          }
          if (oldVersion < 10) {
            await _ensureColumn(db, 'sync_queue', 'last_error', 'TEXT');
            await _ensureColumn(db, 'sync_queue', 'last_error_code', 'TEXT');
            await _ensureColumn(db, 'sync_queue', 'last_error_at', 'TEXT');
            await _ensureColumn(db, 'sync_queue', 'blocked', 'INTEGER NOT NULL DEFAULT 0');
            await _createOsVersao(db);
          }
        },
      );
    } catch (e) {
      AppDiag.erro(operacao: 'sqlite.open', message: '$e', error: e);
      rethrow;
    }
  }

  Future<void> _createOrdens(Database db) async {
    await db.execute('''
      CREATE TABLE ordens (
        local_uuid TEXT PRIMARY KEY,
        server_id INTEGER,
        numero TEXT NOT NULL,
        numero_offline TEXT,
        cliente_id INTEGER,
        cliente TEXT NOT NULL,
        telefone TEXT,
        endereco TEXT,
        equipamento TEXT,
        modelo TEXT,
        ano TEXT,
        numero_serie TEXT,
        placa TEXT,
        km INTEGER,
        cor TEXT,
        chassi TEXT,
        descricao2 TEXT,
        problema TEXT,
        status TEXT NOT NULL,
        data_hora TEXT,
        tecnico TEXT,
        servico_realizado TEXT,
        observacoes TEXT,
        pecas_json TEXT,
        servicos_json TEXT,
        hora_inicio TEXT,
        vl_desc_pecas REAL NOT NULL DEFAULT 0,
        vl_desc_servicos REAL NOT NULL DEFAULT 0,
        dirty INTEGER NOT NULL DEFAULT 0,
        pending_sync INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL,
        data_dia TEXT,
        data_md TEXT
      )
    ''');
    await _createOrdensIndexes(db);
  }

  Future<void> _createOrdensIndexes(Database db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ordens_server ON ordens(server_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ordens_status ON ordens(status)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ordens_data_dia ON ordens(data_dia)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ordens_data_md ON ordens(data_md)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ordens_pending ON ordens(pending_sync)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ordens_updated ON ordens(updated_at)',
    );
  }

  Future<void> _upgradeOrdensV9(Database db) async {
    await _ensureColumn(db, 'ordens', 'data_dia', 'TEXT');
    await _ensureColumn(db, 'ordens', 'data_md', 'TEXT');
    await _createOrdensIndexes(db);
    final rows = await db.query('ordens', columns: ['local_uuid', 'data_hora']);
    final batch = db.batch();
    for (final row in rows) {
      final keys = dataKeysFromDataHora('${row['data_hora'] ?? ''}');
      batch.update(
        'ordens',
        {'data_dia': keys.dia, 'data_md': keys.md},
        where: 'local_uuid = ?',
        whereArgs: [row['local_uuid']],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Chaves de filtro por dia a partir de `data_hora` (dd/MM, dd/MM/yyyy ou ISO).
  static ({String? dia, String? md}) dataKeysFromDataHora(String dataHora) {
    final raw = dataHora.trim();
    if (raw.isEmpty) return (dia: null, md: null);

    final iso = DateTime.tryParse(raw);
    if (iso != null) {
      final dia =
          '${iso.year.toString().padLeft(4, '0')}-${iso.month.toString().padLeft(2, '0')}-${iso.day.toString().padLeft(2, '0')}';
      final md =
          '${iso.month.toString().padLeft(2, '0')}-${iso.day.toString().padLeft(2, '0')}';
      return (dia: dia, md: md);
    }

    final partesEspaco = raw.split(RegExp(r'\s+'));
    if (partesEspaco.isEmpty) return (dia: null, md: null);
    final parteData = partesEspaco.first;
    final partes = parteData.split('/');
    if (partes.length < 2 || partes.length > 3) return (dia: null, md: null);

    final d = int.tryParse(partes[0]);
    final m = int.tryParse(partes[1]);
    if (d == null || m == null || d < 1 || d > 31 || m < 1 || m > 12) {
      return (dia: null, md: null);
    }
    final md =
        '${m.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
    if (partes.length == 3) {
      final y = int.tryParse(partes[2]);
      if (y == null || y < 2000) return (dia: null, md: md);
      final dia =
          '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
      return (dia: dia, md: md);
    }
    return (dia: null, md: md);
  }

  static String dataDiaIso(DateTime dia) =>
      '${dia.year.toString().padLeft(4, '0')}-${dia.month.toString().padLeft(2, '0')}-${dia.day.toString().padLeft(2, '0')}';

  static String dataMdIso(DateTime dia) =>
      '${dia.month.toString().padLeft(2, '0')}-${dia.day.toString().padLeft(2, '0')}';

  Future<void> _createSyncQueue(Database db) async {
    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        tipo TEXT NOT NULL,
        local_uuid TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        created_at TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        last_error_code TEXT,
        last_error_at TEXT,
        blocked INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  /// Versão (`updated_at`) da OS no ERP na última leitura/gravação deste aparelho.
  /// Tabela à parte: o `INSERT OR REPLACE` das OS não a apaga.
  Future<void> _createOsVersao(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS os_versao (
        server_id INTEGER PRIMARY KEY,
        versao TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createCatalogo(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS clientes (
        id INTEGER PRIMARY KEY,
        nome TEXT NOT NULL,
        fantasia TEXT,
        telefone TEXT,
        email TEXT,
        cpf_cnpj TEXT,
        cep TEXT,
        endereco TEXT,
        endereco_completo TEXT,
        numero TEXT,
        bairro TEXT,
        cidade TEXT,
        uf TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_clientes_nome ON clientes(nome)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_clientes_doc ON clientes(cpf_cnpj)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS produtos (
        id INTEGER PRIMARY KEY,
        codigo TEXT,
        codigo_barras TEXT,
        codigo_barras_caixa TEXT,
        descricao TEXT NOT NULL,
        unidade TEXT,
        grupo TEXT,
        preco REAL NOT NULL DEFAULT 0,
        estoque REAL NOT NULL DEFAULT 0,
        estoque_reservado REAL NOT NULL DEFAULT 0,
        estoque_disponivel REAL NOT NULL DEFAULT 0,
        foto_url TEXT,
        is_servico INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_produtos_desc ON produtos(descricao)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_produtos_cod ON produtos(codigo)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_produtos_grupo ON produtos(grupo)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_produtos_servico ON produtos(is_servico)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS grupos (
        nome TEXT PRIMARY KEY
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_meta (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
  }

  /// Evita falha se a coluna já existir (upgrade repetido / schema misto).
  Future<void> _ensureColumn(
    Database db,
    String table,
    String column,
    String type,
  ) async {
    final info = await db.rawQuery('PRAGMA table_info($table)');
    final exists = info.any((row) => '${row['name']}' == column);
    if (exists) return;
    await db.execute('ALTER TABLE $table ADD COLUMN $column $type');
  }

  String newLocalUuid() => _uuid.v4();

  Future<bool> catalogoSincronizado() async {
    final v = await metaGet('catalog_synced_at');
    return v != null && v.isNotEmpty;
  }

  Future<String?> metaGet(String key) async {
    final rows = await (await db).query(
      'sync_meta',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final v = '${rows.first['value'] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  Future<void> metaSet(String key, String value) async {
    await (await db).insert(
      'sync_meta',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> marcarCatalogoSincronizado({String? pulledAt, String? etag}) async {
    await metaSet('catalog_synced_at', pulledAt ?? DateTime.now().toIso8601String());
    if (etag != null && etag.isNotEmpty) {
      await metaSet('catalog_etag', etag);
    }
  }

  Future<void> replaceCatalogo({
    required List<Map<String, dynamic>> clientes,
    required List<Map<String, dynamic>> produtos,
    required List<String> grupos,
    String? pulledAt,
    String? etag,
  }) async {
    final database = await db;
    await database.transaction((txn) async {
      await txn.delete('clientes');
      await txn.delete('produtos');
      await txn.delete('grupos');
      await _batchUpsertCatalogo(txn, clientes: clientes, produtos: produtos, grupos: grupos, wipeGrupos: false);
    });
    await marcarCatalogoSincronizado(pulledAt: pulledAt, etag: etag);
  }

  /// Upsert incremental (não apaga o catálogo inteiro). Tombstones (ativo=false) removem local.
  Future<void> upsertCatalogo({
    required List<Map<String, dynamic>> clientes,
    required List<Map<String, dynamic>> produtos,
    required List<String> grupos,
    bool replaceGrupos = true,
    String? pulledAt,
    String? etag,
  }) async {
    final database = await db;
    await database.transaction((txn) async {
      if (replaceGrupos) {
        await txn.delete('grupos');
      }
      await _batchUpsertCatalogo(
        txn,
        clientes: clientes,
        produtos: produtos,
        grupos: grupos,
        wipeGrupos: false,
      );
    });
    await marcarCatalogoSincronizado(pulledAt: pulledAt, etag: etag);
  }

  Future<void> _batchUpsertCatalogo(
    Transaction txn, {
    required List<Map<String, dynamic>> clientes,
    required List<Map<String, dynamic>> produtos,
    required List<String> grupos,
    required bool wipeGrupos,
  }) async {
    // Lotes de 400 operações com respiro entre eles: catálogo grande não monta (nem
    // monopoliza o isolate da interface com) dezenas de milhares de operações de uma vez.
    var batch = txn.batch();
    var ops = 0;
    Future<void> respirar() async {
      if (++ops < 400) return;
      await batch.commit(noResult: true);
      batch = txn.batch();
      ops = 0;
      await Future<void>.delayed(Duration.zero);
    }

    for (final c in clientes) {
      await respirar();
      final id = c['id'] is int ? c['id'] as int : int.tryParse('${c['id'] ?? ''}');
      if (id == null) continue;
      final ativo = c['ativo'] != false && c['ativo'] != 0;
      if (!ativo) {
        batch.delete('clientes', where: 'id = ?', whereArgs: [id]);
        continue;
      }
      batch.insert(
        'clientes',
        {
          'id': id,
          'nome': '${c['nome'] ?? ''}',
          'fantasia': '${c['fantasia'] ?? ''}',
          'telefone': '${c['telefone'] ?? ''}',
          'email': '${c['email'] ?? ''}',
          'cpf_cnpj': '${c['cpf_cnpj'] ?? ''}',
          'cep': '${c['cep'] ?? ''}',
          'endereco': '${c['endereco'] ?? ''}',
          'endereco_completo': '${c['endereco_completo'] ?? c['endereco'] ?? ''}',
          'numero': '${c['numero'] ?? ''}',
          'bairro': '${c['bairro'] ?? ''}',
          'cidade': '${c['cidade'] ?? ''}',
          'uf': '${c['uf'] ?? ''}',
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final p in produtos) {
      await respirar();
      final id = p['id'] is int ? p['id'] as int : int.tryParse('${p['id'] ?? ''}');
      if (id == null) continue;
      final ativo = p['ativo'] != false && p['ativo'] != 0;
      if (!ativo) {
        batch.delete('produtos', where: 'id = ?', whereArgs: [id]);
        continue;
      }
      final estoque = _toDouble(p['estoque']);
      final reservado = _toDouble(p['estoque_reservado']);
      final disponivel = p.containsKey('estoque_disponivel') && p['estoque_disponivel'] != null
          ? _toDouble(p['estoque_disponivel'])
          : estoque - reservado;
      batch.insert(
        'produtos',
        {
          'id': id,
          'codigo': '${p['codigo'] ?? ''}',
          'codigo_barras': '${p['codigo_barras'] ?? ''}',
          'codigo_barras_caixa': '${p['codigo_barras_caixa'] ?? ''}',
          'descricao': '${p['descricao'] ?? ''}',
          'unidade': '${p['unidade'] ?? 'UN'}',
          'grupo': '${p['grupo'] ?? ''}'.trim(),
          'preco': _toDouble(p['preco']),
          'estoque': estoque,
          'estoque_reservado': reservado,
          'estoque_disponivel': disponivel,
          'foto_url': '${p['foto_url'] ?? ''}'.trim(),
          'is_servico': (p['is_servico'] == true || p['is_servico'] == 1) ? 1 : 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final g in grupos) {
      await respirar();
      final nome = g.trim();
      if (nome.isEmpty) continue;
      batch.insert(
        'grupos',
        {'nome': nome},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  double _toDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? 0}') ?? 0;
  }

  Future<List<ClienteResumo>> buscarClientesLocal(String termo, {int limit = 40}) async {
    final q = termo.trim();
    final database = await db;
    List<Map<String, Object?>> rows;
    if (q.isEmpty) {
      rows = await database.query('clientes', orderBy: 'nome COLLATE NOCASE', limit: limit);
    } else {
      final like = '%$q%';
      final digits = q.replaceAll(RegExp(r'\D'), '');
      rows = await database.query(
        'clientes',
        where: digits.length >= 2
            ? '(nome LIKE ? OR fantasia LIKE ? OR telefone LIKE ? OR cpf_cnpj LIKE ? OR REPLACE(REPLACE(REPLACE(REPLACE(cpf_cnpj, ".", ""), "-", ""), "/", ""), " ", "") LIKE ?)'
            : '(nome LIKE ? OR fantasia LIKE ? OR telefone LIKE ? OR cpf_cnpj LIKE ?)',
        whereArgs: digits.length >= 2
            ? [like, like, like, like, '%$digits%']
            : [like, like, like, like],
        orderBy: 'nome COLLATE NOCASE',
        limit: limit,
      );
    }
    return rows.map(_clienteFromRow).toList();
  }

  ClienteResumo _clienteFromRow(Map<String, Object?> row) {
    return ClienteResumo(
      id: row['id'] is int ? row['id'] as int : int.parse('${row['id']}'),
      nome: '${row['nome'] ?? ''}',
      fantasia: '${row['fantasia'] ?? ''}',
      telefone: '${row['telefone'] ?? ''}',
      email: '${row['email'] ?? ''}',
      cpfCnpj: '${row['cpf_cnpj'] ?? ''}',
      cep: '${row['cep'] ?? ''}',
      endereco: '${row['endereco'] ?? ''}',
      enderecoCompleto: '${row['endereco_completo'] ?? row['endereco'] ?? ''}',
      numero: '${row['numero'] ?? ''}',
      bairro: '${row['bairro'] ?? ''}',
      cidade: '${row['cidade'] ?? ''}',
      uf: '${row['uf'] ?? ''}',
    );
  }

  Future<List<String>> listarGruposLocal() async {
    final rows = await (await db).query('grupos', orderBy: 'nome COLLATE NOCASE');
    return rows
        .map((r) => '${r['nome'] ?? ''}'.trim())
        .where((n) => n.isNotEmpty)
        .toList();
  }

  Future<List<ProdutoResumo>> buscarProdutosLocal(
    String termo, {
    String tipo = 'produto',
    String? grupo,
    int limit = 100,
  }) async {
    final q = termo.trim();
    final g = (grupo ?? '').trim();
    final where = StringBuffer();
    final args = <Object?>[];

    if (tipo == 'servico') {
      where.write('is_servico = 1');
    } else if (tipo != 'todos') {
      where.write('(is_servico = 0 OR is_servico IS NULL)');
    } else {
      where.write('1=1');
    }

    if (g.isNotEmpty) {
      where.write(' AND grupo = ?');
      args.add(g);
    }

    String orderBy = 'descricao COLLATE NOCASE';
    if (q.isNotEmpty) {
      final like = '%$q%';
      final upper = q.toUpperCase();
      final compacto = upper.replaceAll(RegExp(r'[^A-Z0-9]'), '');
      final likeCompact = '%$compacto%';
      where.write(
        ' AND ('
        'descricao LIKE ? OR codigo LIKE ? OR codigo_barras LIKE ? OR codigo_barras_caixa LIKE ? '
        "OR REPLACE(REPLACE(REPLACE(UPPER(IFNULL(descricao,'')), ' ', ''), '-', ''), '.', '') LIKE ?"
        ')',
      );
      args.addAll([like, like, like, like, likeCompact]);
      orderBy = '''
CASE
  WHEN UPPER(IFNULL(codigo,'')) = ? THEN 0
  WHEN UPPER(IFNULL(codigo_barras,'')) = ? OR UPPER(IFNULL(codigo_barras_caixa,'')) = ? THEN 0
  WHEN UPPER(IFNULL(descricao,'')) LIKE ? THEN 1
  WHEN UPPER(IFNULL(descricao,'')) LIKE ? THEN 2
  WHEN REPLACE(REPLACE(REPLACE(UPPER(IFNULL(descricao,'')), ' ', ''), '-', ''), '.', '') LIKE ? THEN 3
  ELSE 4
END,
descricao COLLATE NOCASE''';
      args.addAll([upper, upper, upper, '$upper%', '% $upper%', likeCompact]);
    }

    final rows = await (await db).query(
      'produtos',
      where: where.toString(),
      whereArgs: args,
      orderBy: orderBy,
      limit: limit,
    );
    return rows.map(_produtoFromRow).toList();
  }

  /// Histórico local por cliente/equipamento (offline-first).
  Future<List<OrdemServico>> buscarHistoricoLocal({
    int? clienteId,
    String clienteNome = '',
    String equipamento = '',
    String placa = '',
    int? excluirId,
    int limit = 40,
  }) async {
    final where = StringBuffer('1=1');
    final args = <Object?>[];

    if (clienteId != null && clienteId > 0) {
      where.write(' AND cliente_id = ?');
      args.add(clienteId);
    } else {
      final nome = clienteNome.trim();
      if (nome.isNotEmpty) {
        where.write(' AND cliente LIKE ?');
        args.add('%$nome%');
      }
    }

    final eq = equipamento.trim();
    final pl = placa.trim().toUpperCase().replaceAll(RegExp(r'[\s\-]'), '');
    if (eq.isNotEmpty && pl.isEmpty) {
      // Busca unificada: descrição, modelo, série, complemento ou placa parcial.
      final like = '%$eq%';
      final placaLike =
          '%${eq.toUpperCase().replaceAll(RegExp(r'[\s\-]'), '')}%';
      where.write(
        " AND (equipamento LIKE ? OR modelo LIKE ? OR numero_serie LIKE ? "
        "OR descricao2 LIKE ? OR REPLACE(REPLACE(UPPER(IFNULL(placa,'')), '-', ''), ' ', '') LIKE ?)",
      );
      args.addAll([like, like, like, like, placaLike]);
    } else if (eq.isNotEmpty) {
      final like = '%$eq%';
      where.write(
        ' AND (equipamento LIKE ? OR modelo LIKE ? OR numero_serie LIKE ? OR descricao2 LIKE ?)',
      );
      args.addAll([like, like, like, like]);
    }

    if (pl.isNotEmpty) {
      where.write(
        " AND REPLACE(REPLACE(UPPER(IFNULL(placa,'')), '-', ''), ' ', '') LIKE ?",
      );
      args.add('%$pl%');
    }

    if (excluirId != null && excluirId > 0) {
      where.write(' AND (server_id IS NULL OR server_id != ?)');
      args.add(excluirId);
    }

    final rows = await (await db).query(
      'ordens',
      where: where.toString(),
      whereArgs: args,
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(_fromRow).toList();
  }

  ProdutoResumo _produtoFromRow(Map<String, Object?> row) {
    return ProdutoResumo(
      id: row['id'] is int ? row['id'] as int : int.parse('${row['id']}'),
      descricao: '${row['descricao'] ?? ''}',
      codigo: '${row['codigo'] ?? ''}',
      codigoBarras: '${row['codigo_barras'] ?? ''}',
      codigoBarrasCaixa: '${row['codigo_barras_caixa'] ?? ''}',
      unidade: '${row['unidade'] ?? 'UN'}',
      grupo: '${row['grupo'] ?? ''}'.trim(),
      preco: _toDouble(row['preco']),
      estoque: _toDouble(row['estoque']),
      estoqueReservado: _toDouble(row['estoque_reservado']),
      estoqueDisponivel: _toDouble(row['estoque_disponivel']),
      fotoUrl: '${row['foto_url'] ?? ''}'.trim(),
      isServico: (row['is_servico'] as int? ?? 0) == 1,
    );
  }

  static const _colsLista = [
    'local_uuid',
    'server_id',
    'numero',
    'numero_offline',
    'cliente_id',
    'cliente',
    'telefone',
    'endereco',
    'equipamento',
    'modelo',
    'ano',
    'numero_serie',
    'placa',
    'km',
    'cor',
    'chassi',
    'descricao2',
    'problema',
    'status',
    'data_hora',
    'tecnico',
    'servico_realizado',
    'observacoes',
    'hora_inicio',
    'vl_desc_pecas',
    'vl_desc_servicos',
    'dirty',
    'pending_sync',
  ];

  /// Lista filtrada no SQLite (dia + status opcional), sem carregar o histórico inteiro.
  Future<List<OrdemServico>> listOrdensFiltradas({
    required DateTime dia,
    String? status,
    int limit = 100,
    int offset = 0,
    bool leve = true,
  }) async {
    final dataDia = dataDiaIso(dia);
    final dataMd = dataMdIso(dia);
    final where = StringBuffer('(data_dia = ? OR (data_dia IS NULL AND data_md = ?))');
    final args = <Object?>[dataDia, dataMd];
    if (status != null && status.isNotEmpty && status != 'Todas') {
      where.write(' AND status = ?');
      args.add(status);
    }
    final rows = await (await db).query(
      'ordens',
      columns: leve ? _colsLista : null,
      where: where.toString(),
      whereArgs: args,
      orderBy: 'updated_at DESC',
      limit: limit,
      offset: offset,
    );
    return rows.map(leve ? _fromRowLista : _fromRow).toList();
  }

  /// Contagens por status no dia (só o necessário para os cards).
  Future<Map<String, int>> contarStatusNoDia(DateTime dia) async {
    final dataDia = dataDiaIso(dia);
    final dataMd = dataMdIso(dia);
    final rows = await (await db).rawQuery(
      '''
      SELECT status, COUNT(*) AS c
      FROM ordens
      WHERE data_dia = ? OR (data_dia IS NULL AND data_md = ?)
      GROUP BY status
      ''',
      [dataDia, dataMd],
    );
    final map = <String, int>{};
    for (final row in rows) {
      map['${row['status'] ?? ''}'] = (row['c'] as int?) ?? 0;
    }
    return map;
  }

  Future<int> contarOrdensNoDia(DateTime dia, {String? status}) async {
    final dataDia = dataDiaIso(dia);
    final dataMd = dataMdIso(dia);
    final where = StringBuffer('(data_dia = ? OR (data_dia IS NULL AND data_md = ?))');
    final args = <Object?>[dataDia, dataMd];
    if (status != null && status.isNotEmpty && status != 'Todas') {
      where.write(' AND status = ?');
      args.add(status);
    }
    final rows = await (await db).rawQuery(
      'SELECT COUNT(*) AS c FROM ordens WHERE ${where.toString()}',
      args,
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  Future<OrdemServico?> getByKey(String key) async {
    if (key.startsWith('s:')) {
      final id = int.tryParse(key.substring(2));
      if (id == null) return null;
      final rows = await (await db).query(
        'ordens',
        where: 'server_id = ?',
        whereArgs: [id],
        limit: 1,
      );
      return rows.isEmpty ? null : _fromRow(rows.first);
    }
    if (key.startsWith('l:')) {
      final uuid = key.substring(2);
      final rows = await (await db).query(
        'ordens',
        where: 'local_uuid = ?',
        whereArgs: [uuid],
        limit: 1,
      );
      return rows.isEmpty ? null : _fromRow(rows.first);
    }
    // fallback server id numérico
    final id = int.tryParse(key);
    if (id != null) {
      final rows = await (await db).query(
        'ordens',
        where: 'server_id = ?',
        whereArgs: [id],
        limit: 1,
      );
      return rows.isEmpty ? null : _fromRow(rows.first);
    }
    return null;
  }

  /// `updated_at` do JSON da OS no ERP (versão para a checagem de conflito).
  static String? versaoDoJson(Object? data) {
    if (data is! Map) return null;
    final v = '${data['updated_at'] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  Future<void> salvarVersao(int? serverId, String? versao) async {
    if (serverId == null || versao == null || versao.isEmpty) return;
    await (await db).insert(
      'os_versao',
      {'server_id': serverId, 'versao': versao},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<String?> versaoDe(int serverId) async {
    final rows = await (await db).query(
      'os_versao',
      where: 'server_id = ?',
      whereArgs: [serverId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final v = '${rows.first['versao'] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  Future<void> upsertFromServer(OrdemServico os, {String? versao}) async {
    if (os.id == null) return;
    final database = await db;
    final existing = await database.query(
      'ordens',
      where: 'server_id = ?',
      whereArgs: [os.id],
      limit: 1,
    );

    if (existing.isNotEmpty && (existing.first['dirty'] as int? ?? 0) == 1) {
      // Não sobrescreve alteração local pendente (a versão base permanece a antiga:
      // o envio detecta se o ERP mudou nesse meio-tempo).
      return;
    }

    if (existing.isEmpty && (os.localUuid == null || os.localUuid!.isEmpty)) {
      final criacaoPendente = await database.query(
        'sync_queue',
        columns: ['id'],
        where: "tipo = 'create' AND blocked = 0",
        limit: 1,
      );
      if (criacaoPendente.isNotEmpty) {
        return;
      }
    }

    final localUuid = existing.isNotEmpty
        ? '${existing.first['local_uuid']}'
        : (os.localUuid ?? newLocalUuid());

    await _substituirLinha(
      os.copyWith(localUuid: localUuid, dirty: false, pendingSync: false),
    );
    await salvarVersao(os.id, versao);
  }

  Future<OrdemServico> saveLocal(OrdemServico os, {required String tipoFila}) async {
    final database = await db;
    final localUuid = os.localUuid ?? newLocalUuid();
    final saved = os.copyWith(
      localUuid: localUuid,
      dirty: true,
      pendingSync: true,
    );
    // Linha e fila na mesma transação: não sobra OS "suja" sem item na fila (nem o inverso).
    await database.transaction((txn) async {
      await txn.insert(
        'ordens',
        _toRow(saved),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.insert('sync_queue', {
        'tipo': tipoFila,
        'local_uuid': localUuid,
        'payload_json': jsonEncode(saved.toJson()),
        'created_at': DateTime.now().toIso8601String(),
        'attempts': 0,
      });
    });
    return saved;
  }

  /// Grava o atendimento (linha completa da OS + item único `update` da fila) numa
  /// só transação. Preserva `iniciar`/`finalizar` já pedidos em item anterior e não
  /// perde colunas que o atendimento não edita (cliente_id, descontos, datas de filtro).
  Future<({OrdemServico os, bool iniciar, bool finalizar, int queueId, String payload})>
      gravarAtendimento(
    OrdemServico os, {
    required bool iniciar,
    required bool finalizar,
  }) async {
    final database = await db;
    var localUuid = os.localUuid;
    if ((localUuid == null || localUuid.isEmpty) && os.id != null) {
      localUuid = (await getByKey('s:${os.id}'))?.localUuid;
    }
    localUuid ??= newLocalUuid();

    return database.transaction((txn) async {
      final existentes = await txn.query(
        'ordens',
        where: 'local_uuid = ?',
        whereArgs: [localUuid],
        limit: 1,
      );
      final linha = existentes.isEmpty ? null : existentes.first;
      final offlineExistente =
          linha == null ? null : '${linha['numero_offline'] ?? ''}'.trim();
      final numeroAtual = linha == null ? os.numero : '${linha['numero'] ?? os.numero}';
      final numeroOffline = () {
        final doModelo = (os.numeroOffline ?? '').trim();
        if (doModelo.isNotEmpty) return doModelo;
        if (offlineExistente != null && offlineExistente.isNotEmpty) {
          return offlineExistente;
        }
        if (numeroAtual.startsWith('OFF-')) return numeroAtual;
        return null;
      }();

      final next = os.copyWith(
        localUuid: localUuid,
        numeroOffline: numeroOffline,
        // Campos que a tela de atendimento não carrega: vêm da linha já gravada.
        clienteId: os.clienteId ??
            (linha?['cliente_id'] is int ? linha!['cliente_id'] as int : null),
        vlDescPecas: os.vlDescPecas != 0
            ? os.vlDescPecas
            : _toDouble(linha?['vl_desc_pecas']),
        vlDescServicos: os.vlDescServicos != 0
            ? os.vlDescServicos
            : _toDouble(linha?['vl_desc_servicos']),
        dirty: true,
        pendingSync: true,
      );

      await txn.insert(
        'ordens',
        _toRow(next),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      var iniciarFila = iniciar;
      var finalizarFila = finalizar;
      final anteriores = await txn.query(
        'sync_queue',
        where: 'local_uuid = ? AND tipo = ?',
        whereArgs: [localUuid, 'update'],
      );
      for (final row in anteriores) {
        final raw = jsonDecode('${row['payload_json']}');
        if (raw is! Map) continue;
        if (raw['iniciar_atendimento'] == true) iniciarFila = true;
        if (raw['finalizar'] == true) finalizarFila = true;
      }
      await txn.delete(
        'sync_queue',
        where: 'local_uuid = ? AND tipo = ?',
        whereArgs: [localUuid, 'update'],
      );

      final payload = jsonEncode(
        next.toJson()
          ..['iniciar_atendimento'] = iniciarFila
          ..['finalizar'] = finalizarFila,
      );
      final queueId = await txn.insert('sync_queue', {
        'tipo': 'update',
        'local_uuid': localUuid,
        'payload_json': payload,
        'created_at': DateTime.now().toIso8601String(),
        'attempts': 0,
      });
      return (
        os: next,
        iniciar: iniciarFila,
        finalizar: finalizarFila,
        queueId: queueId,
        payload: payload,
      );
    });
  }

  /// Fila pronta para envio (itens em quarentena ficam de fora — ver [pendingQueue] com
  /// `incluirBloqueados`).
  Future<List<Map<String, dynamic>>> pendingQueue({bool incluirBloqueados = false}) async {
    return (await db).query(
      'sync_queue',
      where: incluirBloqueados ? null : 'blocked = 0',
      orderBy: 'id ASC',
    );
  }

  Future<Map<String, dynamic>?> itemDaFila(int id) async {
    final rows = await (await db).query(
      'sync_queue',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
  }

  Future<void> removeQueueItem(int id) async {
    await (await db).delete('sync_queue', where: 'id = ?', whereArgs: [id]);
  }

  /// Remove o item só se ele continua exatamente como foi enviado (nenhuma edição nova
  /// entrou na fila durante o envio). Devolve false quando mudou — o item permanece.
  Future<bool> removerItemSeIgual(int id, String payloadEnviado) async {
    final database = await db;
    final n = await database.delete(
      'sync_queue',
      where: 'id = ? AND payload_json = ?',
      whereArgs: [id, payloadEnviado],
    );
    return n > 0;
  }

  /// Registra falha passageira (item continua ativo, só guarda o motivo).
  Future<void> registrarFalhaFila(int id, String motivo, {String? code}) async {
    await (await db).rawUpdate(
      'UPDATE sync_queue SET attempts = attempts + 1, last_error = ?, '
      'last_error_code = ?, last_error_at = ? WHERE id = ?',
      [motivo, code, DateTime.now().toIso8601String(), id],
    );
  }

  /// Quarentena: o item é MANTIDO com o motivo e deixa de travar os demais.
  Future<void> quarentenar(int id, String motivo, {String? code}) async {
    await (await db).rawUpdate(
      'UPDATE sync_queue SET attempts = attempts + 1, blocked = 1, last_error = ?, '
      'last_error_code = ?, last_error_at = ? WHERE id = ?',
      [motivo, code, DateTime.now().toIso8601String(), id],
    );
  }

  /// Quarentena dos itens `update` de uma OS (usado quando o PUT imediato é recusado).
  Future<void> quarentenarUpdatesDaOs(String localUuid, String motivo, {String? code}) async {
    await (await db).rawUpdate(
      "UPDATE sync_queue SET blocked = 1, last_error = ?, last_error_code = ?, "
      "last_error_at = ? WHERE local_uuid = ? AND tipo = 'update'",
      [motivo, code, DateTime.now().toIso8601String(), localUuid],
    );
  }

  /// Devolve à fila ativa os itens em quarentena (nova tentativa). Conflitos de versão
  /// exigem decisão do usuário e só voltam com [incluirConflitos].
  Future<int> liberarQuarentena({String? localUuid, bool incluirConflitos = false}) async {
    final where = StringBuffer('blocked = 1');
    final args = <Object?>[];
    if (!incluirConflitos) {
      where.write(" AND IFNULL(last_error_code,'') <> 'os_conflito'");
    }
    if (localUuid != null) {
      where.write(' AND local_uuid = ?');
      args.add(localUuid);
    }
    return (await db).update(
      'sync_queue',
      {'blocked': 0},
      where: where.toString(),
      whereArgs: args,
    );
  }

  Future<int> blockedCount() async {
    final r = await (await db).rawQuery(
      'SELECT COUNT(*) AS c FROM sync_queue WHERE blocked = 1',
    );
    return (r.first['c'] as int?) ?? 0;
  }

  /// Primeiro erro pendente (quarentena) da OS — para o aviso na tela de atendimento.
  Future<({int id, String tipo, String motivo, String? code})?> erroDaOs(
    String localUuid,
  ) async {
    final rows = await (await db).query(
      'sync_queue',
      where: 'local_uuid = ? AND blocked = 1',
      whereArgs: [localUuid],
      orderBy: 'id ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return (
      id: r['id'] as int,
      tipo: '${r['tipo']}',
      motivo: '${r['last_error'] ?? 'Falha ao sincronizar.'}',
      code: r['last_error_code']?.toString(),
    );
  }

  /// `local_uuid` das OS com pendência em quarentena (marca nos cards da lista).
  Future<Set<String>> osComErro() async {
    final rows = await (await db).rawQuery(
      'SELECT DISTINCT local_uuid FROM sync_queue WHERE blocked = 1',
    );
    return rows.map((r) => '${r['local_uuid']}').toSet();
  }

  /// Descarta as edições pendentes (`update`) da OS — usado ao escolher a versão do ERP.
  Future<void> descartarUpdatesDaOs(String localUuid) async {
    await (await db).delete(
      'sync_queue',
      where: "local_uuid = ? AND tipo = 'update'",
      whereArgs: [localUuid],
    );
  }

  /// Remove OS que não existem mais para este técnico no ERP (excluídas ou reatribuídas).
  /// Nunca apaga OS sem `server_id`, suja, ou com item na fila. Devolve quantas removeu.
  Future<int> removerOrdensForaDoEscopo(Set<int> idsNoErp) async {
    final database = await db;
    final rows = await database.rawQuery('''
      SELECT o.local_uuid AS local_uuid, o.server_id AS server_id
      FROM ordens o
      WHERE o.server_id IS NOT NULL
        AND o.dirty = 0
        AND o.pending_sync = 0
        AND NOT EXISTS (SELECT 1 FROM sync_queue q WHERE q.local_uuid = o.local_uuid)
    ''');
    final remover = rows.where((r) {
      final sid = r['server_id'];
      return sid is int && !idsNoErp.contains(sid);
    }).toList();
    if (remover.isEmpty) return 0;
    await database.transaction((txn) async {
      final batch = txn.batch();
      for (final r in remover) {
        batch.delete('ordens', where: 'local_uuid = ?', whereArgs: [r['local_uuid']]);
        batch.delete('os_versao', where: 'server_id = ?', whereArgs: [r['server_id']]);
      }
      await batch.commit(noResult: true);
    });
    return remover.length;
  }

  /// Grava só o id e o número oficiais. Não troca o `local_uuid` nem apaga atendimento local.
  Future<void> vincularServidor({
    required String localUuid,
    required int serverId,
    required String numeroOficial,
    OrdemServico? fallback,
    String? versao,
  }) async {
    await salvarVersao(serverId, versao);
    final database = await db;
    final rows = await database.query(
      'ordens',
      where: 'local_uuid = ?',
      whereArgs: [localUuid],
      limit: 1,
    );
    if (rows.isEmpty) {
      if (fallback == null) return;
      await database.insert(
        'ordens',
        _toRow(fallback.copyWith(
          localUuid: localUuid,
          id: serverId,
          numero: numeroOficial,
          dirty: false,
          pendingSync: false,
        )),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return;
    }

    final atual = '${rows.first['numero'] ?? ''}';
    final historico = '${rows.first['numero_offline'] ?? ''}';
    final numeroOffline = historico.isNotEmpty
        ? historico
        : (atual.startsWith('OFF-') ? atual : null);

    await database.update(
      'ordens',
      {
        'server_id': serverId,
        'numero': numeroOficial,
        'numero_offline': ?numeroOffline,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'local_uuid = ?',
      whereArgs: [localUuid],
    );
  }

  Future<void> markSynced(String localUuid, OrdemServico serverOs, {String? versao}) async {
    await _substituirLinha(
      serverOs.copyWith(
        localUuid: localUuid,
        dirty: false,
        pendingSync: false,
      ),
    );
    await salvarVersao(serverOs.id, versao);
  }

  /// Alinha `pending_sync` com a fila real da OS (após create/update/mídia).
  /// Com fila vazia, remove o indicador sem apagar a linha nem duplicar.
  Future<void> reconciliarPendingSync(String localUuid) async {
    if (localUuid.isEmpty) return;
    final database = await db;
    final fila = await database.query(
      'sync_queue',
      columns: ['id'],
      where: 'local_uuid = ?',
      whereArgs: [localUuid],
      limit: 1,
    );
    final pending = fila.isNotEmpty;
    await database.update(
      'ordens',
      {
        'pending_sync': pending ? 1 : 0,
        if (!pending) 'dirty': 0,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'local_uuid = ?',
      whereArgs: [localUuid],
    );
  }

  /// Substitui a linha sem trocar `local_uuid` e sem apagar o OFF histórico.
  Future<void> _substituirLinha(OrdemServico os) async {
    final database = await db;
    final row = _toRow(os);
    final localUuid = '${row['local_uuid'] ?? ''}';
    if (localUuid.isNotEmpty && (row['numero_offline'] == null || '${row['numero_offline']}'.isEmpty)) {
      final existing = await database.query(
        'ordens',
        columns: ['numero_offline'],
        where: 'local_uuid = ?',
        whereArgs: [localUuid],
        limit: 1,
      );
      final kept = existing.isEmpty ? null : existing.first['numero_offline'];
      if (kept != null && '$kept'.isNotEmpty) {
        row['numero_offline'] = kept;
      }
    }
    await database.insert(
      'ordens',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Atualiza só o relato do técnico. Não regrava peças, serviços nem o restante da OS.
  Future<OrdemServico> gravarServicoRealizado(OrdemServico os, String texto) async {
    final database = await db;
    var localUuid = os.localUuid;
    if (localUuid == null || localUuid.isEmpty) {
      if (os.id != null) {
        final porServidor = await database.query(
          'ordens',
          columns: ['local_uuid'],
          where: 'server_id = ?',
          whereArgs: [os.id],
          limit: 1,
        );
        if (porServidor.isNotEmpty) {
          localUuid = '${porServidor.first['local_uuid']}';
        }
      }
      localUuid ??= newLocalUuid();
    }

    final uuidFinal = localUuid;
    // Linha + fila juntas: sem relato gravado só pela metade.
    await database.transaction((txn) async {
      final existente = await txn.query(
        'ordens',
        where: 'local_uuid = ?',
        whereArgs: [uuidFinal],
        limit: 1,
      );
      final agora = DateTime.now().toIso8601String();
      if (existente.isEmpty) {
        await txn.insert(
          'ordens',
          _toRow(os.copyWith(
            localUuid: uuidFinal,
            servicoRealizado: texto,
            dirty: true,
            pendingSync: true,
          )),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      } else {
        await txn.update(
          'ordens',
          {
            'servico_realizado': texto,
            'dirty': 1,
            'pending_sync': 1,
            'updated_at': agora,
          },
          where: 'local_uuid = ?',
          whereArgs: [uuidFinal],
        );
      }
      await _mesclarServicoRealizadoNaFila(txn, uuidFinal, texto);
    });
    return (await getByKey('l:$localUuid')) ??
        os.copyWith(
          localUuid: localUuid,
          servicoRealizado: texto,
          dirty: true,
          pendingSync: true,
        );
  }

  Future<void> _mesclarServicoRealizadoNaFila(
    DatabaseExecutor database,
    String localUuid,
    String texto,
  ) async {
    final itens = await database.query(
      'sync_queue',
      where: 'local_uuid = ? AND tipo IN (?, ?)',
      whereArgs: [localUuid, 'create', 'update'],
    );

    var temUpdate = false;
    for (final item in itens) {
      if ('${item['tipo']}' == 'update') temUpdate = true;
      final raw = jsonDecode('${item['payload_json']}');
      if (raw is! Map) continue;
      raw['servico_realizado'] = texto;
      await database.update(
        'sync_queue',
        {'payload_json': jsonEncode(raw)},
        where: 'id = ?',
        whereArgs: [item['id']],
      );
    }

    if (temUpdate) return;

    // Só o relato. Peças e serviços ficam no payload que o atendimento já enfileirou.
    await database.insert('sync_queue', {
      'tipo': 'update',
      'local_uuid': localUuid,
      'payload_json': jsonEncode({
        'local_uuid': localUuid,
        'servico_realizado': texto,
      }),
      'created_at': DateTime.now().toIso8601String(),
      'attempts': 0,
    });
  }

  Future<int> pendingCount() async {
    final r = await (await db).rawQuery('SELECT COUNT(*) AS c FROM sync_queue');
    return (r.first['c'] as int?) ?? 0;
  }

  Future<int> countProdutosLocal() async {
    final r = await (await db).rawQuery('SELECT COUNT(*) AS c FROM produtos');
    return (r.first['c'] as int?) ?? 0;
  }

  Future<int> countClientesLocal() async {
    final r = await (await db).rawQuery('SELECT COUNT(*) AS c FROM clientes');
    return (r.first['c'] as int?) ?? 0;
  }

  /// OS operacionais abertas para o técnico (não finalizadas/canceladas).
  Future<int> countOsAbertasLocal() async {
    final r = await (await db).rawQuery(
      "SELECT COUNT(*) AS c FROM ordens WHERE UPPER(IFNULL(status,'')) NOT IN "
      "('FINALIZADA', 'CANCELADA', 'EM FATURAMENTO')",
    );
    return (r.first['c'] as int?) ?? 0;
  }

  OrdemServico _fromRow(Map<String, dynamic> row) {
    List<PecaOs> parseItens(dynamic raw) {
      if (raw is! String || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .map(PecaOs.fromJson)
          .where((e) => e.descricao.trim().isNotEmpty)
          .toList();
    }

    return OrdemServico(
      id: row['server_id'] as int?,
      localUuid: row['local_uuid']?.toString(),
      numero: '${row['numero'] ?? ''}',
      numeroOffline: row['numero_offline']?.toString(),
      clienteId: row['cliente_id'] is int
          ? row['cliente_id'] as int
          : int.tryParse('${row['cliente_id'] ?? ''}'),
      cliente: '${row['cliente'] ?? ''}',
      telefone: '${row['telefone'] ?? ''}',
      endereco: '${row['endereco'] ?? ''}',
      equipamento: '${row['equipamento'] ?? ''}',
      modelo: '${row['modelo'] ?? ''}',
      ano: '${row['ano'] ?? ''}',
      numeroSerie: '${row['numero_serie'] ?? ''}',
      placa: '${row['placa'] ?? ''}',
      km: row['km'] is int
          ? row['km'] as int
          : int.tryParse('${row['km'] ?? ''}'),
      cor: '${row['cor'] ?? ''}',
      chassi: '${row['chassi'] ?? ''}',
      descricao2: '${row['descricao2'] ?? ''}',
      problema: '${row['problema'] ?? ''}',
      servico: '${row['equipamento'] ?? ''}',
      status: '${row['status'] ?? ''}',
      dataHora: '${row['data_hora'] ?? ''}',
      tecnico: '${row['tecnico'] ?? ''}',
      servicoRealizado: '${row['servico_realizado'] ?? ''}',
      observacao: '${row['observacoes'] ?? ''}',
      pecas: parseItens(row['pecas_json']),
      servicos: parseItens(row['servicos_json']),
      horaInicio: row['hora_inicio']?.toString(),
      vlDescPecas: _toDouble(row['vl_desc_pecas']),
      vlDescServicos: _toDouble(row['vl_desc_servicos']),
      dirty: (row['dirty'] as int? ?? 0) == 1,
      pendingSync: (row['pending_sync'] as int? ?? 0) == 1,
    );
  }

  Map<String, Object?> _toRow(OrdemServico os) {
    final keys = dataKeysFromDataHora(os.dataHora);
    return {
      'local_uuid': os.localUuid ?? newLocalUuid(),
      'server_id': os.id,
      'numero': os.numero,
      'numero_offline': os.numeroOffline,
      'cliente_id': os.clienteId,
      'cliente': os.cliente,
      'telefone': os.telefone,
      'endereco': os.endereco,
      'equipamento': os.equipamento,
      'modelo': os.modelo,
      'ano': os.ano,
      'numero_serie': os.numeroSerie,
      'placa': os.placa,
      'km': os.km,
      'cor': os.cor,
      'chassi': os.chassi,
      'descricao2': os.descricao2,
      'problema': os.problema,
      'status': os.status,
      'data_hora': os.dataHora,
      'tecnico': os.tecnico,
      'servico_realizado': os.servicoRealizado,
      'observacoes': os.observacao,
      'pecas_json': jsonEncode(os.pecas.map((e) => e.toJson()).toList()),
      'servicos_json': jsonEncode(os.servicos.map((e) => e.toJson()).toList()),
      'hora_inicio': os.horaInicio,
      'vl_desc_pecas': os.vlDescPecas,
      'vl_desc_servicos': os.vlDescServicos,
      'dirty': os.dirty ? 1 : 0,
      'pending_sync': os.pendingSync ? 1 : 0,
      'updated_at': DateTime.now().toIso8601String(),
      'data_dia': keys.dia,
      'data_md': keys.md,
    };
  }

  /// Linha leve para cards da lista — sem parse de peças/serviços.
  OrdemServico _fromRowLista(Map<String, Object?> row) {
    return OrdemServico(
      id: row['server_id'] as int?,
      localUuid: '${row['local_uuid']}',
      numero: '${row['numero'] ?? ''}',
      numeroOffline: row['numero_offline']?.toString(),
      clienteId: row['cliente_id'] as int?,
      cliente: '${row['cliente'] ?? ''}',
      telefone: '${row['telefone'] ?? ''}',
      endereco: '${row['endereco'] ?? ''}',
      equipamento: '${row['equipamento'] ?? ''}',
      modelo: '${row['modelo'] ?? ''}',
      ano: '${row['ano'] ?? ''}',
      numeroSerie: '${row['numero_serie'] ?? ''}',
      placa: '${row['placa'] ?? ''}',
      km: row['km'] is int ? row['km'] as int : int.tryParse('${row['km'] ?? ''}'),
      cor: '${row['cor'] ?? ''}',
      chassi: '${row['chassi'] ?? ''}',
      descricao2: '${row['descricao2'] ?? ''}',
      problema: '${row['problema'] ?? ''}',
      status: '${row['status'] ?? ''}',
      dataHora: '${row['data_hora'] ?? ''}',
      tecnico: '${row['tecnico'] ?? ''}',
      servico: '${row['equipamento'] ?? ''}',
      servicoRealizado: '${row['servico_realizado'] ?? ''}',
      observacao: '${row['observacoes'] ?? ''}',
      pecas: const [],
      servicos: const [],
      horaInicio: row['hora_inicio']?.toString(),
      vlDescPecas: _toDouble(row['vl_desc_pecas']),
      vlDescServicos: _toDouble(row['vl_desc_servicos']),
      dirty: (row['dirty'] as int? ?? 0) == 1,
      pendingSync: (row['pending_sync'] as int? ?? 0) == 1,
    );
  }
}
