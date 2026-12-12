import 'package:flutter/material.dart';
import 'package:unitec_os_app/config/app_version.dart';
import 'package:unitec_os_app/documents/os_document_actions.dart';
import 'package:unitec_os_app/models/ordem_servico.dart';
import 'package:unitec_os_app/screens/detalhe_os_screen.dart';
import 'package:unitec_os_app/screens/login_screen.dart';
import 'package:unitec_os_app/screens/nova_os_screen.dart';
import 'package:unitec_os_app/services/api_client.dart';
import 'package:unitec_os_app/services/auth_service.dart';
import 'package:unitec_os_app/services/os_service.dart';
import 'package:unitec_os_app/services/sync_service.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/widgets/diag_log_sheet.dart';

class MinhasOsScreen extends StatefulWidget {
  const MinhasOsScreen({super.key});

  static const route = '/minhas-os';

  @override
  State<MinhasOsScreen> createState() => _MinhasOsScreenState();
}

class _MinhasOsScreenState extends State<MinhasOsScreen> {
  final _osService = OsService();
  final _auth = AuthService();
  final _sync = SyncService.instance;

  static const _pageSize = 80;

  String _filtro = 'Todas';
  DateTime _filtroData = DateTime(
    DateTime.now().year,
    DateTime.now().month,
    DateTime.now().day,
  );
  List<OrdemServico> _lista = [];
  Map<String, int> _contagens = {};
  int _totalNoFiltro = 0;
  bool _carregando = true;
  bool _carregandoMais = false;
  String? _erro;
  int _gen = 0;

  bool get _temMais => _lista.length < _totalNoFiltro;

  int _contar(String status) => _contagens[status] ?? 0;

  String get _filtroDataLabel {
    final d = _filtroData.day.toString().padLeft(2, '0');
    final m = _filtroData.month.toString().padLeft(2, '0');
    return '$d/$m/${_filtroData.year}';
  }

  @override
  void initState() {
    super.initState();
    _sync.addListener(_onSyncChanged);
    // Local-first: pinta SQLite na hora; sync em segundo plano (padrão FV).
    _carregarLocal(mostrarSpinner: true);
    // ignore: discarded_futures
    _sync.sincronizarEmBackground();
  }

