import 'package:unitec_os_app/models/os_totais.dart';
import 'package:unitec_os_app/models/peca_os.dart';

class OrdemServico {
  const OrdemServico({
    this.id,
    this.localUuid,
    required this.numero,
    this.clienteId,
    required this.cliente,
    required this.telefone,
    required this.endereco,
    required this.equipamento,
    this.modelo = '',
    this.ano = '',
    this.numeroSerie = '',
    this.placa = '',
    this.km,
    this.cor = '',
    this.chassi = '',
    this.descricao2 = '',
    required this.problema,
    required this.servico,
    required this.status,
    required this.dataHora,
    this.tecnico = '',
    this.servicoRealizado = '',
    this.pecas = const [],
    this.servicos = const [],
    this.observacao = '',
    this.horaInicio,
    this.numeroOffline,
    this.vlDescPecas = 0,
    this.vlDescServicos = 0,
    this.dirty = false,
    this.pendingSync = false,
  });

  final int? id;
  final String? localUuid;
  final String numero;
  /// Número provisório OFF-xxxx. Não é o número oficial depois da sincronização.
  final String? numeroOffline;
  final int? clienteId;
  final String cliente;
  final String telefone;
  final String endereco;
  final String equipamento;
  final String modelo;
  final String ano;
  final String numeroSerie;
  final String placa;
  final int? km;
  final String cor;
  final String chassi;
  final String descricao2;
  final String problema;
  final String servico;
  final String status;
  final String dataHora;
  final String tecnico;
  final String servicoRealizado;
  final List<PecaOs> pecas;
  final List<PecaOs> servicos;
  final String observacao;
  final String? horaInicio;
  /// Desconto global extra do ERP (não é soma dos itens).
  final double vlDescPecas;
  final double vlDescServicos;
  final bool dirty;
  final bool pendingSync;

  OsTotais get totais => OsTotais.fromItens(
        pecas: pecas,
        servicos: servicos,
        vlDescPecas: vlDescPecas,
        vlDescServicos: vlDescServicos,
      );

  String get key => id != null ? 's:$id' : 'l:${localUuid ?? numero}';

  /// Depois do vínculo com o ERP, [numero] já é o `numero_os` oficial.
  /// Offline ainda sem vínculo: mostra o provisório OFF-xxxx.
  String get numeroExibicao {
    final atual = numero.trim();
    if (atual.isNotEmpty) return atual;
    final off = (numeroOffline ?? '').trim();
    return off.isNotEmpty ? off : atual;
  }

  /// Ainda não existe no ERP (sem `server_id`).
  bool get naoEnviada => id == null;

  /// Já existe no ERP, mas há alterações locais na fila.
  bool get sincronizacaoPendente => id != null && pendingSync;

  OrdemServico copyWith({
    int? id,
    String? localUuid,
    String? numero,
    int? clienteId,
    bool clearClienteId = false,
    String? cliente,
    String? telefone,
    String? endereco,
    String? equipamento,
    String? modelo,
    String? ano,
    String? numeroSerie,
    String? placa,
    int? km,
    bool clearKm = false,
    String? cor,
    String? chassi,
    String? descricao2,
    String? problema,
    String? servico,
    String? status,
    String? dataHora,
    String? tecnico,
    String? servicoRealizado,
    List<PecaOs>? pecas,
    List<PecaOs>? servicos,
    String? observacao,
    String? horaInicio,
    String? numeroOffline,
    double? vlDescPecas,
    double? vlDescServicos,
    bool? dirty,
    bool? pendingSync,
  }) {
    return OrdemServico(
      id: id ?? this.id,
      localUuid: localUuid ?? this.localUuid,
      numero: numero ?? this.numero,
      numeroOffline: numeroOffline ?? this.numeroOffline,
      clienteId: clearClienteId ? null : (clienteId ?? this.clienteId),
      cliente: cliente ?? this.cliente,
      telefone: telefone ?? this.telefone,
      endereco: endereco ?? this.endereco,
      equipamento: equipamento ?? this.equipamento,
      modelo: modelo ?? this.modelo,
      ano: ano ?? this.ano,
      numeroSerie: numeroSerie ?? this.numeroSerie,
      placa: placa ?? this.placa,
      km: clearKm ? null : (km ?? this.km),
      cor: cor ?? this.cor,
      chassi: chassi ?? this.chassi,
      descricao2: descricao2 ?? this.descricao2,
      problema: problema ?? this.problema,
      servico: servico ?? this.servico,
      status: status ?? this.status,
      dataHora: dataHora ?? this.dataHora,
      tecnico: tecnico ?? this.tecnico,
      servicoRealizado: servicoRealizado ?? this.servicoRealizado,
      pecas: pecas ?? this.pecas,
      servicos: servicos ?? this.servicos,
      observacao: observacao ?? this.observacao,
      horaInicio: horaInicio ?? this.horaInicio,
      vlDescPecas: vlDescPecas ?? this.vlDescPecas,
      vlDescServicos: vlDescServicos ?? this.vlDescServicos,
      dirty: dirty ?? this.dirty,
      pendingSync: pendingSync ?? this.pendingSync,
    );
  }

