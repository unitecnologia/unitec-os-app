import 'dart:async';

import 'package:flutter/material.dart';
import 'package:unitec_os_app/media/produto_foto_cache.dart';
import 'package:unitec_os_app/widgets/produto_foto_image.dart';

/// Visualizador em tela cheia com zoom (padrão Força de Vendas).
class ProdutoFotoViewer extends StatefulWidget {
  const ProdutoFotoViewer({
    super.key,
    this.productId,
    this.url,
    this.fotoUrlKey,
    this.titulo,
  });

  final int? productId;
  final String? url;
  final String? fotoUrlKey;
  final String? titulo;

  @override
  State<ProdutoFotoViewer> createState() => _ProdutoFotoViewerState();
}

class _ProdutoFotoViewerState extends State<ProdutoFotoViewer> {
  int _cacheRevision = 0;

  @override
  void initState() {
    super.initState();
    // Baixa/atualiza cache só ao abrir a ampliação (não na listagem).
    unawaited(_prefetchLocal());
  }

  Future<void> _prefetchLocal() async {
    final id = widget.productId;
    final url = widget.url?.trim() ?? '';
    if (id == null || id <= 0 || url.isEmpty) return;
    final path = await ProdutoFotoCache.instance.ensureCached(
      productId: id,
      fullUrl: url,
      fotoUrlKey: widget.fotoUrlKey ?? url,
    );
    if (!mounted || path == null || path.isEmpty) return;
    setState(() => _cacheRevision++);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          widget.titulo ?? 'Foto do produto',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 0.8,
          maxScale: 5,
          child: ProdutoFotoImage(
            productId: widget.productId,
            networkUrl: widget.url,
            fit: BoxFit.contain,
            borderRadius: 0,
            placeholderIconSize: 64,
            darkPlaceholder: true,
            cacheRevision: _cacheRevision,
          ),
        ),
      ),
    );
  }
}

void abrirProdutoFoto(
  BuildContext context, {
  int? productId,
  String? url,
  String? fotoUrlKey,
  String? titulo,
}) {
  final hasUrl = url != null && url.trim().isNotEmpty;
  final hasId = productId != null && productId > 0;
  if (!hasUrl && !hasId) return;

  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ProdutoFotoViewer(
        productId: productId,
        url: url,
        fotoUrlKey: fotoUrlKey,
        titulo: titulo,
      ),
    ),
  );
}
