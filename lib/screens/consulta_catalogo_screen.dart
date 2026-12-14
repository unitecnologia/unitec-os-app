import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/screens/nova_os_screen.dart';
import 'package:unitec_os_app/services/os_service.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';
import 'package:unitec_os_app/ui/fv_format.dart';
import 'package:unitec_os_app/widgets/barcode_scan_page.dart';
import 'package:unitec_os_app/widgets/estoque_linha_grid.dart';
import 'package:unitec_os_app/widgets/produto_foto_image.dart';
import 'package:unitec_os_app/widgets/produto_foto_viewer.dart';
import 'package:unitec_os_app/widgets/produto_list_card.dart';
import 'package:url_launcher/url_launcher.dart';

enum ConsultaTipo { clientes, produtos }

/// Consulta do catálogo local (padrão visual FV — Clientes / Produtos).
class ConsultaCatalogoScreen extends StatefulWidget {
  const ConsultaCatalogoScreen({super.key, required this.tipo});

  final ConsultaTipo tipo;

  @override
  State<ConsultaCatalogoScreen> createState() => _ConsultaCatalogoScreenState();
}

class _ConsultaCatalogoScreenState extends State<ConsultaCatalogoScreen> {
  final _os = OsService();
  final _busca = TextEditingController();
  Timer? _debounce;
  bool _carregando = true;
  List<ClienteResumo> _clientes = [];
  List<ProdutoResumo> _produtos = [];
  List<String> _grupos = [];
  String? _grupoSel;

  bool get _isClientes => widget.tipo == ConsultaTipo.clientes;

  @override
  void initState() {
    super.initState();
    if (!_isClientes) {
      unawaited(_carregarGrupos());
    }
    _buscar();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _busca.dispose();
    super.dispose();
  }

  Future<void> _carregarGrupos() async {
    final nomes = await _os.buscarGrupos();
    if (!mounted) return;
    setState(() {
      _grupos = nomes;
      if (_grupoSel != null && !_grupos.contains(_grupoSel)) {
        _grupoSel = null;
      }
    });
  }

