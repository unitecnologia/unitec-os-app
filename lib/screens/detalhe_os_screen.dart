import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:unitec_os_app/data/local/app_database.dart';
import 'package:unitec_os_app/models/ordem_servico.dart';
import 'package:unitec_os_app/models/os_totais.dart';
import 'package:unitec_os_app/models/peca_os.dart';
import 'package:unitec_os_app/services/api_client.dart';
import 'package:unitec_os_app/services/mapa_navegacao.dart';
import 'package:unitec_os_app/services/os_service.dart';
import 'package:unitec_os_app/services/sync_service.dart';
import 'package:unitec_os_app/services/whatsapp_contato.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/utils/placa_veiculo.dart';
import 'package:unitec_os_app/widgets/assinatura_pad_dialog.dart';
import 'package:unitec_os_app/widgets/historico_os_sheet.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/widgets/incluir_peca_sheet.dart';
import 'package:unitec_os_app/widgets/peca_lancada_card.dart';
import 'package:unitec_os_app/widgets/selecionar_produto_sheet.dart';

class DetalheOsScreen extends StatefulWidget {
  const DetalheOsScreen({super.key, required this.osKey});

  static const route = '/detalhe-os';

  final String osKey;

  @override
  State<DetalheOsScreen> createState() => _DetalheOsScreenState();
}

class _DetalheOsScreenState extends State<DetalheOsScreen> with WidgetsBindingObserver {
  final _osService = OsService();
  final _servicoRealizado = TextEditingController();
  final _observacoes = TextEditingController();
  final _equipamento = TextEditingController();
  final _modelo = TextEditingController();
  final _ano = TextEditingController();
  final _numeroSerie = TextEditingController();
  final _placa = TextEditingController();
  final _km = TextEditingController();
  final _cor = TextEditingController();
  final _chassi = TextEditingController();
  final _descricao2 = TextEditingController();
  final _problema = TextEditingController();
  final _placaFocus = FocusNode();
  final _scroll = ScrollController();
  final _chaveAtendimento = GlobalKey();
  final _chaveServicos = GlobalKey();
  /// Pendências sinalizadas ao enviar faturamento (somem sozinhas ao corrigir).
  final Set<_PendenciaOs> _pendenciasAtivas = {};
  _PendenciaOs? _pendenciaDestacada;
  Timer? _destaqueTimer;
  Timer? _persistirServicoTimer;
  bool _gravandoServico = false;
  bool _servicoPrestadoSujo = false;

  OrdemServico? _os;
  bool _carregando = true;
  bool _salvando = false;
  bool _consultandoPlaca = false;
  String? _erro;
  String? _placaResolvida;

  late String _status;
  String? _inicioAtendimento;
  final List<PecaOs> _pecas = [];
  final List<PecaOs> _servicos = [];
  final List<File> _fotos = [];
  final List<String> _fotosRemotas = [];
  String? _assinaturaRemotaUrl;
  final _imagePicker = ImagePicker();
  final Set<String> _fotosSincronizadas = {};
  Uint8List? _assinaturaPng;
  bool _assinaturaSincronizada = false;
  /// Equipamento/Veículo começa recolhido (padrão Nova OS).
  bool _equipamentoAberto = false;