  static List<PecaOs> _parseItens(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .map(PecaOs.fromJson)
        .where((e) => e.descricao.trim().isNotEmpty)
        .toList();
  }

  static int? _parseKm(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    final s = '$raw'.trim();
    if (s.isEmpty) return null;
    return int.tryParse(s.replaceAll(RegExp(r'\D'), ''));
  }

  static double _parseMoney(dynamic raw) {
    if (raw is num) return raw.toDouble();
    return double.tryParse('${raw ?? 0}'.replaceAll(',', '.')) ?? 0;
  }

  factory OrdemServico.fromJson(Map<String, dynamic> json) {
    final equipamento = '${json['equipamento'] ?? json['servico'] ?? ''}'.trim();
    return OrdemServico(
      id: json['id'] is int ? json['id'] as int : int.tryParse('${json['id'] ?? ''}'),
      localUuid: json['local_uuid']?.toString(),
      numero: '${json['numero_os'] ?? json['numero'] ?? ''}',
      clienteId: json['cliente_id'] is int
          ? json['cliente_id'] as int
          : int.tryParse('${json['cliente_id'] ?? ''}'),
      cliente: '${json['cliente'] ?? ''}',
      telefone: '${json['telefone'] ?? ''}',
      endereco: '${json['endereco'] ?? ''}',
      equipamento: equipamento,
      modelo: '${json['modelo'] ?? ''}'.trim(),
      ano: '${json['ano'] ?? ''}'.trim(),
      numeroSerie: '${json['numero_serie'] ?? ''}'.trim(),
      placa: '${json['placa'] ?? ''}'.trim(),
      km: _parseKm(json['km']),
      cor: '${json['cor'] ?? ''}'.trim(),
      chassi: '${json['chassi'] ?? ''}'.trim(),
      descricao2: '${json['descricao2'] ?? ''}'.trim(),
      problema: '${json['problema'] ?? ''}',
      servico: equipamento,
      status: '${json['status'] ?? ''}',
      dataHora: '${json['data_hora'] ?? ''}',
      tecnico: '${json['tecnico'] ?? ''}',
      servicoRealizado: '${json['servico_realizado'] ?? ''}',
      pecas: _parseItens(json['pecas']),
      servicos: _parseItens(json['servicos']),
      observacao: '${json['observacoes'] ?? json['observacao'] ?? ''}',
      horaInicio: json['hora_inicio']?.toString(),
      vlDescPecas: _parseMoney(json['vl_desc_pecas']),
      vlDescServicos: _parseMoney(json['vl_desc_servicos']),
      dirty: json['dirty'] == true || json['dirty'] == 1,
      pendingSync: json['pending_sync'] == true || json['pending_sync'] == 1,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'local_uuid': localUuid,
        'numero_os': numero,
        'cliente_id': clienteId,
        'cliente': cliente,
        'telefone': telefone,
        'endereco': endereco,
        'equipamento': equipamento,
        'modelo': modelo,
        'ano': ano,
        'numero_serie': numeroSerie,
        'placa': placa,
        'km': km,
        'cor': cor,
        'chassi': chassi,
        'descricao2': descricao2,
        'problema': problema,
        'status': status,
        'data_hora': dataHora,
        'tecnico': tecnico,
        'servico_realizado': servicoRealizado,
        'observacoes': observacao,
        'pecas': pecas.map((e) => e.toJson()).toList(),
        'servicos': servicos.map((e) => e.toJson()).toList(),
        'hora_inicio': horaInicio,
        'vl_desc_pecas': vlDescPecas,
        'vl_desc_servicos': vlDescServicos,
      };

  /// Campos de equipamento enviados no POST/PUT (sem status/itens).
  Map<String, dynamic> equipamentoToApi() => {
        'equipamento': equipamento.trim(),
        'modelo': modelo.trim(),
        'ano': ano.trim(),
        'numero_serie': numeroSerie.trim(),
        'placa': placa.trim().toUpperCase().replaceAll(RegExp(r'[\s\-]'), ''),
        'km': km,
        'cor': cor.trim(),
        'chassi': chassi.trim(),
        'descricao2': descricao2.trim(),
        'problema': problema.trim(),
      };
}