  void _onChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), _buscar);
  }

  Future<void> _buscar() async {
    setState(() => _carregando = true);
    if (_isClientes) {
      final lista = await _os.buscarClientes(_busca.text, limit: 200);
      if (!mounted) return;
      setState(() {
        _clientes = lista;
        _carregando = false;
      });
      return;
    }
    final lista = await _os.buscarProdutos(
      _busca.text,
      tipo: 'todos',
      grupo: _grupoSel,
      limit: 200,
    );
    if (!mounted) return;
    setState(() {
      _produtos = lista;
      _carregando = false;
    });
  }

  Future<void> _escanear() async {
    final codigo = await BarcodeScanPage.abrir(context);
    if (!mounted || codigo == null || codigo.isEmpty) return;
    _busca.text = codigo;
    await _buscar();
  }

  Widget _chip(String label, bool sel, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: sel,
        onSelected: (_) => onTap(),
        selectedColor: FvBrand.blue,
        labelStyle: TextStyle(
          color: sel ? Colors.white : Colors.black87,
          fontWeight: FontWeight.w600,
          fontSize: 12.5,
        ),
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isClientes) {
      return _buildClientes();
    }
    return _buildProdutos();
  }

  // ─── Clientes (padrão FV) ───────────────────────────────────────────

  Widget _buildClientes() {
    return Scaffold(
      backgroundColor: FvBrand.bg,
      appBar: AppBar(
        title: const Text('Clientes'),
        backgroundColor: FvBrand.blue,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
            child: TextField(
              controller: _busca,
              style: const TextStyle(fontSize: 14),
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                TextInputFormatter.withFunction((old, neu) {
                  return neu.copyWith(text: neu.text.toUpperCase());
                }),
              ],
              decoration: InputDecoration(
                hintText: 'Buscar por nome, telefone ou CPF/CNPJ',
                hintStyle: const TextStyle(fontSize: 13.5),
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
              ),
              onChanged: _onChanged,
            ),
          ),
          Expanded(
            child: _carregando
                ? const Center(child: CircularProgressIndicator())
                : _clientes.isEmpty
                    ? const Center(
                        child: Text(
                          'Nenhum cliente encontrado.',
                          style: TextStyle(color: AppTheme.muted),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                        itemCount: _clientes.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 5),
                        itemBuilder: (_, i) => _cardCliente(_clientes[i]),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _cardCliente(ClienteResumo c) {
    final cidade = c.cidadeUf;
    final temMapa = c.enderecoLista.isNotEmpty;

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _detalheCliente(c),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 5, 2, 5),
          child: Row(
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: FvBrand.blue.withValues(alpha: 0.12),
                child: const Icon(Icons.person, size: 16, color: FvBrand.blue),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.nome,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text.rich(
                      TextSpan(
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontSize: 11.5,
                          height: 1.2,
                        ),
                        children: [
                          if (cidade.isNotEmpty) TextSpan(text: cidade),
                          if (c.cpfCnpj.trim().isNotEmpty) ...[
                            if (cidade.isNotEmpty) const TextSpan(text: ' · '),
                            TextSpan(text: c.cpfCnpj),
                          ],
                          if (c.telefone.trim().isNotEmpty) ...[
                            if (cidade.isNotEmpty ||
                                c.cpfCnpj.trim().isNotEmpty)
                              const TextSpan(text: ' · '),
                            TextSpan(text: c.telefone),
                          ],
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: temMapa ? 'Abrir no mapa' : 'Sem endereço',
                onPressed: temMapa ? () => _abrirMapa(c) : null,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                icon: Icon(
                  Icons.map_outlined,
                  size: 20,
                  color: temMapa ? FvBrand.blue : Colors.black26,
                ),
              ),
              IconButton(
                tooltip: 'Nova OS para este cliente',
                onPressed: () => _novaOsParaCliente(c),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                icon: const Icon(
                  Icons.assignment_add,
                  size: 20,
                  color: FvBrand.green,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Abre a Nova OS (mesma tela/fluxo de criação) já com o cliente selecionado.
  void _novaOsParaCliente(ClienteResumo c) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NovaOsScreen(clienteInicial: c),
      ),
    );
  }

  void _detalheCliente(ClienteResumo c) {
    final whats = _digitosWhatsApp(c.telefone);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetCtx) {
        final endereco = [
          c.endereco,
          c.numero,
          c.bairro,
        ].where((e) => e.trim().isNotEmpty).join(', ');
        final cidade = c.cidadeUf;

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFCBD5E1),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                Text(
                  c.nome,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (c.fantasia.trim().isNotEmpty)
                  Text(
                    c.fantasia,
                    style: const TextStyle(color: Colors.black54, fontSize: 13),
                  ),
                const Divider(height: 20),
                _linhaCliente(
                  Icons.assignment_ind_outlined,
                  'CPF/CNPJ',
                  c.cpfCnpj.trim().isEmpty ? '—' : c.cpfCnpj,
                ),
                _linhaCliente(
                  Icons.location_on_outlined,
                  'Endereço',
                  endereco.isEmpty ? '—' : endereco,
                ),
                _linhaCliente(
                  Icons.location_city_outlined,
                  'Cidade',
                  cidade.isEmpty ? '—' : cidade,
                ),
                _linhaCliente(
                  Icons.phone_outlined,
                  'Telefone',
                  c.telefone.trim().isEmpty ? '—' : c.telefone,
                ),
                _linhaCliente(
                  Icons.email_outlined,
                  'E-mail',
                  c.email.trim().isEmpty ? '—' : c.email,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: c.enderecoLista.isEmpty
                            ? null
                            : () {
                                Navigator.pop(sheetCtx);
                                _abrirMapa(c);
                              },
                        icon: const Icon(Icons.map_outlined, size: 18),
                        label: const Text('Mapa'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: FvBrand.blue,
                          minimumSize: const Size.fromHeight(44),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: whats == null
                            ? null
                            : () {
                                Navigator.pop(sheetCtx);
                                _abrirWhatsApp(whats);
                              },
                        icon: const Icon(Icons.chat, size: 18),
                        label: const Text('WhatsApp'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF25D366),
                          minimumSize: const Size.fromHeight(44),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _linhaCliente(IconData icon, String label, String valor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: FvBrand.blue),
          const SizedBox(width: 10),
          Text(
            '$label: ',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
          ),
          Expanded(child: Text(valor, style: const TextStyle(fontSize: 13.5))),
        ],
      ),
    );
  }

  Future<void> _abrirMapa(ClienteResumo c) async {
    final endereco = c.enderecoLista;
    if (endereco.isEmpty) {
      _snack('Cliente sem endereço cadastrado.');
      return;
    }

    final escolha = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFCBD5E1),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const Text(
                'Abrir no mapa',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
              const SizedBox(height: 4),
              Text(
                endereco,
                style: const TextStyle(color: Colors.black54, fontSize: 13),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE8F0FE),
                  child: Icon(Icons.map_outlined, color: FvBrand.blue),
                ),
                title: const Text('Google Maps'),
                onTap: () => Navigator.pop(ctx, 'google'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE3F2FD),
                  child: Icon(
                    Icons.navigation_outlined,
                    color: Color(0xFF33CCFF),
                  ),
                ),
                title: const Text('Waze'),
                onTap: () => Navigator.pop(ctx, 'waze'),
              ),
            ],
          ),
        ),
      ),
    );

    if (escolha == null || !mounted) return;
    final uri = escolha == 'waze'
        ? Uri.parse(
            'https://waze.com/ul?q=${Uri.encodeComponent(endereco)}&navigate=yes',
          )
        : Uri.parse(
            'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(endereco)}',
          );
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      _snack('Não foi possível abrir o aplicativo de mapas.');
    }
  }

  String? _digitosWhatsApp(String raw) {
    var d = raw.replaceAll(RegExp(r'\D'), '');
    if (d.length < 10) return null;
    if (d.length == 10 || d.length == 11) d = '55$d';
    return d;
  }

  Future<void> _abrirWhatsApp(String digits) async {
    final uri = Uri.parse('https://wa.me/$digits');
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      _snack('Não foi possível abrir o WhatsApp.');
    }
  }

  // ─── Produtos (padrão FV) ───────────────────────────────────────────

  Widget _buildProdutos() {
    final estoque = (AppSession.estoqueNome ?? '').trim();
    final estoqueLabel =
        estoque.isEmpty ? 'Estoque não definido' : estoque;

    return Scaffold(
      backgroundColor: FvBrand.bg,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Produtos / Consulta'),
            const SizedBox(height: 1),
            Row(
              children: [
                Icon(
                  Icons.inventory_2_outlined,
                  size: 12,
                  color: estoque.isEmpty ? Colors.white54 : Colors.white70,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    estoqueLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: estoque.isEmpty ? Colors.white54 : Colors.white70,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        backgroundColor: FvBrand.blue,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            decoration: const BoxDecoration(
              color: FvBrand.blue,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(18)),
            ),
            child: TextField(
              controller: _busca,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                TextInputFormatter.withFunction((old, neu) {
                  return neu.copyWith(text: neu.text.toUpperCase());
                }),
              ],
              decoration: InputDecoration(
                hintText: 'Buscar por descrição, código ou EAN',
                prefixIcon: const Icon(Icons.search, color: FvBrand.blue),
                suffixIcon: IconButton(
                  tooltip: 'Escanear código de barras',
                  onPressed: _escanear,
                  icon: const Icon(
                    Icons.qr_code_scanner,
                    color: FvBrand.blue,
                  ),
                ),
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: _onChanged,
            ),
          ),
          if (_grupos.isNotEmpty)
            Container(
              width: double.infinity,
              color: FvBrand.bg,
              padding: const EdgeInsets.fromLTRB(0, 10, 0, 4),
              child: SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    _chip('Todos', _grupoSel == null, () {
                      setState(() => _grupoSel = null);
                      _buscar();
                    }),
                    for (final g in _grupos)
                      _chip(g, _grupoSel == g, () {
                        setState(() => _grupoSel = g);
                        _buscar();
                      }),
                  ],
                ),
              ),
            ),
          Expanded(
            child: _carregando
                ? const Center(child: CircularProgressIndicator())
                : _produtos.isEmpty
                    ? const Center(
                        child: Text(
                          'Nenhum produto encontrado.',
                          style: TextStyle(color: AppTheme.muted),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
                        itemCount: _produtos.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (_, i) {
                          final p = _produtos[i];
                          return ProdutoListCard(
                            produto: p,
                            onTap: () => _detalheProduto(p),
                            onFotoTap: () => _abrirFoto(p),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  void _abrirFoto(ProdutoResumo p) {
    final url = produtoFotoUrlCompleta(ApiConfig.erpBaseUrl, p.fotoUrl);
    if (url == null && p.id <= 0) return;
    abrirProdutoFoto(
      context,
      productId: p.id,
      url: url,
      fotoUrlKey: p.fotoUrl,
      titulo: p.descricao,
    );
  }

  void _detalheProduto(ProdutoResumo p) {
    final url = produtoFotoUrlCompleta(ApiConfig.erpBaseUrl, p.fotoUrl);
    final temFoto = url != null;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFCBD5E1),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (temFoto) ...[
                Center(
                  child: GestureDetector(
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _abrirFoto(p);
                    },
                    child: Container(
                      width: double.infinity,
                      height: 160,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: ProdutoFotoImage(
                        productId: p.id,
                        networkUrl: url,
                        height: 160,
                        fit: BoxFit.contain,
                        borderRadius: 14,
                        placeholderIconSize: 40,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],
              Text(
                p.descricao,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                [
                  if (p.codigo.isNotEmpty) 'Cód. ${p.codigo}',
                  if (p.grupo.isNotEmpty) p.grupo,
                  if (p.isServico) 'Serviço',
                ].join('  •  '),
                style: const TextStyle(color: Colors.black54),
              ),
              const SizedBox(height: 16),
              if (!p.isServico) ...[
                EstoquePainel(produto: p),
                const SizedBox(height: 14),
              ],
              const Divider(height: 1),
              const SizedBox(height: 10),
              _linhaPreco('Preço', brMoney(p.preco), FvBrand.precoVarejo),
            ],
          ),
        ),
      ),
    );
  }

  Widget _linhaPreco(String label, String valor, Color cor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF475569),
              ),
            ),
          ),
          Text(
            valor,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: cor,
            ),
          ),
        ],
      ),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
      );
  }
}
