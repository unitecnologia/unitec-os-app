import 'dart:async';

import 'package:flutter/material.dart';
import 'package:unitec_os_app/services/os_service.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';
import 'package:unitec_os_app/ui/fv_format.dart';

enum ConsultaTipo { clientes, produtos }

/// Consulta leve do catálogo local (sem cadastro/edição).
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

  bool get _isClientes => widget.tipo == ConsultaTipo.clientes;

  @override
  void initState() {
    super.initState();
    _buscar();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _busca.dispose();
    super.dispose();
  }

  void _onChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), _buscar);
  }

  Future<void> _buscar() async {
    setState(() => _carregando = true);
    if (_isClientes) {
      final lista = await _os.buscarClientes(_busca.text);
      if (!mounted) return;
      setState(() {
        _clientes = lista;
        _carregando = false;
      });
      return;
    }
    final lista = await _os.buscarProdutos(_busca.text, tipo: 'todos');
    if (!mounted) return;
    setState(() {
      _produtos = lista;
      _carregando = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: FvBrand.bg,
      appBar: AppBar(
        title: Text(_isClientes ? 'Clientes' : 'Produtos / Consulta'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: TextField(
              controller: _busca,
              onChanged: _onChanged,
              decoration: InputDecoration(
                hintText: _isClientes
                    ? 'Buscar nome, telefone ou documento'
                    : 'Buscar nome, código ou EAN',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(
            child: _carregando
                ? const Center(child: CircularProgressIndicator())
                : (_isClientes ? _listaClientes() : _listaProdutos()),
          ),
        ],
      ),
    );
  }

  Widget _listaClientes() {
    if (_clientes.isEmpty) {
      return const Center(
        child: Text('Nenhum cliente encontrado.', style: TextStyle(color: AppTheme.muted)),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      itemCount: _clientes.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final c = _clientes[i];
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: FvBrand.surfaceCard(radius: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.nome,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              ),
              if (c.telefone.trim().isNotEmpty || c.cpfCnpj.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  [
                    if (c.telefone.trim().isNotEmpty) c.telefone,
                    if (c.cpfCnpj.trim().isNotEmpty) c.cpfCnpj,
                  ].join(' · '),
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _listaProdutos() {
    if (_produtos.isEmpty) {
      return const Center(
        child: Text('Nenhum produto encontrado.', style: TextStyle(color: AppTheme.muted)),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      itemCount: _produtos.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final p = _produtos[i];
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: FvBrand.surfaceCard(radius: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.descricao,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              ),
              const SizedBox(height: 4),
              Text(
                [
                  if (p.codigo.isNotEmpty) 'Cód. ${p.codigo}',
                  if (p.isServico) 'Serviço' else 'Disp. ${fmtEstoque(p.estoqueDisponivel)}',
                  brMoney(p.preco),
                ].join(' · '),
                style: const TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
            ],
          ),
        );
      },
    );
  }
}