  @override
  void dispose() {
    _sync.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSyncChanged() {
    if (!mounted) return;
    if (_sync.syncing) {
      // Só atualiza ícone de sync — não remonta a lista nem mostra spinner.
      setState(() {});
      return;
    }
    _carregarLocal(mostrarSpinner: false);
  }

  Future<void> _carregarLocal({bool mostrarSpinner = false}) async {
    final gen = ++_gen;
    if (mostrarSpinner && _lista.isEmpty) {
      setState(() {
        _carregando = true;
        _erro = null;
      });
    }
    try {
      final statusFiltro = _filtro == 'Todas' ? null : _filtro;
      final lista = await _osService.listarMinhasFiltrado(
        dia: _filtroData,
        status: statusFiltro,
        limit: _pageSize,
        offset: 0,
      );
      final contagens = await _osService.contarStatusNoDia(_filtroData);
      final total = await _osService.contarOrdensNoDia(
        _filtroData,
        status: statusFiltro,
      );
      if (!mounted || gen != _gen) return;
      setState(() {
        _lista = lista;
        _contagens = contagens;
        _totalNoFiltro = total;
        _carregando = false;
        _erro = null;
      });
    } on ApiException catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _carregando = false;
        _erro = _lista.isEmpty ? e.message : null;
      });
      if (e.statusCode == 401 && _lista.isEmpty) {
        await _sair();
      }
    } catch (_) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _carregando = false;
        _erro = _lista.isEmpty ? 'Falha ao carregar as OS.' : null;
      });
    }
  }

  Future<void> _carregarMais() async {
    if (_carregandoMais || !_temMais) return;
    setState(() => _carregandoMais = true);
    final gen = _gen;
    try {
      final statusFiltro = _filtro == 'Todas' ? null : _filtro;
      final mais = await _osService.listarMinhasFiltrado(
        dia: _filtroData,
        status: statusFiltro,
        limit: _pageSize,
        offset: _lista.length,
      );
      if (!mounted || gen != _gen) return;
      setState(() {
        _lista = [..._lista, ...mais];
        _carregandoMais = false;
      });
    } catch (_) {
      if (!mounted || gen != _gen) return;
      setState(() => _carregandoMais = false);
    }
  }

  Future<void> _sincronizar() async {
    final result = await _sync.tentarSincronizar();
    await _carregarLocal(mostrarSpinner: false);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result.ok
              ? (result.pending > 0
                  ? 'Sync parcial: ${result.pending} pendente(s).'
                  : 'Sincronizado (${result.pulled} OS).')
              : (result.message ?? 'Falha ao sincronizar.'),
        ),
      ),
    );
  }

  void _aplicarFiltroStatus(String status) {
    setState(() {
      _filtro = _filtro == status ? 'Todas' : status;
    });
    _carregarLocal(mostrarSpinner: false);
  }

  Future<void> _sair() async {
    await _auth.logout();
    if (!mounted) return;
    Navigator.of(context).pushReplacementNamed(LoginScreen.route);
  }

  Future<void> _escolherData() async {
    final escolhida = await showDatePicker(
      context: context,
      initialDate: _filtroData,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (escolhida == null || !mounted) return;
    setState(() {
      _filtroData = DateTime(escolhida.year, escolhida.month, escolhida.day);
    });
    await _carregarLocal(mostrarSpinner: false);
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
      default:
        return AppTheme.muted;
    }
  }

  /// Menu ⋮ — padrão Força de Vendas (bottom sheet).
  void _menuDocumentos(OrdemServico os) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.visibility_outlined, color: AppTheme.primaryBlue),
              title: const Text(
                'Visualizar PDF',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: const Text('Abrir o PDF oficial da OS'),
              onTap: () {
                Navigator.pop(ctx);
                OsDocumentActions.visualizar(context, os);
              },
            ),
            ListTile(
              leading: const Icon(Icons.email_outlined, color: AppTheme.primaryBlue),
              title: const Text(
                'Enviar por e-mail',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(ctx);
                OsDocumentActions.enviarEmail(context, os);
              },
            ),
            ListTile(
              leading: const Icon(Icons.chat_outlined, color: AppTheme.primaryBlue),
              title: const Text(
                'Enviar por WhatsApp',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(ctx);
                OsDocumentActions.enviarWhatsApp(context, os);
              },
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined, color: AppTheme.primaryBlue),
              title: const Text(
                'Compartilhar PDF',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: const Text('WhatsApp, e-mail e outros apps'),
              onTap: () {
                Navigator.pop(ctx);
                OsDocumentActions.compartilhar(context, os);
              },
            ),
            ListTile(
              leading: const Icon(Icons.print_outlined, color: AppTheme.primaryBlue),
              title: const Text(
                'Imprimir',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              onTap: () {
                Navigator.pop(ctx);
                OsDocumentActions.imprimir(context, os);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pending = _sync.pending;
    final online = _sync.online;
    final verificando = _sync.verificando;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Olá, ${AppSession.usuario}'),
            Text(
              'Unitec OS • v${AppVersion.label}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Colors.white70,
              ),
            ),
          ],
        ),
        actions: [
          if (pending > 0)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Center(
                child: Text(
                  '$pending',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: Color(0xFFB45309),
                  ),
                ),
              ),
            ),
          IconButton(
            tooltip: verificando
                ? 'Verificando se o ERP responde'
                : online
                    ? 'Sincronizar'
                    : 'ERP offline — toque para tentar de novo',
            onPressed: _sync.syncing || verificando ? null : _sincronizar,
            icon: _sync.syncing || verificando
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : Icon(online ? Icons.sync : Icons.cloud_off_outlined),
          ),
          IconButton(
            tooltip: 'Atualizar',
            onPressed: _carregando
                ? null
                : () {
                    _carregarLocal(mostrarSpinner: false);
                    // ignore: discarded_futures
                    _sync.sincronizarEmBackground();
                  },
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Log de diagnóstico',
            onPressed: () => mostrarLogDiagnostico(context),
            icon: const Icon(Icons.bug_report_outlined),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.primaryBlue,
        foregroundColor: Colors.white,
        onPressed: () async {
          await Navigator.of(context).pushNamed(NovaOsScreen.route);
          if (mounted) _carregarLocal(mostrarSpinner: false);
        },
        icon: const Icon(Icons.add),
        label: const Text('Nova OS'),
      ),
      body: _carregando && _lista.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _erro != null && _lista.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_erro!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: () {
                            _carregarLocal(mostrarSpinner: true);
                            // ignore: discarded_futures
                            _sync.sincronizarEmBackground();
                          },
                          child: const Text('Tentar novamente'),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    await _carregarLocal(mostrarSpinner: false);
                    await _sync.sincronizarEmBackground();
                    await _carregarLocal(mostrarSpinner: false);
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.metrics.pixels >= n.metrics.maxScrollExtent - 120) {
                        // ignore: discarded_futures
                        _carregarMais();
                      }
                      return false;
                    },
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                      children: [
                        if (!online || verificando || pending > 0)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Material(
                              color: const Color(0xFFFFF7ED),
                              borderRadius: BorderRadius.circular(8),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                child: Text(
                                  verificando
                                      ? 'Verificando se o ERP responde…'
                                      : !online
                                          ? (_sync.semRede
                                              ? 'Sem internet — OS, clientes e produtos do cache local.'
                                              : 'Internet no celular, mas o ERP não respondeu. Trabalho local continua.')
                                          : '$pending alteração(ões) aguardando sync.',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFFB45309),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        Row(
                          children: [
                            Expanded(
                              child: _ResumoCard(
                                titulo: 'Pendentes',
                                valor: _contar('Pendente').toString(),
                                cor: const Color(0xFFB45309),
                                ativo: _filtro == 'Pendente',
                                onTap: () => _aplicarFiltroStatus('Pendente'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _ResumoCard(
                                titulo: 'Em andamento',
                                valor: _contar('Em andamento').toString(),
                                cor: AppTheme.primaryBlue,
                                ativo: _filtro == 'Em andamento',
                                onTap: () =>
                                    _aplicarFiltroStatus('Em andamento'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _ResumoCard(
                                titulo: 'Faturamento',
                                valor: _contar('Em faturamento').toString(),
                                cor: const Color(0xFF9A3412),
                                ativo: _filtro == 'Em faturamento',
                                onTap: () =>
                                    _aplicarFiltroStatus('Em faturamento'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _ResumoCard(
                                titulo: 'Finalizadas',
                                valor: _contar('Finalizada').toString(),
                                cor: const Color(0xFF15803D),
                                ativo: _filtro == 'Finalizada',
                                onTap: () =>
                                    _aplicarFiltroStatus('Finalizada'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Material(
                          color: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: const BorderSide(color: AppTheme.border),
                          ),
                          child: InkWell(
                            onTap: _escolherData,
                            borderRadius: BorderRadius.circular(8),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.calendar_today_outlined,
                                    size: 18,
                                    color: AppTheme.primaryBlue,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    _filtroDataLabel,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.text,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (_lista.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 40),
                            child: Center(
                              child: Text(
                                _sync.syncing
                                    ? 'Nenhuma OS nesta data. Sincronizando…'
                                    : (online
                                        ? 'Nenhuma OS nesta data.'
                                        : 'Nenhuma OS salva neste celular para esta data.'),
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: AppTheme.muted),
                              ),
                            ),
                          )
                        else
                          ..._lista.map((os) {
                            final detalhe = os.equipamento.trim().isNotEmpty
                                ? os.equipamento.trim()
                                : os.servico.trim();
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Card(
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () async {
                                    await Navigator.of(context).pushNamed(
                                      DetalheOsScreen.route,
                                      arguments: os.key,
                                    );
                                    if (mounted) {
                                      _carregarLocal(mostrarSpinner: false);
                                    }
                                  },
                                  child: Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(10, 7, 10, 7),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Wrap(
                                                spacing: 6,
                                                runSpacing: 3,
                                                crossAxisAlignment:
                                                    WrapCrossAlignment.center,
                                                children: [
                                                  Text(
                                                    'OS ${os.numeroExibicao}',
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      fontSize: 13,
                                                      color: AppTheme.text,
                                                    ),
                                                  ),
                                                  if (os.naoEnviada)
                                                    const _EtiquetaSync(
                                                      'Não enviada',
                                                    )
                                                  else if (os
                                                      .sincronizacaoPendente)
                                                    const _EtiquetaSync(
                                                      'Sincronização pendente',
                                                    ),
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 6,
                                                      vertical: 1,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: _corStatus(
                                                              os.status)
                                                          .withValues(
                                                              alpha: 0.12),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              4),
                                                    ),
                                                    child: Text(
                                                      os.status,
                                                      style: TextStyle(
                                                        color: _corStatus(
                                                            os.status),
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        fontSize: 10,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Text(
                                              _horaLista(os.dataHora),
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: AppTheme.muted,
                                              ),
                                            ),
                                            SizedBox(
                                              width: 32,
                                              height: 32,
                                              child: IconButton(
                                                tooltip: 'Opções',
                                                padding: EdgeInsets.zero,
                                                constraints:
                                                    const BoxConstraints(
                                                  minWidth: 32,
                                                  minHeight: 32,
                                                ),
                                                icon: const Icon(
                                                  Icons.more_vert,
                                                  size: 20,
                                                  color: AppTheme.primaryBlue,
                                                ),
                                                onPressed: () =>
                                                    _menuDocumentos(os),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          os.cliente,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                        if (detalhe.isNotEmpty) ...[
                                          const SizedBox(height: 1),
                                          Text(
                                            detalhe,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: AppTheme.muted,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }),
                        if (_carregandoMais)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: Center(
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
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

/// O dia já está no filtro. Na lista mostra só o horário.
String _horaLista(String dataHora) {
  final partes = dataHora.trim().split(RegExp(r'\s+'));
  if (partes.length >= 2 && partes.last.contains(':')) return partes.last;
  return dataHora;
}

/// Indicador de sync — separado da situação operacional da OS.
class _EtiquetaSync extends StatelessWidget {
  const _EtiquetaSync(this.texto);

  final String texto;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEDD5),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: const Color(0xFFFDBA74)),
      ),
      child: Text(
        texto,
        style: const TextStyle(
          color: Color(0xFFC2410C),
          fontWeight: FontWeight.w800,
          fontSize: 10,
        ),
      ),
    );
  }
}

class _ResumoCard extends StatelessWidget {
  const _ResumoCard({
    required this.titulo,
    required this.valor,
    required this.cor,
    required this.ativo,
    required this.onTap,
  });

  final String titulo;
  final String valor;
  final Color cor;
  final bool ativo;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: ativo ? cor : AppTheme.border,
          width: ativo ? 1.6 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          child: Column(
            children: [
              Text(
                valor,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: cor,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                titulo,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
