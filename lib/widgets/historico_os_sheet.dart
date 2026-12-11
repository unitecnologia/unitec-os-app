import 'package:flutter/material.dart';
import 'package:unitec_os_app/models/ordem_servico.dart';
import 'package:unitec_os_app/services/os_service.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';

/// Lista compacta de OS anteriores (cliente ou equipamento) — sem tela nova.
class HistoricoOsSheet extends StatefulWidget {
  const HistoricoOsSheet({
    super.key,
    required this.titulo,
    required this.clienteId,
    required this.clienteNome,
    required this.equipamento,
    required this.placa,
    this.excluirId,
  });

  final String titulo;
  final int? clienteId;
  final String clienteNome;
  final String equipamento;
  final String placa;
  final int? excluirId;

  static Future<void> abrir(
    BuildContext context, {
    required String titulo,
    int? clienteId,
    String clienteNome = '',
    String equipamento = '',
    String placa = '',
    int? excluirId,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => HistoricoOsSheet(
        titulo: titulo,
        clienteId: clienteId,
        clienteNome: clienteNome,
        equipamento: equipamento,
        placa: placa,
        excluirId: excluirId,
      ),
    );
  }

  @override
  State<HistoricoOsSheet> createState() => _HistoricoOsSheetState();
}

class _HistoricoOsSheetState extends State<HistoricoOsSheet> {
  final _osService = OsService();
  bool _carregando = true;
  String? _erro;
  List<OrdemServico> _lista = [];

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    setState(() {
      _carregando = true;
      _erro = null;
    });
    try {
      final lista = await _osService.buscarHistorico(
        clienteId: widget.clienteId,
        clienteNome: widget.clienteNome,
        equipamento: widget.equipamento,
        placa: widget.placa,
        excluirId: widget.excluirId,
      );
      if (!mounted) return;
      setState(() {
        _lista = lista;
        _carregando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = 'Falha ao carregar histórico.';
        _carregando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height * 0.72;
    return Container(
      height: h,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.titulo,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _carregando
                  ? const Center(child: CircularProgressIndicator())
                  : _erro != null
                      ? Center(
                          child: Text(
                            _erro!,
                            style: const TextStyle(color: AppTheme.muted),
                          ),
                        )
                      : _lista.isEmpty
                          ? const Center(
                              child: Text(
                                'Nenhuma OS anterior encontrada.',
                                style: TextStyle(color: AppTheme.muted),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                              itemCount: _lista.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 8),
                              itemBuilder: (ctx, i) {
                                final os = _lista[i];
                                return Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAFC),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFFE2E8F0)),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            'OS ${os.numeroExibicao}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              color: FvBrand.blue,
                                            ),
                                          ),
                                          const Spacer(),
                                          Text(
                                            os.status,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: AppTheme.muted,
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (os.dataHora.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          os.dataHora,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.muted,
                                          ),
                                        ),
                                      ],
                                      if (os.equipamento.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          os.equipamento,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                      if (os.placa.isNotEmpty || os.modelo.isNotEmpty) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          [
                                            if (os.placa.isNotEmpty) 'Placa ${os.placa}',
                                            if (os.modelo.isNotEmpty) os.modelo,
                                          ].join(' · '),
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.muted,
                                          ),
                                        ),
                                      ],
                                      if (os.problema.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          os.problema,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
