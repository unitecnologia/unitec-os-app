import 'package:flutter/material.dart';
import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/config/app_version.dart';
import 'package:unitec_os_app/config/erp_url.dart';
import 'package:unitec_os_app/net/discovery.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/theme/app_theme.dart';

/// Configuração do servidor (login): URL manual / túnel, busca na rede local e reconexão.
///
/// A busca só roda quando o usuário toca em "Procurar servidor na rede". O endereço
/// encontrado apenas preenche o campo; a conexão (e a confirmação de troca de servidor,
/// quando houver vínculo) acontece em [onConectar], como no endereço digitado.
class ConfigServidorSheet extends StatefulWidget {
  const ConfigServidorSheet({
    super.key,
    required this.urlCtrl,
    required this.ultimoEndereco,
    required this.carregando,
    required this.onConectar,
    this.onEnderecoDaBusca,
  });

  /// Informa o texto que o campo tinha ANTES de a busca preenchê-lo (ou null quando o
  /// preenchimento deixa de valer). Permite restaurar o campo se a folha for fechada
  /// sem confirmar, para o endereço achado não virar o servidor do login sem o usuário
  /// ter confirmado.
  final void Function(String? textoAnterior)? onEnderecoDaBusca;

  final TextEditingController urlCtrl;

  /// Último endereço do ERP aceito neste aparelho (vazio se não houver).
  final String ultimoEndereco;
  final bool carregando;

  /// Chamado depois de fechar a folha, com `urlCtrl` já preenchido.
  final Future<void> Function() onConectar;

  @override
  State<ConfigServidorSheet> createState() => _ConfigServidorSheetState();
}

class _ConfigServidorSheetState extends State<ConfigServidorSheet> {
  bool _buscando = false;
  bool _cancelar = false;
  String? _progresso;
  double? _fracao;
  String? _erro;
  ServidorEncontrado? _encontrado;

  @override
  void initState() {
    super.initState();
    widget.urlCtrl.addListener(_aoEditarUrl);
  }

  @override
  void dispose() {
    _cancelar = true;
    widget.urlCtrl.removeListener(_aoEditarUrl);
    super.dispose();
  }

  /// Se o usuário editar o endereço depois da busca, o "encontrado" deixa de valer.
  void _aoEditarUrl() {
    final f = _encontrado;
    if (f == null) return;
    if (ErpUrl.normalize(widget.urlCtrl.text) != ErpUrl.normalize(f.url)) {
      widget.onEnderecoDaBusca?.call(null);
      setState(() => _encontrado = null);
    }
  }

  Future<void> _buscarNaRede() async {
    setState(() {
      _buscando = true;
      _cancelar = false;
      _erro = null;
      _encontrado = null;
      _progresso = 'Procurando na rede...';
      _fracao = null;
    });
    try {
      final found = await ServerDiscovery.find(
        cancelado: () => _cancelar || !mounted,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _progresso = 'Procurando na rede... ($done/$total)';
            _fracao = done / total;
          });
        },
      );
      if (!mounted) return;
      if (_cancelar) {
        setState(() {
          _buscando = false;
          _progresso = null;
          _fracao = null;
        });
        return;
      }
      if (found == null) {
        setState(() {
          _buscando = false;
          _progresso = null;
          _fracao = null;
          _erro = 'Servidor não encontrado na rede. Verifique o Wi-Fi ou digite o endereço.';
        });
        return;
      }
      // Só preenche o campo: não grava nem troca o servidor configurado.
      widget.onEnderecoDaBusca?.call(widget.urlCtrl.text);
      widget.urlCtrl.removeListener(_aoEditarUrl);
      widget.urlCtrl.text = found.url;
      widget.urlCtrl.addListener(_aoEditarUrl);
      setState(() {
        _buscando = false;
        _progresso = null;
        _fracao = null;
        _encontrado = found;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _buscando = false;
        _progresso = null;
        _fracao = null;
        _erro = 'Falha na busca. Digite o endereço manualmente.';
      });
    }
  }

  Future<void> _conectar() async {
    Navigator.of(context).pop();
    await widget.onConectar();
  }

  Future<void> _reconectar() async {
    widget.urlCtrl.text = widget.ultimoEndereco;
    await _conectar();
  }

  /// Aviso sobre a identidade do servidor encontrado × o vinculado ao aparelho.
  String? _avisoServidor(ServidorEncontrado f) {
    final vinculado = (AppSession.serverUid ?? '').trim();
    final uid = (f.serverUid ?? '').trim();
    if (vinculado.isEmpty || uid.isEmpty) return null;
    return vinculado == uid
        ? 'Mesmo servidor deste aparelho.'
        : 'Atenção: é um servidor DIFERENTE do vinculado a este aparelho.';
  }

  @override
  Widget build(BuildContext context) {
    final ocupado = widget.carregando || _buscando;
    final ultimo = widget.ultimoEndereco;
    final found = _encontrado;
    final aviso = found == null ? null : _avisoServidor(found);

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Configuração do servidor',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppTheme.text,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: widget.urlCtrl,
              enabled: !ocupado,
              decoration: const InputDecoration(
                labelText: 'URL do ERP',
                hintText: 'https://loja.unierp.uk',
                prefixIcon: Icon(Icons.dns_outlined),
                helperText: 'Túnel Cloudflare / unierp.uk: só HTTPS, sem :8000.\n'
                    'Rede local: http://192.168.0.10:8765\n'
                    'Ex.: https://minimercadoayalamatriz.unierp.uk',
              ),
              keyboardType: TextInputType.url,
              onSubmitted: (_) => _conectar(),
            ),
            const SizedBox(height: 8),
            Text(
              'Conectando em: ${ApiConfig.erpBaseUrl}',
              style: const TextStyle(fontSize: 12, color: AppTheme.muted),
            ),
            const SizedBox(height: 6),
            Text(
              'Versão ${AppVersion.label}',
              style: const TextStyle(fontSize: 12, color: AppTheme.muted),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: ocupado ? null : _buscarNaRede,
              icon: _buscando
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.wifi_find),
              label: Text(_buscando ? 'Procurando...' : 'Procurar servidor na rede'),
            ),
            if (_buscando) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: _fracao),
              const SizedBox(height: 6),
              Text(
                _progresso ?? 'Procurando na rede...',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
              TextButton(
                onPressed: () => setState(() => _cancelar = true),
                child: const Text('Cancelar busca'),
              ),
            ],
            if (_erro != null) ...[
              const SizedBox(height: 8),
              Text(
                _erro!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.red),
              ),
            ],
            if (found != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Servidor encontrado',
                      style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.text),
                    ),
                    const SizedBox(height: 2),
                    Text(found.url, style: const TextStyle(color: AppTheme.text)),
                    if (aviso != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        aviso,
                        style: TextStyle(
                          fontSize: 12,
                          color: aviso.startsWith('Atenção')
                              ? Colors.deepOrange
                              : AppTheme.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (found != null)
              FilledButton.icon(
                onPressed: ocupado ? null : _conectar,
                icon: const Icon(Icons.check),
                label: const Text('Conectar neste endereço'),
              )
            else
              OutlinedButton.icon(
                onPressed: ocupado ? null : _conectar,
                icon: const Icon(Icons.sync),
                label: const Text('Conectar / atualizar aparelho'),
              ),
            if (ultimo.isNotEmpty) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: ocupado ? null : _reconectar,
                icon: const Icon(Icons.replay),
                label: Text(
                  'Reconectar (${ultimo.replaceFirst(RegExp(r'^https?://'), '')})',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
