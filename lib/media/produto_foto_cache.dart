import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Cache em disco das fotos de produto (offline quando já baixada).
///
/// A ampliação/listagem prioriza arquivo local. Download sob demanda via
/// [ensureCached] — não baixa o catálogo inteiro na sync.
class ProdutoFotoCache {
  ProdutoFotoCache._();
  static final ProdutoFotoCache instance = ProdutoFotoCache._();

  Directory? _dir;
  final _pathMemo = <int, String?>{};
  final _ensureInFlight = <int, Future<String?>>{};

  Future<Directory> _ensureDir() async {
    if (_dir != null) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'produto_fotos'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _dir = dir;
    return dir;
  }

  File _metaFile(Directory dir, int productId) =>
      File(p.join(dir.path, '$productId.meta'));

  Future<File?> fileFor(int productId) async {
    final cached = _pathMemo[productId];
    if (cached != null) {
      final f = File(cached);
      if (await f.exists()) return f;
      _pathMemo.remove(productId);
    }

    final dir = await _ensureDir();
    for (final ext in const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'img']) {
      final f = File(p.join(dir.path, '$productId.$ext'));
      if (await f.exists() && await f.length() > 0) {
        _pathMemo[productId] = f.path;
        return f;
      }
    }
    return null;
  }

  Future<String?> pathFor(int productId) async {
    final f = await fileFor(productId);
    return f?.path;
  }

  /// Garante arquivo local para [productId] (baixa só se necessário).
  /// Usado ao abrir a foto ampliada — não na listagem.
  Future<String?> ensureCached({
    required int productId,
    required String fullUrl,
    String? fotoUrlKey,
  }) {
    if (productId <= 0 || fullUrl.trim().isEmpty) {
      return Future<String?>.value(null);
    }
    final existing = _ensureInFlight[productId];
    if (existing != null) return existing;

    final future = _ensureOne(
      productId: productId,
      fullUrl: fullUrl.trim(),
      fotoUrlKey: (fotoUrlKey ?? fullUrl).trim(),
    );
    _ensureInFlight[productId] = future;
    return future.whenComplete(() => _ensureInFlight.remove(productId));
  }

  Future<String?> _ensureOne({
    required int productId,
    required String fullUrl,
    required String fotoUrlKey,
  }) async {
    final dir = await _ensureDir();
    final meta = _metaFile(dir, productId);
    final existing = await fileFor(productId);
    if (existing != null && await meta.exists()) {
      final key = (await meta.readAsString()).trim();
      if (key == fotoUrlKey) return existing.path;
    }

    try {
      final resp = await http
          .get(Uri.parse(fullUrl))
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
        return existing?.path;
      }

      final ext = _extFrom(resp.headers['content-type'], fullUrl);
      await _clearProductFiles(dir, productId);

      final out = File(p.join(dir.path, '$productId.$ext'));
      await out.writeAsBytes(resp.bodyBytes, flush: true);
      await meta.writeAsString(fotoUrlKey, flush: true);
      _pathMemo[productId] = out.path;
      return out.path;
    } catch (_) {
      return existing?.path;
    }
  }

  Future<void> _clearProductFiles(Directory dir, int productId) async {
    _pathMemo.remove(productId);
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name == '$productId.meta' ||
          (name.startsWith('$productId.') && !name.endsWith('.meta'))) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  }

  String _extFrom(String? contentType, String url) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('png')) return 'png';
    if (ct.contains('webp')) return 'webp';
    if (ct.contains('gif')) return 'gif';
    if (ct.contains('jpeg') || ct.contains('jpg')) return 'jpg';

    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    if (path.endsWith('.png')) return 'png';
    if (path.endsWith('.webp')) return 'webp';
    if (path.endsWith('.gif')) return 'gif';
    return 'jpg';
  }
}
