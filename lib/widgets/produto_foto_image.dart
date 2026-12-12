import 'dart:io';

import 'package:flutter/material.dart';
import 'package:unitec_os_app/media/produto_foto_cache.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';

/// Miniatura/imagem de produto: prioriza arquivo local (offline), senão rede.
class ProdutoFotoImage extends StatefulWidget {
  const ProdutoFotoImage({
    super.key,
    this.productId,
    this.networkUrl,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.borderRadius = 12,
    this.placeholderIconSize = 26,
    this.darkPlaceholder = false,
    this.cacheRevision = 0,
  });

  final int? productId;
  final String? networkUrl;
  final double? width;
  final double? height;
  final BoxFit fit;
  final double borderRadius;
  final double placeholderIconSize;
  final bool darkPlaceholder;

  /// Incrementado após [ProdutoFotoCache.ensureCached] no viewer.
  final int cacheRevision;

  @override
  State<ProdutoFotoImage> createState() => _ProdutoFotoImageState();
}

class _ProdutoFotoImageState extends State<ProdutoFotoImage> {
  Future<String?>? _localFuture;

  @override
  void initState() {
    super.initState();
    _localFuture = _resolveLocal();
  }

  @override
  void didUpdateWidget(covariant ProdutoFotoImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.productId != widget.productId ||
        oldWidget.networkUrl != widget.networkUrl ||
        oldWidget.cacheRevision != widget.cacheRevision) {
      _localFuture = _resolveLocal();
    }
  }

  Future<String?> _resolveLocal() async {
    final id = widget.productId;
    if (id == null || id <= 0) return null;
    return ProdutoFotoCache.instance.pathFor(id);
  }

  Widget _placeholder() {
    if (widget.darkPlaceholder) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: Icon(
          Icons.broken_image_outlined,
          color: Colors.white54,
          size: widget.placeholderIconSize,
        ),
      );
    }
    return Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: FvBrand.green.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(widget.borderRadius),
        border: Border.all(color: FvBrand.green.withValues(alpha: 0.2)),
      ),
      child: Icon(
        Icons.inventory_2_outlined,
        color: FvBrand.green,
        size: widget.placeholderIconSize,
      ),
    );
  }

  Widget _loading() {
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: widget.darkPlaceholder ? Colors.white : FvBrand.blue,
          ),
        ),
      ),
    );
  }

  /// Tamanho de decodificação: a miniatura de 48 px não decodifica a foto original de
  /// vários MB. Sem largura/altura (visualizador), limita o lado maior a [_decodificacaoMaxima].
  static const _decodificacaoMaxima = 1600;

  ({int? w, int? h}) _tamanhoDecodificado(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final w = widget.width;
    final h = widget.height;
    if (w != null && w.isFinite && w > 0) return (w: (w * dpr).ceil(), h: null);
    if (h != null && h.isFinite && h > 0) return (w: null, h: (h * dpr).ceil());
    return (w: _decodificacaoMaxima, h: null);
  }

  Widget _fromFile(String path) {
    final tam = _tamanhoDecodificado(context);
    return Image.file(
      File(path),
      width: widget.width,
      height: widget.height,
      cacheWidth: tam.w,
      cacheHeight: tam.h,
      fit: widget.fit,
      errorBuilder: (_, _, _) => _fromNetworkOrPlaceholder(),
    );
  }

  Widget _fromNetworkOrPlaceholder() {
    final url = widget.networkUrl?.trim() ?? '';
    if (url.isEmpty) return _placeholder();
    final tam = _tamanhoDecodificado(context);
    return Image.network(
      url,
      width: widget.width,
      height: widget.height,
      cacheWidth: tam.w,
      cacheHeight: tam.h,
      fit: widget.fit,
      errorBuilder: (_, _, _) => _placeholder(),
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return _loading();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasSource =
        (widget.productId != null && widget.productId! > 0) ||
        (widget.networkUrl?.trim().isNotEmpty ?? false);
    if (!hasSource) return _placeholder();

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: FutureBuilder<String?>(
        future: _localFuture,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            if (widget.networkUrl != null &&
                widget.networkUrl!.trim().isNotEmpty) {
              return _fromNetworkOrPlaceholder();
            }
            return _loading();
          }
          final path = snap.data;
          if (path != null && path.isNotEmpty) return _fromFile(path);
          return _fromNetworkOrPlaceholder();
        },
      ),
    );
  }
}