  /// Retrato do formulário na última carga/gravação — base para detectar edição não salva.
  String? _formBase;
  /// Pendência desta OS recusada pelo ERP (guardada em quarentena com o motivo).
  ({int id, String tipo, String motivo, String? code})? _erroSync;
  bool _resolvendoErro = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _placaFocus.addListener(_onPlacaFocusChanged);
    SyncService.instance.addListener(_onSyncMudou);
    _carregar();
  }

  String _snapshotForm() => jsonEncode([
        _observacoes.text.trim(),
        _equipamento.text.trim(),
        _modelo.text.trim(),
        _ano.text.trim(),
        _numeroSerie.text.trim(),
        _placa.text.trim(),
        _km.text.trim(),
        _cor.text.trim(),
        _chassi.text.trim(),
        _descricao2.text.trim(),
        _problema.text.trim(),
        _status,
        _pecas.map((e) => e.toJson()).toList(),
        _servicos.map((e) => e.toJson()).toList(),
      ]);

  void _marcarFormComoSalvo() => _formBase = _snapshotForm();

  /// O relato do técnico é gravado sozinho (autosave); o restante só ao tocar em Salvar.
  bool get _temAlteracoesNaoSalvas =>
      _formBase != null && _snapshotForm() != _formBase;

  void _onSyncMudou() {
    if (!mounted) return;
    unawaited(_carregarErroSync());
  }

  Future<void> _carregarErroSync() async {
    final uuid = _os?.localUuid;
    if (uuid == null || uuid.isEmpty) return;
    final erro = await AppDatabase.instance.erroDaOs(uuid);
    if (!mounted) return;
    if (erro?.id != _erroSync?.id || erro?.motivo != _erroSync?.motivo) {
      setState(() => _erroSync = erro);
    }
  }

  /// Confirma a saída quando há edição não salva. `true` = pode sair agora.
  Future<bool> _podeSair() async {
    if (_salvando) return false;
    await _persistirServicoPrestadoAgora();
    if (!_temAlteracoesNaoSalvas || !mounted) return true;
    final escolha = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Alterações não salvas'),
        content: const Text(
          'Você alterou dados desta OS e ainda não salvou. '
          'Se sair agora, essas alterações serão perdidas.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'continuar'),
            child: const Text('Continuar editando'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'descartar'),
            child: const Text('Descartar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, 'salvar'),
            child: const Text('Salvar e sair'),
          ),
        ],
      ),
    );
    if (escolha == 'descartar') return true;
    if (escolha == 'salvar') {
      // Em caso de sucesso `_salvar` já fecha a tela; se falhar, permanece aqui.
      await _salvar();
      return false;
    }
    return false;
  }

  Widget _avisoErroSync(({int id, String tipo, String motivo, String? code}) erro) {
    final conflito = erro.code == 'os_conflito';
    final sync = SyncService.instance;
    final uuid = _os?.localUuid ?? '';
    return Card(
      color: const Color(0xFFFFF7ED),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: Color(0xFFEA580C)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              conflito ? 'OS alterada no ERP' : 'Pendência não enviada',
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: Color(0xFF9A3412),
              ),
            ),
            const SizedBox(height: 4),
            Text(erro.motivo, style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 4),
            const Text(
              'Seus dados continuam guardados neste aparelho.',
              style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (conflito) ...[
                  OutlinedButton(
                    onPressed: _resolvendoErro
                        ? null
                        : () => _resolverErroSync(
                              () => sync.resolverConflito(uuid, manterMinhas: false),
                              recarregar: true,
                            ),
                    child: const Text('Usar versão do ERP'),
                  ),
                  ElevatedButton(
                    onPressed: _resolvendoErro
                        ? null
                        : () => _resolverErroSync(
                              () => sync.resolverConflito(uuid, manterMinhas: true),
                            ),
                    child: const Text('Enviar as minhas'),
                  ),
                ] else ...[
                  OutlinedButton(
                    onPressed: _resolvendoErro
                        ? null
                        : () => _resolverErroSync(
                              () => sync.descartarPendenciaDaOs(uuid),
                              recarregar: true,
                            ),
                    child: const Text('Descartar pendência'),
                  ),
                  ElevatedButton(
                    onPressed: _resolvendoErro
                        ? null
                        : () => _resolverErroSync(() => sync.tentarNovamenteOs(uuid)),
                    child: const Text('Tentar novamente'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resolverErroSync(
    Future<void> Function() acao, {
    bool recarregar = false,
  }) async {
    if (_resolvendoErro) return;
    setState(() => _resolvendoErro = true);
    try {
      await acao();
      if (!mounted) return;
      if (recarregar) {
        await _carregar();
      } else {
        await _carregarErroSync();
      }
    } on ApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Não foi possível concluir agora. Tente de novo.');
    } finally {
      if (mounted) setState(() => _resolvendoErro = false);
    }
  }

  @override
  void dispose() {
    SyncService.instance.removeListener(_onSyncMudou);
    WidgetsBinding.instance.removeObserver(this);
    _persistirServicoTimer?.cancel();
    _destaqueTimer?.cancel();
    _scroll.dispose();
    final os = _os;
    final texto = _servicoRealizado.text.trim();
    if (os != null && texto != os.servicoRealizado.trim()) {
      unawaited(_osService.gravarServicoPrestadoLocal(os, texto));
    }
    _placaFocus.removeListener(_onPlacaFocusChanged);
    _servicoRealizado.dispose();
    _observacoes.dispose();
    _equipamento.dispose();
    _modelo.dispose();
    _ano.dispose();
    _numeroSerie.dispose();
    _placa.dispose();
    _km.dispose();
    _cor.dispose();
    _chassi.dispose();
    _descricao2.dispose();
    _problema.dispose();
    _placaFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_persistirServicoPrestadoAgora());
    }
  }

  Future<void> _carregar() async {
    setState(() {
      _carregando = true;
      _erro = null;
    });
    try {
      final os = await _osService.obterPorKey(widget.osKey);
      if (!mounted) return;
      if (os == null) {
        setState(() {
          _erro = 'OS não encontrada.';
          _carregando = false;
        });
        return;
      }
      final assinatura = await _lerAssinaturaLocal(widget.osKey);
      final fotos = await _listarFotosLocal(widget.osKey);
      if (!mounted) return;
      _preencherEquipamento(os);
      setState(() {
        _os = os;
        _status = os.status;
        _inicioAtendimento = os.horaInicio;
        if (_inicioAtendimento == null || _inicioAtendimento!.isEmpty) {
          if (_status == 'Em andamento' || _status == 'Finalizada') {
            final partes = os.dataHora.split(' ');
            _inicioAtendimento = partes.length > 1 ? partes.last : null;
          }
        }
        _servicoRealizado.text = os.servicoRealizado;
        _observacoes.text = os.observacao;
        _problema.text = os.problema;
        _pecas
          ..clear()
          ..addAll(os.pecas);
        _servicos
          ..clear()
          ..addAll(os.servicos);
        _fotos
          ..clear()
          ..addAll(fotos);
        _assinaturaPng = assinatura;
        _carregando = false;
      });
      _marcarFormComoSalvo();
      unawaited(_carregarErroSync());
      // ignore: discarded_futures
      _sincronizarMidiasPendentes();
      // ignore: discarded_futures
      _carregarMidiasRemotas(os);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = e.message;
        _carregando = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _erro = 'Falha ao carregar a OS.';
        _carregando = false;
      });
    }
  }

  void _agendarServicoPrestado(String _) {
    if (_gravandoServico) _servicoPrestadoSujo = true;
    _persistirServicoTimer?.cancel();
    _persistirServicoTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_persistirServicoPrestadoAgora());
    });
  }

  Future<void> _persistirServicoPrestadoAgora() async {
    _persistirServicoTimer?.cancel();
    final os = _os;
    if (os == null) return;
    if (_gravandoServico) {
      _servicoPrestadoSujo = true;
      return;
    }
    final texto = _servicoRealizado.text.trim();
    if (texto == os.servicoRealizado.trim()) return;

    _gravandoServico = true;
    try {
      final updated = await _osService.gravarServicoPrestadoLocal(os, texto);
      if (!mounted) {
        _os = updated;
        return;
      }
      setState(() => _os = updated);
    } catch (_) {
      _servicoPrestadoSujo = true;
    } finally {
      _gravandoServico = false;
      if (_servicoPrestadoSujo) {
        _servicoPrestadoSujo = false;
        final atual = _os;
        if (atual != null && _servicoRealizado.text.trim() != atual.servicoRealizado.trim()) {
          unawaited(_persistirServicoPrestadoAgora());
        }
      }
    }
  }

  Color _corStatus(String status) {
    switch (status) {
      case 'Pendente':
        return const Color(0xFFB45309);
      case 'Em andamento':
        return AppTheme.primaryBlue;
      case 'Em faturamento':
        return const Color(0xFF9A3412);
      case 'Finalizada':
        return const Color(0xFF15803D);
      case 'Cancelada':
        return const Color(0xFF991B1B);
      default:
        return AppTheme.muted;
    }
  }

  Future<void> _iniciarAtendimento() async {
    if (_os == null || _salvando) return;
    setState(() => _salvando = true);
    try {
      final updated = await _osService.atualizarAtendimento(
        os: _os!,
        iniciar: true,
      );
      if (!mounted) return;
      setState(() {
        _os = updated;
        _status = updated.status;
        _inicioAtendimento = updated.horaInicio;
        _salvando = false;
      });
      _toast(updated.pendingSync
          ? 'Salvo no aparelho — aguardando sincronização.'
          : 'Atendimento iniciado.');
    } on ApiException catch (e) {
      _toast(e.message);
      if (mounted) setState(() => _salvando = false);
    } catch (_) {
      _toast('Falha ao iniciar atendimento.');
      if (mounted) setState(() => _salvando = false);
    }
  }

  void _preencherEquipamento(OrdemServico os) {
    _equipamento.text = os.equipamento;
    _modelo.text = os.modelo;
    _ano.text = os.ano;
    _numeroSerie.text = os.numeroSerie;
    _placa.text = os.placa;
    final placaNorm = PlacaVeiculo.normalizar(os.placa);
    _placaResolvida = PlacaVeiculo.valida(placaNorm) ? placaNorm : null;
    _km.text = os.km?.toString() ?? '';
    _cor.text = os.cor;
    _chassi.text = os.chassi;
    _descricao2.text = os.descricao2;
    _problema.text = os.problema;
  }

  void _onPlacaFocusChanged() {
    if (!_placaFocus.hasFocus) {
      unawaited(_aoPlacaPronta(somenteLocal: true));
    }
  }

  Future<void> _aoPlacaPronta({required bool somenteLocal}) async {
    final placa = PlacaVeiculo.normalizar(_placa.text);
    if (!PlacaVeiculo.valida(placa)) {
      if (placa.isEmpty) _placaResolvida = null;
      return;
    }
    if (somenteLocal && placa == _placaResolvida) return;
    await _consultarPlaca(placa, somenteLocal: somenteLocal);
  }

  Future<void> _consultarPlacaPeloBotao() async {
    final placa = PlacaVeiculo.normalizar(_placa.text);
    if (!PlacaVeiculo.valida(placa)) {
      _toast('Informe uma placa válida (ABC1234 ou ABC1D23).');
      return;
    }
    await _consultarPlaca(placa, somenteLocal: false);
  }

  Future<void> _consultarPlaca(
    String placa, {
    required bool somenteLocal,
    bool forcarExterno = false,
  }) async {
    if (_consultandoPlaca) return;
    if (!SyncService.instance.podeTentarErp) {
      if (!somenteLocal) {
        _toast('Sem conexão com o ERP. Preencha o veículo manualmente.');
      }
      return;
    }

    setState(() => _consultandoPlaca = true);
    try {
      final result = await _osService.consultarPlaca(
        placa,
        somenteLocal: somenteLocal,
        forcarExterno: forcarExterno,
      );
      if (!mounted) return;
      if (!result.temDados) {
        if (!somenteLocal) {
          _toast(result.message.isNotEmpty
              ? result.message
              : 'Veículo não encontrado para esta placa.');
        }
        return;
      }
      if (PlacaVeiculo.normalizar(_placa.text) != placa) return;
      _aplicarPreviewPlaca(placa, result.preview);
      if (!somenteLocal || result.fonte == 'local') {
        final msg = result.message.trim();
        if (msg.isNotEmpty) _toast(msg);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (somenteLocal && (e.isOffline || e.statusCode == 422)) return;
      _toast(e.message);
    } catch (_) {
      if (!mounted || somenteLocal) return;
      _toast('Não foi possível consultar a placa.');
    } finally {
      if (mounted) setState(() => _consultandoPlaca = false);
    }
  }

  void _aplicarPreviewPlaca(String placa, Map<String, String> preview) {
    setState(() {
      _placaResolvida = placa;
      _placa.text = placa;
      _equipamento.clear();
      _modelo.clear();
      _ano.clear();
      _cor.clear();
      _chassi.clear();

      final descricao = (preview['descricao'] ?? '').trim();
      final modelo = (preview['modelo'] ?? '').trim();
      final ano = (preview['ano'] ?? '').trim();
      final cor = (preview['cor'] ?? '').trim();
      final chassi = (preview['chassi'] ?? '').trim();

      if (descricao.isNotEmpty) {
        _equipamento.text = descricao.toUpperCase();
      }
      if (modelo.isNotEmpty) _modelo.text = modelo.toUpperCase();
      if (ano.isNotEmpty) _ano.text = ano;
      if (cor.isNotEmpty) _cor.text = cor.toUpperCase();
      if (chassi.isNotEmpty) _chassi.text = chassi.toUpperCase();
      _equipamentoAberto = true;
    });
  }

  ({String equipamento, String modelo, String ano, String numeroSerie, String placa, int? km, bool clearKm, String cor, String chassi, String descricao2, String problema})
      _lerEquipamentoForm() {
    final kmDigits = _km.text.replaceAll(RegExp(r'\D'), '');
    return (
      equipamento: _equipamento.text.trim(),
      modelo: _modelo.text.trim(),
      ano: _ano.text.trim(),
      numeroSerie: _numeroSerie.text.trim(),
      placa: _placa.text.trim().toUpperCase().replaceAll(RegExp(r'[\s\-]'), ''),
      km: kmDigits.isEmpty ? null : int.tryParse(kmDigits),
      clearKm: kmDigits.isEmpty,
      cor: _cor.text.trim(),
      chassi: _chassi.text.trim(),
      descricao2: _descricao2.text.trim(),
      problema: _problema.text.trim(),
    );
  }

  Future<void> _carregarMidiasRemotas(OrdemServico os) async {
    final id = os.id;
    if (id == null || !SyncService.instance.podeTentarErp) return;
    final midias = await _osService.listarMidiasRemotas(id);
    if (!mounted) return;
    final fotos = <String>[];
    String? assinaturaUrl;
    for (final m in midias) {
      final url = '${m['url'] ?? ''}'.trim();
      if (url.isEmpty) continue;
      final tipo = '${m['tipo'] ?? ''}'.toLowerCase();
      if (tipo == 'assinatura') {
        assinaturaUrl = url;
      } else {
        fotos.add(url);
      }
    }
    setState(() {
      _fotosRemotas
        ..clear()
        ..addAll(fotos);
      _assinaturaRemotaUrl = assinaturaUrl;
      if (_assinaturaPng == null && assinaturaUrl != null) {
        _assinaturaSincronizada = true;
      }
    });
  }

  Future<void> _salvar({bool finalizar = false}) async {
    if (_os == null || _salvando) return;
    setState(() => _salvando = true);
    try {
      final OrdemServico updated;
      _persistirServicoTimer?.cancel();
      final relato = _servicoRealizado.text.trim();
      final eq = _lerEquipamentoForm();
      if (finalizar) {
        // Fotos/assinatura entram na fila antes do encaminhamento (online e offline).
        await _enfileirarMidiasLocaisPendentes();
        updated = await _osService.atualizarAtendimento(
          os: _os!,
          observacoes: _observacoes.text.trim(),
          servicoRealizado: relato,
          equipamento: eq.equipamento,
          modelo: eq.modelo,
          ano: eq.ano,
          numeroSerie: eq.numeroSerie,
          placa: eq.placa,
          km: eq.km,
          clearKm: eq.clearKm,
          cor: eq.cor,
          chassi: eq.chassi,
          descricao2: eq.descricao2,
          problema: eq.problema,
          pecas: List<PecaOs>.from(_pecas),
          servicos: List<PecaOs>.from(_servicos),
          finalizar: true,
        );
      } else {
        updated = await _osService.atualizarAtendimento(
          os: _os!,
          observacoes: _observacoes.text.trim(),
          servicoRealizado: relato,
          equipamento: eq.equipamento,
          modelo: eq.modelo,
          ano: eq.ano,
          numeroSerie: eq.numeroSerie,
          placa: eq.placa,
          km: eq.km,
          clearKm: eq.clearKm,
          cor: eq.cor,
          chassi: eq.chassi,
          descricao2: eq.descricao2,
          problema: eq.problema,
          servicos: List<PecaOs>.from(_servicos),
          pecas: List<PecaOs>.from(_pecas),
        );
      }
      if (!mounted) return;
      _preencherEquipamento(updated);
      setState(() {
        _os = updated;
        _status = updated.status;
        _inicioAtendimento = updated.horaInicio;
        _servicoRealizado.text = updated.servicoRealizado;
        _observacoes.text = updated.observacao;
        _servicos
          ..clear()
          ..addAll(updated.servicos);
        _pecas
          ..clear()
          ..addAll(updated.pecas);
        _salvando = false;
      });
      _marcarFormComoSalvo();
      if (updated.pendingSync) {
        _toast(finalizar
            ? 'Salvo no aparelho — fotos/assinatura e faturamento sincronizam em seguida.'
            : 'Salvo no aparelho — aguardando sincronização.');
      } else if (finalizar) {
        _toast('OS enviada para faturamento.');
      } else {
        _toast('OS salva.');
      }
      // Volta para a tela inicial (Minhas OS) após salvar ou finalizar.
      if (!mounted) return;
      Navigator.of(context).pop();
    } on ApiException catch (e) {
      // A edição já foi gravada no aparelho antes do envio: não conta como "não salva".
      _marcarFormComoSalvo();
      if (e.isOsBloqueada) {
        await _recarregarAposBloqueio();
      }
      unawaited(_carregarErroSync());
      _toast(e.message);
      if (mounted) setState(() => _salvando = false);
    } catch (_) {
      _toast(finalizar ? 'Falha ao enviar a OS para faturamento.' : 'Falha ao salvar.');
      if (mounted) setState(() => _salvando = false);
    }
  }

  Future<void> _enfileirarMidiasLocaisPendentes() async {
    for (final foto in List<File>.from(_fotos)) {
      if (await _estaSincronizado(foto)) continue;
      await _enfileirarArquivo(foto, 'foto');
    }
    final assinatura = await _arquivoAssinatura(widget.osKey);
    if (await assinatura.exists() && !await _estaSincronizado(assinatura)) {
      await _enfileirarArquivo(assinatura, 'assinatura');
    }
  }

  Future<void> _recarregarAposBloqueio() async {
    try {
      final os = await _osService.obterPorKey(widget.osKey);
      if (!mounted || os == null) return;
      setState(() {
        _os = os;
        _status = os.status;
        _inicioAtendimento = os.horaInicio;
        _servicoRealizado.text = os.servicoRealizado;
        _observacoes.text = os.observacao;
        _pecas
          ..clear()
          ..addAll(os.pecas);
        _servicos
          ..clear()
          ..addAll(os.servicos);
      });
      _marcarFormComoSalvo();
    } catch (_) {}
  }

  Future<void> _finalizarOs() async {
    if (_os == null || _salvando) return;

    // Pendências na ordem em que aparecem na tela: a 1ª recebe o scroll.
    final pendencias = <_PendenciaOs>[
      if (!_atendimentoIniciado) _PendenciaOs.atendimento,
      if (_servicos.isEmpty) _PendenciaOs.servicos,
    ];
    if (pendencias.isNotEmpty) {
      _sinalizarPendencias(pendencias);
      return;
    }

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Enviar para faturamento'),
        content: const Text(
          'A OS vai aberta para o ERP. No app ela fica em faturamento até o faturamento ser concluído.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Enviar'),
          ),
        ],
      ),
    );
    if (confirmar != true || !mounted) return;

    await _salvar(finalizar: true);
  }

  bool get _atendimentoIniciado {
    final iniciada = _status == 'Em andamento' ||
        _status == 'Finalizada' ||
        (_inicioAtendimento != null && _inicioAtendimento!.trim().isNotEmpty);
    return iniciada && _status != 'Pendente';
  }

  bool _pendenciaResolvida(_PendenciaOs p) {
    switch (p) {
      case _PendenciaOs.atendimento:
        return _atendimentoIniciado;
      case _PendenciaOs.servicos:
        return _servicos.isNotEmpty;
    }
  }

  GlobalKey _chavePendencia(_PendenciaOs p) =>
      p == _PendenciaOs.atendimento ? _chaveAtendimento : _chaveServicos;

  String _mensagemPendencia(_PendenciaOs p) {
    switch (p) {
      case _PendenciaOs.atendimento:
        return 'Inicie o atendimento antes de enviar a OS para faturamento.';
      case _PendenciaOs.servicos:
        return 'Informe pelo menos um serviço realizado antes de enviar para faturamento.';
    }
  }

  /// Avisa no rodapé, marca as seções pendentes, rola até a primeira e
  /// destaca-a por alguns segundos. O aviso inline some ao corrigir.
  void _sinalizarPendencias(List<_PendenciaOs> pendencias) {
    final primeira = pendencias.first;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _pendenciasAtivas
        ..clear()
        ..addAll(pendencias);
      _pendenciaDestacada = primeira;
    });
    _destaqueTimer?.cancel();
    _destaqueTimer = Timer(const Duration(milliseconds: 3200), () {
      if (!mounted) return;
      setState(() => _pendenciaDestacada = null);
    });
    final extra = pendencias.length > 1
        ? ' (+${pendencias.length - 1} pendência${pendencias.length > 2 ? 's' : ''})'
        : '';
    _toast('${_mensagemPendencia(primeira)}$extra');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _chavePendencia(primeira).currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
        alignment: 0.08,
      );
    });
  }

  /// Remove avisos de pendências já corrigidas (chamado no build).
  void _limparPendenciasResolvidas() {
    if (_pendenciasAtivas.isEmpty) return;
    _pendenciasAtivas.removeWhere(_pendenciaResolvida);
    if (_pendenciaDestacada != null &&
        !_pendenciasAtivas.contains(_pendenciaDestacada)) {
      _pendenciaDestacada = null;
    }
  }

  String? _avisoPendencia(_PendenciaOs p) =>
      _pendenciasAtivas.contains(p) ? _mensagemPendencia(p) : null;

  Future<void> _adicionarPeca() async {
    final selecionado = await SelecionarProdutoSheet.abrir(
      context,
      titulo: 'Selecionar produto',
      tipo: 'produto',
    );
    if (selecionado == null || !mounted) return;
    await _confirmarInclusaoPeca(selecionado);
  }

  Future<void> _confirmarInclusaoPeca(ProdutoResumo selecionado) async {
    final qtdJa = _pecas
        .where((p) => p.produtoId == selecionado.id)
        .fold<double>(0, (s, p) => s + p.qtd);
    // Disponível do catálogo já desconta o que ESTA OS reservou no ERP. Só vale como
    // reservado o que já foi sincronizado (OS sem pendência de envio).
    final osAtual = _os;
    final qtdJaReservada = (osAtual == null || osAtual.pendingSync)
        ? 0.0
        : osAtual.pecas
            .where((p) => p.produtoId == selecionado.id)
            .fold<double>(0, (s, p) => s + p.qtd);
    final lancamento = await IncluirPecaSheet.abrir(
      context,
      produto: selecionado,
      qtdJaReservadaNaOs: qtdJaReservada,
      qtdJaNaOs: qtdJa,
    );
    if (lancamento == null || !mounted) return;

    setState(() {
      _pecas.add(
        PecaOs(
          produtoId: selecionado.id,
          codigo: selecionado.codigo,
          codigoBarras: selecionado.codigoBarras.isNotEmpty
              ? selecionado.codigoBarras
              : selecionado.codigoBarrasCaixa,
          imei: selecionado.imei,
          descricao: selecionado.descricao,
          preco: lancamento.precoUnitario,
          qtd: lancamento.quantidade,
          desconto: lancamento.desconto,
        ),
      );
    });
  }

  String _fmtMoney(double v) {
    return 'R\$ ${v.toStringAsFixed(2).replaceAll('.', ',')}';
  }

  String _fmtQtd(double v) {
    if (v == v.roundToDouble()) return '${v.toInt()}';
    return v.toStringAsFixed(2).replaceAll('.', ',');
  }

  Future<void> _adicionarServicoRealizado() async {
    final selecionado = await SelecionarProdutoSheet.abrir(
      context,
      titulo: 'Selecionar serviço',
      tipo: 'servico',
    );
    if (selecionado == null || !mounted) return;

    final lancamento = await showDialog<_LancamentoServico>(
      context: context,
      builder: (ctx) => _LancamentoServicoDialog(
        descricao: selecionado.descricao,
        precoInicial: selecionado.preco,
      ),
    );
    if (lancamento == null || !mounted) return;

    setState(() {
      _servicos.add(
        PecaOs(
          produtoId: selecionado.id,
          codigo: selecionado.codigo,
          descricao: selecionado.descricao,
          preco: lancamento.preco,
          qtd: lancamento.qtd,
          desconto: lancamento.desconto,
        ),
      );
    });
  }

  /// Altera o valor unitário (e o desconto) de uma peça já lançada. Só com o parâmetro da
  /// empresa ligado; a quantidade não muda aqui (a conferência de estoque é da inclusão).
  Future<void> _alterarValorPeca(int index) async {
    if (!AppSession.alterarPrecoPeca) return;
    if (index < 0 || index >= _pecas.length) return;
    final item = _pecas[index];
    final lancamento = await showDialog<_LancamentoServico>(
      context: context,
      builder: (ctx) => _LancamentoServicoDialog(
        descricao: item.descricao,
        precoInicial: item.preco,
        qtdInicial: item.qtd,
        descontoInicial: item.desconto,
        titulo: 'Alterar peça',
        confirmarLabel: 'Salvar',
        qtdEditavel: false,
        valorObrigatorio: true,
      ),
    );
    if (lancamento == null || !mounted) return;
    setState(() {
      _pecas[index] = item.copyWith(
        preco: lancamento.preco,
        desconto: lancamento.desconto,
      );
    });
  }

  Future<void> _alterarValorServico(int index) async {
    if (index < 0 || index >= _servicos.length) return;
    final item = _servicos[index];
    final lancamento = await showDialog<_LancamentoServico>(
      context: context,
      builder: (ctx) => _LancamentoServicoDialog(
        descricao: item.descricao,
        precoInicial: item.preco,
        qtdInicial: item.qtd,
        descontoInicial: item.desconto,
        titulo: 'Alterar serviço',
        confirmarLabel: 'Salvar',
      ),
    );
    if (lancamento == null || !mounted) return;
    setState(() {
      _servicos[index] = item.copyWith(
        preco: lancamento.preco,
        qtd: lancamento.qtd,
        desconto: lancamento.desconto,
      );
    });
  }

  String _chaveArquivoAssinatura(String osKey) =>
      osKey.replaceAll(RegExp(r'[^\w\-]+'), '_');

  /// Chaves `l:<uuid>` já são únicas no aparelho. Chaves do servidor (`s:<id>`) podem
  /// repetir entre servidores/empresas/usuários, então ganham subpasta do escopo.
  /// (O escopo que herdou os dados anteriores continua na pasta raiz de sempre.)
  String _subpastaMidia(String osKey) =>
      osKey.startsWith('l:') ? '' : AppDatabase.instance.subpastaEscopo;

  Future<File> _arquivoAssinatura(String osKey) async {
    final dir = await getApplicationDocumentsDirectory();
    final sub = _subpastaMidia(osKey);
    final pasta = Directory(
      sub.isEmpty
          ? p.join(dir.path, 'assinaturas')
          : p.join(dir.path, 'assinaturas', sub),
    );
    if (!await pasta.exists()) {
      await pasta.create(recursive: true);
    }
    return File(p.join(pasta.path, '${_chaveArquivoAssinatura(osKey)}.png'));
  }

  Future<Uint8List?> _lerAssinaturaLocal(String osKey) async {
    try {
      final file = await _arquivoAssinatura(osKey);
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<void> _salvarAssinaturaLocal(String osKey, Uint8List bytes) async {
    final file = await _arquivoAssinatura(osKey);
    await file.writeAsBytes(bytes, flush: true);
    await _marcarNaoSincronizado(file);
  }

  File _marcadorSync(File arquivo) => File('${arquivo.path}.ok');

  Future<bool> _estaSincronizado(File arquivo) async {
    try {
      return await _marcadorSync(arquivo).exists();
    } catch (_) {
      return false;
    }
  }

  Future<void> _marcarNaoSincronizado(File arquivo) async {
    try {
      final m = _marcadorSync(arquivo);
      if (await m.exists()) await m.delete();
    } catch (_) {}
  }

  Future<void> _coletarAssinatura() async {
    final bytes = await AssinaturaPadDialog.show(context);
    if (bytes == null || !mounted) return;
    await _salvarAssinaturaLocal(widget.osKey, bytes);
    if (!mounted) return;
    final file = await _arquivoAssinatura(widget.osKey);
    await _enfileirarArquivo(file, 'assinatura');
    if (!mounted) return;
    setState(() {
      _assinaturaPng = bytes;
      _assinaturaSincronizada = false;
    });
    _toast('Salvo no aparelho — aguardando sincronização.');
    await _tentarEnviarFila();
    if (!mounted) return;
    if (await _estaSincronizado(file)) {
      setState(() => _assinaturaSincronizada = true);
    }
  }

  String _chavePastaFotos(String osKey) =>
      osKey.replaceAll(RegExp(r'[^\w\-]+'), '_');

  Future<Directory> _pastaFotos(String osKey) async {
    final dir = await getApplicationDocumentsDirectory();
    final sub = _subpastaMidia(osKey);
    final pasta = Directory(
      sub.isEmpty
          ? p.join(dir.path, 'fotos_os', _chavePastaFotos(osKey))
          : p.join(dir.path, 'fotos_os', sub, _chavePastaFotos(osKey)),
    );
    if (!await pasta.exists()) {
      await pasta.create(recursive: true);
    }
    return pasta;
  }

  Future<List<File>> _listarFotosLocal(String osKey) async {
    try {
      final pasta = await _pastaFotos(osKey);
      final arquivos = pasta
          .listSync()
          .whereType<File>()
          .where((f) {
            final ext = p.extension(f.path).toLowerCase();
            return ext == '.jpg' ||
                ext == '.jpeg' ||
                ext == '.png' ||
                ext == '.webp';
          })
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

      _fotosSincronizadas.clear();
      for (final f in arquivos) {
        if (await _estaSincronizado(f)) {
          _fotosSincronizadas.add(f.path);
        }
      }

      final assinaturaFile = await _arquivoAssinatura(osKey);
      _assinaturaSincronizada = await _estaSincronizado(assinaturaFile);

      return arquivos;
    } catch (_) {
      return [];
    }
  }

  Future<String?> _uuidDaOs() async {
    final atual = _os?.localUuid;
    if (atual != null && atual.isNotEmpty) return atual;
    final os = await _osService.obterPorKey(widget.osKey);
    final uuid = os?.localUuid;
    if (uuid == null || uuid.isEmpty) return null;
    return uuid;
  }

  Future<void> _enfileirarArquivo(File arquivo, String tipo) async {
    final uuid = await _uuidDaOs();
    if (uuid == null) return;
    await _osService.enfileirarMidia(
      localUuid: uuid,
      serverId: _os?.id,
      tipo: tipo,
      path: arquivo.path,
    );
  }

  Future<void> _tentarEnviarFila() async {
    if (!SyncService.instance.podeTentarErp) return;
    await SyncService.instance.sincronizar(forcePull: false);
    await _recarregarVinculoServidor();
  }

  /// Atualiza id e número oficial sem recriar a OS nem limpar o atendimento em edição.
  Future<void> _recarregarVinculoServidor() async {
    final uuid = _os?.localUuid;
    if (uuid == null || uuid.isEmpty) return;
    final atual = await _osService.obterPorKey('l:$uuid');
    if (!mounted || atual == null) return;
    setState(() => _os = atual);
  }

  Future<void> _sincronizarMidiasPendentes() async {
    await _enfileirarMidiasLocaisPendentes();
    await _tentarEnviarFila();
    if (!mounted) return;
    final fotosSync = <String>{};
    for (final foto in _fotos) {
      if (await _estaSincronizado(foto)) fotosSync.add(foto.path);
    }
    final assinatura = await _arquivoAssinatura(widget.osKey);
    final assinaturaSync = await _estaSincronizado(assinatura);
    if (!mounted) return;
    setState(() {
      _fotosSincronizadas
        ..clear()
        ..addAll(fotosSync);
      _assinaturaSincronizada = assinaturaSync;
    });
  }

  Future<void> _adicionarFoto() async {
    final origem = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Tirar foto'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Escolher da galeria'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (origem == null || !mounted) return;

    try {
      final escolhida = await _imagePicker.pickImage(
        source: origem,
        imageQuality: 85,
        maxWidth: 1920,
      );
      if (escolhida == null || !mounted) return;

      final pasta = await _pastaFotos(widget.osKey);
      final nome =
          '${DateTime.now().millisecondsSinceEpoch}_${_fotos.length + 1}.jpg';
      final destino = File(p.join(pasta.path, nome));
      await File(escolhida.path).copy(destino.path);
      await _enfileirarArquivo(destino, 'foto');
      if (!mounted) return;
      setState(() => _fotos.add(destino));
      _toast('Salvo no aparelho — aguardando sincronização.');
      await _tentarEnviarFila();
      if (!mounted) return;
      if (await _estaSincronizado(destino)) {
        setState(() => _fotosSincronizadas.add(destino.path));
      }
    } catch (_) {
      if (!mounted) return;
      _toast('Não foi possível adicionar a foto.');
    }
  }

  Future<void> _excluirFoto(File foto) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Excluir foto'),
        content: const Text('Deseja remover esta foto da OS?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      if (await foto.exists()) await foto.delete();
      await _marcarNaoSincronizado(foto);
      await _osService.removerMidiaFila(foto.path);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _fotos.removeWhere((f) => f.path == foto.path);
      _fotosSincronizadas.remove(foto.path);
    });
  }

  void _verFoto(File foto) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            InteractiveViewer(
              child: AspectRatio(
                aspectRatio: 3 / 4,
                child: Image.file(foto, fit: BoxFit.contain, cacheWidth: 1600),
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: IconButton(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _verFotoRemota(String url) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            InteractiveViewer(
              child: AspectRatio(
                aspectRatio: 3 / 4,
                child: Image.network(url, fit: BoxFit.contain, cacheWidth: 1600),
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: IconButton(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _abrirWhatsapp(String telefone) async {
    final ok = await WhatsappContato.abrir(telefone);
    if (!ok && mounted) {
      _toast('Não foi possível abrir o WhatsApp.');
    }
  }

  Future<void> _abrirMapa(OrdemServico os) {
    return MapaNavegacao.abrir(context, endereco: os.endereco);
  }

  Future<void> _abrirHistoricoCliente(OrdemServico os) {
    if ((os.clienteId == null || os.clienteId! <= 0) && os.cliente.trim().isEmpty) {
      _toast('Cliente sem identificação para histórico.');
      return Future.value();
    }
    return HistoricoOsSheet.abrir(
      context,
      titulo: 'Histórico do cliente',
      clienteId: os.clienteId,
      clienteNome: os.cliente,
      excluirId: os.id,
    );
  }

  Future<void> _abrirHistoricoEquipamento(OrdemServico os) {
    final eq = _equipamento.text.trim().isNotEmpty
        ? _equipamento.text.trim()
        : os.equipamento;
    final pl = _placa.text.trim().isNotEmpty ? _placa.text.trim() : os.placa;
    if (eq.isEmpty && pl.isEmpty) {
      _toast('Informe equipamento ou placa para o histórico.');
      return Future.value();
    }
    return HistoricoOsSheet.abrir(
      context,
      titulo: 'Histórico do equipamento',
      equipamento: eq,
      placa: pl,
      excluirId: os.id,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_carregando) {
      return Scaffold(
        appBar: AppBar(title: const Text('OS')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (_erro != null || _os == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('OS')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_erro ?? 'OS não encontrada.', textAlign: TextAlign.center),
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: _carregar,
                  child: const Text('Tentar novamente'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    _limparPendenciasResolvidas();
    final os = _os!;
    final corStatus = _corStatus(_status);
    // Faturada, aguardando faturamento, cancelada ou trava fiscal refletida no status.
    final finalizada = _status == 'Finalizada' ||
        _status == 'Em faturamento' ||
        _status == 'Cancelada';

    return PopScope(
      // Sair sem salvar não pode perder o que o técnico digitou: pergunta antes.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final sair = await _podeSair();
        if (!mounted || !sair) return;
        Navigator.of(context).pop();
      },
      child: Theme(
      data: Theme.of(context).copyWith(
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.primaryBlue,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: AppTheme.primaryBlue,
            minimumSize: const Size.fromHeight(40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            side: const BorderSide(color: AppTheme.primaryBlue),
            textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
      ),
      child: Scaffold(
      appBar: AppBar(
        title: Text('OS ${os.numeroExibicao}'),
        actions: [
          if (os.pendingSync)
            const Padding(
              padding: EdgeInsets.only(right: 12),
              child: Icon(Icons.cloud_upload_outlined, color: Color(0xFFFFF7ED)),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            // Column em scroll (não ListView lazy) para o scroll até a
            // pendência sempre achar o contexto da seção.
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_erroSync != null) _avisoErroSync(_erroSync!),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              'OS ${os.numeroExibicao}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: AppTheme.text,
                              ),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: corStatus.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                _status,
                                style: TextStyle(
                                  color: corStatus,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (os.tecnico.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          _Campo(label: 'Técnico', valor: os.tecnico),
                        ],
                        const SizedBox(height: 4),
                        _Campo(label: 'Cliente', valor: os.cliente),
                        const SizedBox(height: 4),
                        _CampoComAcao(
                          label: 'Telefone',
                          valor: os.telefone.isEmpty ? '—' : os.telefone,
                          icone: Icons.chat,
                          corAcao: const Color(0xFF128C7E),
                          acaoLabel: 'WhatsApp',
                          onPressed: () => _abrirWhatsapp(os.telefone),
                        ),
                        const SizedBox(height: 4),
                        _CampoComAcao(
                          label: 'Endereço',
                          valor: os.endereco.isEmpty ? '—' : os.endereco,
                          icone: Icons.map_outlined,
                          acaoLabel: 'Mapa',
                          onPressed: () => _abrirMapa(os),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _abrirHistoricoCliente(os),
                                icon: const Icon(Icons.history, size: 18),
                                label: const Text('Hist. cliente'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _abrirHistoricoEquipamento(os),
                                icon: const Icon(Icons.build_circle_outlined, size: 18),
                                label: const Text('Hist. equip.'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _BlocoEquipamentoExpansivel(
                  aberto: _equipamentoAberto,
                  onToggle: () =>
                      setState(() => _equipamentoAberto = !_equipamentoAberto),
                  resumo: [
                    if (_equipamento.text.trim().isNotEmpty)
                      _equipamento.text.trim(),
                    if (_modelo.text.trim().isNotEmpty) _modelo.text.trim(),
                    if (_placa.text.trim().isNotEmpty) _placa.text.trim(),
                  ].join(' · '),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _equipamento,
                        enabled: !finalizada && !_salvando,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Equipamento / Marca',
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: _modelo,
                              enabled: !finalizada && !_salvando,
                              textCapitalization: TextCapitalization.characters,
                              decoration: const InputDecoration(
                                labelText: 'Modelo',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _ano,
                              enabled: !finalizada && !_salvando,
                              decoration: const InputDecoration(
                                labelText: 'Ano',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: _placa,
                              focusNode: _placaFocus,
                              enabled: !finalizada && !_salvando,
                              textCapitalization: TextCapitalization.characters,
                              textInputAction: TextInputAction.next,
                              onEditingComplete: () => _placaFocus.unfocus(),
                              inputFormatters: [
                                FilteringTextInputFormatter.allow(
                                  RegExp(r'[a-zA-Z0-9]'),
                                ),
                                LengthLimitingTextInputFormatter(7),
                              ],
                              decoration: InputDecoration(
                                labelText: 'Placa',
                                isDense: true,
                                suffixIcon: _consultandoPlaca
                                    ? const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        ),
                                      )
                                    : IconButton(
                                        tooltip: 'Consultar placa',
                                        icon: const Icon(
                                          Icons.search,
                                          size: 20,
                                        ),
                                        onPressed: finalizada ||
                                                _salvando ||
                                                _consultandoPlaca
                                            ? null
                                            : () => unawaited(
                                                  _consultarPlacaPeloBotao(),
                                                ),
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: _km,
                              enabled: !finalizada && !_salvando,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(7),
                              ],
                              decoration: const InputDecoration(
                                labelText: 'KM',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _numeroSerie,
                        enabled: !finalizada && !_salvando,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Nº Série / IMEI',
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _cor,
                              enabled: !finalizada && !_salvando,
                              textCapitalization: TextCapitalization.characters,
                              decoration: const InputDecoration(
                                labelText: 'Cor',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: _chassi,
                              enabled: !finalizada && !_salvando,
                              textCapitalization: TextCapitalization.characters,
                              decoration: const InputDecoration(
                                labelText: 'Chassi',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _descricao2,
                        enabled: !finalizada && !_salvando,
                        maxLines: 2,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Complemento',
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    child: TextField(
                      controller: _problema,
                      enabled: !finalizada && !_salvando,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Problema informado (Defeito)',
                        isDense: true,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  key: _chaveAtendimento,
                  titulo: 'Atendimento',
                  aviso: _avisoPendencia(_PendenciaOs.atendimento),
                  destaque: _pendenciaDestacada == _PendenciaOs.atendimento,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_status == 'Pendente')
                        ElevatedButton.icon(
                          onPressed: (_salvando || finalizada) ? null : _iniciarAtendimento,
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Iniciar atendimento'),
                        )
                      else ...[
                        if (_inicioAtendimento != null &&
                            _inicioAtendimento!.isNotEmpty) ...[
                          Text(
                            'Início: $_inicioAtendimento',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 4),
                        ],
                        Text(
                          _status == 'Finalizada'
                              ? 'Atendimento finalizado.'
                              : (_status == 'Em faturamento'
                                  ? 'Aguardando faturamento no ERP.'
                                  : 'Atendimento em andamento.'),
                          style: const TextStyle(color: AppTheme.muted, fontSize: 13),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  key: _chaveServicos,
                  titulo: 'Serviços realizados',
                  aviso: _avisoPendencia(_PendenciaOs.servicos),
                  destaque: _pendenciaDestacada == _PendenciaOs.servicos,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      OutlinedButton.icon(
                        onPressed: (finalizada || _salvando)
                            ? null
                            : _adicionarServicoRealizado,
                        icon: const Icon(Icons.add),
                        label: const Text('Adicionar serviço'),
                      ),
                      const SizedBox(height: 8),
                      if (_servicos.isEmpty)
                        const Text(
                          'Nenhum serviço realizado adicionado.',
                          style: TextStyle(color: AppTheme.muted, fontSize: 13),
                        )
                      else ...[
                        const Padding(
                          padding: EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 4,
                                child: Text(
                                  'Serviço',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 40,
                                child: Text(
                                  'Qtd',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 72,
                                child: Text(
                                  'Valor',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 64,
                                child: Text(
                                  'Total',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              ),
                              SizedBox(width: 36),
                            ],
                          ),
                        ),
                        ..._servicos.asMap().entries.map((e) {
                          final item = e.value;
                          final total = item.total;
                          final temDesc = item.desconto > 0.009;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 4,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      if (item.codigo.isNotEmpty)
                                        Text(
                                          item.codigo,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: AppTheme.muted,
                                          ),
                                        ),
                                      Text(
                                        item.descricao,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (temDesc)
                                        Text(
                                          'Desc. ${_fmtMoney(item.desconto)}',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Color(0xFFB45309),
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: 40,
                                  child: Text(
                                    _fmtQtd(item.qtd),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 72,
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: finalizada
                                        ? Text(
                                            _fmtMoney(item.preco),
                                            textAlign: TextAlign.right,
                                            style: const TextStyle(fontSize: 12),
                                          )
                                        : InkWell(
                                            onTap: _salvando
                                                ? null
                                                : () => _alterarValorServico(e.key),
                                            child: Text(
                                              _fmtMoney(item.preco),
                                              textAlign: TextAlign.right,
                                              style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                                color: AppTheme.primaryBlue,
                                                decoration: TextDecoration.underline,
                                              ),
                                            ),
                                          ),
                                  ),
                                ),
                                SizedBox(
                                  width: 64,
                                  child: Text(
                                    _fmtMoney(total),
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 36,
                                  child: (!finalizada)
                                      ? IconButton(
                                          tooltip: 'Remover',
                                          visualDensity: VisualDensity.compact,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 32,
                                            minHeight: 32,
                                          ),
                                          onPressed: _salvando
                                              ? null
                                              : () {
                                                  setState(
                                                    () => _servicos.removeAt(e.key),
                                                  );
                                                },
                                          icon: const Icon(Icons.close, size: 18),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ),
                          );
                        }),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  titulo: 'Serviços prestados',
                  child: TextField(
                    controller: _servicoRealizado,
                    minLines: 2,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    textAlignVertical: TextAlignVertical.top,
                    enabled: !finalizada && !_salvando,
                    onChanged: _agendarServicoPrestado,
                    style: const TextStyle(fontSize: 14, height: 1.25),
                    decoration: const InputDecoration(
                      hintText: 'Descreva o que foi realizado no atendimento...',
                      alignLabelWithHint: true,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  titulo: 'Peças / Produtos',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      OutlinedButton.icon(
                        onPressed: (finalizada || _salvando)
                            ? null
                            : _adicionarPeca,
                        icon: const Icon(Icons.add),
                        label: const Text('Adicionar peça'),
                      ),
                      const SizedBox(height: 8),
                      if (_pecas.isEmpty)
                        const Text(
                          'Nenhuma peça/produto adicionada.',
                          style: TextStyle(color: AppTheme.muted, fontSize: 13),
                        )
                      else
                        ..._pecas.asMap().entries.map((e) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: PecaLancadaCard(
                              peca: e.value,
                              qtd: _fmtQtd(e.value.qtd),
                              unitario: _fmtMoney(e.value.preco),
                              total: _fmtMoney(e.value.total),
                              podeExcluir: !finalizada && !_salvando,
                              onAlterar: AppSession.alterarPrecoPeca
                                  ? () => _alterarValorPeca(e.key)
                                  : null,
                              onExcluir: () {
                                setState(() => _pecas.removeAt(e.key));
                              },
                            ),
                          );
                        }),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  titulo: 'Totais',
                  child: _TotaisOsBox(
                    pecas: _pecas,
                    servicos: _servicos,
                    vlDescPecas: os.vlDescPecas,
                    vlDescServicos: os.vlDescServicos,
                    fmtMoney: _fmtMoney,
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  titulo: 'Observações',
                  child: TextField(
                    controller: _observacoes,
                    maxLines: 3,
                    enabled: !finalizada && !_salvando,
                    decoration: const InputDecoration(
                      hintText: 'Observações do atendimento',
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  titulo: 'Fotos',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      OutlinedButton.icon(
                        onPressed:
                            (finalizada || _salvando) ? null : _adicionarFoto,
                        icon: const Icon(Icons.add_a_photo_outlined),
                        label: const Text('+ Adicionar foto'),
                      ),
                      if (_fotosRemotas.isNotEmpty || _fotos.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ..._fotosRemotas.map((url) {
                              return SizedBox(
                                width: 88,
                                height: 88,
                                child: Material(
                                  color: const Color(0xFFF8FAFC),
                                  borderRadius: BorderRadius.circular(8),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () => _verFotoRemota(url),
                                    child: Image.network(
                                      url,
                                      cacheWidth: 300,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, error, stackTrace) =>
                                          const Center(
                                        child: Icon(
                                          Icons.broken_image_outlined,
                                          color: AppTheme.muted,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }),
                            ..._fotos.map((foto) {
                            final sync = _fotosSincronizadas.contains(foto.path);
                            return SizedBox(
                              width: 88,
                              height: 88,
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned.fill(
                                    child: Material(
                                      color: const Color(0xFFF8FAFC),
                                      borderRadius: BorderRadius.circular(8),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        onTap: () => _verFoto(foto),
                                        child: Image.file(
                                          foto,
                                          cacheWidth: 300,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, error, stackTrace) =>
                                              const Center(
                                            child: Icon(
                                              Icons.broken_image_outlined,
                                              color: AppTheme.muted,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    left: 4,
                                    bottom: 4,
                                    child: Icon(
                                      sync
                                          ? Icons.cloud_done_outlined
                                          : Icons.cloud_upload_outlined,
                                      size: 16,
                                      color: sync
                                          ? const Color(0xFF15803D)
                                          : const Color(0xFFB45309),
                                    ),
                                  ),
                                  if (!finalizada)
                                    Positioned(
                                      top: -6,
                                      right: -6,
                                      child: Material(
                                        color: Colors.white,
                                        shape: const CircleBorder(),
                                        elevation: 1,
                                        child: InkWell(
                                          customBorder: const CircleBorder(),
                                          onTap: _salvando
                                              ? null
                                              : () => _excluirFoto(foto),
                                          child: const Padding(
                                            padding: EdgeInsets.all(4),
                                            child: Icon(
                                              Icons.close,
                                              size: 16,
                                              color: Color(0xFFB45309),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                _Bloco(
                  titulo: 'Assinatura',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      OutlinedButton.icon(
                        onPressed: (finalizada || _salvando)
                            ? null
                            : _coletarAssinatura,
                        icon: const Icon(Icons.draw_outlined),
                        label: Text(
                          _assinaturaPng == null && _assinaturaRemotaUrl == null
                              ? 'Coletar assinatura'
                              : 'Refazer assinatura',
                        ),
                      ),
                      if (_assinaturaPng != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          height: 96,
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppTheme.border),
                          ),
                          child: Image.memory(
                            _assinaturaPng!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _assinaturaSincronizada
                              ? 'Assinatura sincronizada'
                              : 'Assinatura local (aguardando envio)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: _assinaturaSincronizada
                                ? const Color(0xFF15803D)
                                : const Color(0xFFB45309),
                          ),
                        ),
                      ] else if (_assinaturaRemotaUrl != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          height: 96,
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppTheme.border),
                          ),
                          child: Image.network(
                            _assinaturaRemotaUrl!,
                            cacheWidth: 800,
                            fit: BoxFit.contain,
                            errorBuilder: (_, error, stackTrace) => const Center(
                              child: Icon(
                                Icons.broken_image_outlined,
                                color: AppTheme.muted,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Assinatura no ERP',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF15803D),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: const BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: AppTheme.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed:
                          (_salvando || finalizada) ? null : () => _salvar(),
                      child: _salvando
                          ? const SizedBox(
                              height: 22,
                              width: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Salvar'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF9A3412),
                        minimumSize: const Size.fromHeight(52),
                        textStyle: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      onPressed: (_salvando || finalizada)
                          ? null
                          : _finalizarOs,
                      child: const Text('Enviar faturamento'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
    ),
    );
  }
}

/// Seção Equipamento/Veículo recolhida por padrão; controllers ficam no State.
class _BlocoEquipamentoExpansivel extends StatelessWidget {
  const _BlocoEquipamentoExpansivel({
    required this.aberto,
    required this.onToggle,
    required this.resumo,
    required this.child,
  });

  final bool aberto;
  final VoidCallback onToggle;
  final String resumo;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Equipamento / Veículo',
                          style: TextStyle(
                            color: AppTheme.primaryBlue,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                        if (!aberto && resumo.trim().isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            resumo,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.muted,
                            ),
                          ),
                        ] else if (!aberto) ...[
                          const SizedBox(height: 2),
                          const Text(
                            'Toque para expandir',
                            style: TextStyle(
                              fontSize: 11,
                              color: AppTheme.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Icon(
                    aberto
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: AppTheme.primaryBlue,
                  ),
                ],
              ),
            ),
          ),
          if (aberto)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: child,
            ),
        ],
      ),
    );
  }
}

/// Pendências obrigatórias validadas ao enviar para faturamento.
enum _PendenciaOs { atendimento, servicos }

class _Bloco extends StatelessWidget {
  const _Bloco({
    super.key,
    required this.titulo,
    required this.child,
    this.aviso,
    this.destaque = false,
  });

  final String titulo;
  final Widget child;

  /// Pendência obrigatória: mostra borda e mensagem enquanto não corrigida.
  final String? aviso;

  /// Destaque visual temporário (brilho) logo após o scroll automático.
  final bool destaque;

  static const _alerta = Color(0xFFDC2626);

  @override
  Widget build(BuildContext context) {
    final comAviso = aviso != null;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        boxShadow: destaque
            ? [
                BoxShadow(
                  color: _alerta.withValues(alpha: 0.35),
                  blurRadius: 14,
                  spreadRadius: 2,
                ),
              ]
            : const [],
      ),
      foregroundDecoration: comAviso
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _alerta, width: destaque ? 2.2 : 1.4),
            )
          : null,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                titulo,
                style: const TextStyle(
                  color: AppTheme.primaryBlue,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 6),
              if (comAviso) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 16,
                        color: _alerta,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          aviso!,
                          style: const TextStyle(
                            color: Color(0xFF991B1B),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _Campo extends StatelessWidget {
  const _Campo({required this.label, required this.valor});

  final String label;
  final String valor;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 128,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppTheme.muted,
              height: 1.2,
            ),
          ),
        ),
        Expanded(
          child: Text(
            valor,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppTheme.text,
              height: 1.2,
            ),
          ),
        ),
      ],
    );
  }
}

class _CampoComAcao extends StatelessWidget {
  const _CampoComAcao({
    required this.label,
    required this.valor,
    required this.icone,
    required this.acaoLabel,
    required this.onPressed,
    this.corAcao = AppTheme.primaryBlue,
  });

  final String label;
  final String valor;
  final IconData icone;
  final String acaoLabel;
  final VoidCallback onPressed;
  final Color corAcao;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _Campo(label: label, valor: valor)),
        const SizedBox(width: 4),
        TextButton.icon(
          onPressed: onPressed,
          icon: Icon(icone, size: 18),
          label: Text(acaoLabel),
          style: TextButton.styleFrom(
            foregroundColor: corAcao,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ],
    );
  }
}

class _LancamentoServico {
  const _LancamentoServico({
    required this.qtd,
    required this.preco,
    this.desconto = 0,
  });

  final double qtd;
  final double preco;
  final double desconto;
}

class _LancamentoServicoDialog extends StatefulWidget {
  const _LancamentoServicoDialog({
    required this.descricao,
    required this.precoInicial,
    this.qtdInicial = 1,
    this.descontoInicial = 0,
    this.titulo = 'Serviço',
    this.confirmarLabel = 'Adicionar',
    this.qtdEditavel = true,
    this.valorObrigatorio = false,
  });

  final bool qtdEditavel;

  /// Peça: valor unitário precisa ser maior que zero (como o ERP exige).
  final bool valorObrigatorio;
  final String descricao;
  final double precoInicial;
  final double qtdInicial;
  final double descontoInicial;
  final String titulo;
  final String confirmarLabel;

  @override
  State<_LancamentoServicoDialog> createState() => _LancamentoServicoDialogState();
}

class _LancamentoServicoDialogState extends State<_LancamentoServicoDialog> {
  late final TextEditingController _qtd;
  late final TextEditingController _valor;
  late final TextEditingController _descPct;
  late final TextEditingController _descValor;
  bool _sincDesc = false;

  @override
  void initState() {
    super.initState();
    _qtd = TextEditingController(text: _formatarNumero(widget.qtdInicial, 3));
    _valor = TextEditingController(text: _formatarNumero(widget.precoInicial, 2));
    final bruto = widget.qtdInicial * widget.precoInicial;
    final pct = bruto > 0 ? widget.descontoInicial / bruto * 100.0 : 0.0;
    _descPct = TextEditingController(text: _formatarNumero(pct, 2));
    _descValor = TextEditingController(text: _formatarNumero(widget.descontoInicial, 2));
  }

  @override
  void dispose() {
    _qtd.dispose();
    _valor.dispose();
    _descPct.dispose();
    _descValor.dispose();
    super.dispose();
  }

  String _formatarNumero(double valor, int casas) {
    if (casas == 3 && valor == valor.roundToDouble()) {
      return '${valor.toInt()}';
    }
    return valor.toStringAsFixed(casas).replaceAll('.', ',');
  }

  double? _lerNumero(String texto) {
    final raw = texto.trim().replaceAll('.', '').replaceAll(',', '.');
    if (raw.isEmpty) return null;
    return double.tryParse(raw);
  }

  double get _qtdNum => (_lerNumero(_qtd.text) ?? 0).clamp(0.001, 999999.0).toDouble();
  double get _precoNum => (_lerNumero(_valor.text) ?? 0).clamp(0.0, 999999999.0).toDouble();
  double get _bruto => _qtdNum * _precoNum;

  double get _desconto {
    final pct = _lerNumero(_descPct.text) ?? 0;
    if (pct > 0) return (_bruto * pct / 100).clamp(0.0, _bruto).toDouble();
    return (_lerNumero(_descValor.text) ?? 0).clamp(0.0, _bruto).toDouble();
  }

  void _syncFromPct() {
    if (_sincDesc) return;
    _sincDesc = true;
    final pct = _lerNumero(_descPct.text) ?? 0;
    _descValor.text = _formatarNumero(pct > 0 ? _bruto * pct / 100 : 0, 2);
    _sincDesc = false;
    setState(() {});
  }

  void _syncFromValor() {
    if (_sincDesc) return;
    _sincDesc = true;
    final valor = _lerNumero(_descValor.text) ?? 0;
    final pct = _bruto > 0 ? valor / _bruto * 100.0 : 0.0;
    _descPct.text = _formatarNumero(pct, 2);
    _sincDesc = false;
    setState(() {});
  }

  void _confirmar() {
    final qtd = _lerNumero(_qtd.text);
    final preco = _lerNumero(_valor.text);
    if (qtd == null || qtd <= 0 || preco == null || preco < 0) return;
    if (widget.valorObrigatorio && preco <= 0) return;
    Navigator.of(context).pop(
      _LancamentoServico(qtd: qtd, preco: preco, desconto: _desconto),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.titulo),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.descricao,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _qtd,
              enabled: widget.qtdEditavel,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Quantidade'),
              onChanged: (_) => _syncFromPct(),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _valor,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Valor',
                prefixText: 'R\$ ',
              ),
              onChanged: (_) => _syncFromPct(),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _descPct,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Desc. %',
                      suffixText: '%',
                    ),
                    onChanged: (_) => _syncFromPct(),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _descValor,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Desc. R\$',
                      prefixText: 'R\$ ',
                    ),
                    onChanged: (_) => _syncFromValor(),
                    onSubmitted: (_) => _confirmar(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Total: R\$ ${(_bruto - _desconto).toStringAsFixed(2).replaceAll('.', ',')}',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _confirmar,
          child: Text(widget.confirmarLabel),
        ),
      ],
    );
  }
}

class _TotaisOsBox extends StatelessWidget {
  const _TotaisOsBox({
    required this.pecas,
    required this.servicos,
    required this.vlDescPecas,
    required this.vlDescServicos,
    required this.fmtMoney,
  });

  final List<PecaOs> pecas;
  final List<PecaOs> servicos;
  final double vlDescPecas;
  final double vlDescServicos;
  final String Function(double) fmtMoney;

  @override
  Widget build(BuildContext context) {
    final t = OsTotais.fromItens(
      pecas: pecas,
      servicos: servicos,
      vlDescPecas: vlDescPecas,
      vlDescServicos: vlDescServicos,
    );

    Widget linha(String label, String valor, {bool destaque = false}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: destaque ? 14 : 13,
                  fontWeight: destaque ? FontWeight.w800 : FontWeight.w600,
                  color: destaque ? AppTheme.text : AppTheme.muted,
                ),
              ),
            ),
            Text(
              valor,
              style: TextStyle(
                fontSize: destaque ? 15 : 13,
                fontWeight: FontWeight.w800,
                color: destaque ? AppTheme.primaryBlue : AppTheme.text,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        linha('Subtotal peças', fmtMoney(t.subtotalPecas)),
        if (t.descontoPecas > 0.009)
          linha('Descontos peças', '- ${fmtMoney(t.descontoPecas)}'),
        linha('Total peças', fmtMoney(t.totalPecas)),
        const SizedBox(height: 4),
        linha('Subtotal serviços', fmtMoney(t.subtotalServicos)),
        if (t.descontoServicos > 0.009)
          linha('Descontos serviços', '- ${fmtMoney(t.descontoServicos)}'),
        linha('Total serviços', fmtMoney(t.totalServicos)),
        const Divider(height: 14),
        linha('Total geral', fmtMoney(t.totalGeral), destaque: true),
      ],
    );
  }
}
