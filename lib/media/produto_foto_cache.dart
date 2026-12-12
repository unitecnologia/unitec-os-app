import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:unitec_os_app/data/local/app_database.dart';

/// Cache em disco das fotos de produto (offline quando já baixada).
///
/// A ampliação/listagem prioriza arquivo local. Download sob demanda via
/// [ensureCached] — não baixa o catálogo inteiro na sync.
class ProdutoFotoCache {
  ProdutoFotoCache._();
  static final ProdutoFotoCache instance = ProdutoFotoCache._();

  /// Teto do cache em disco (por escopo) e da foto individual: aparelhos simples têm pouco
  /// armazenamento. Ao passar do teto, as fotos menos usadas são apagadas (baixam de novo
  /// quando abertas).
  static const _limiteBytes = 60 * 1024 * 1024;
  static const _limiteArquivoBytes = 6 * 1024 * 1024;

  Directory? _dir;
  bool _podando = false;
  final _pathMemo = <int, String?>{};
  final _ensureInFlight = <int, Future<String?>>{};

  String? _dirEscopo;

  /// Pasta do escopo atual (servidor + empresa + usuário). O escopo que herdou o cache
  /// anterior à separação continua usando a pasta raiz antiga.
  Future<Directory> _ensureDir() async {
    final sub = AppDatabase.instance.subpastaEscopo;
    if (_dir != null && _dirEscopo == sub) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(
      sub.isEmpty
          ? p.join(docs.path, 'produto_fotos')
          : p.join(docs.path, 'produto_fotos', sub),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _pathMemo.clear();
    _dir = dir;
    _dirEscopo = sub;
    return dir;
  }

  File _metaFile(Directory dir, int productId) =>
      File(p.join(dir.path, '$productId.meta'));

  Future<File?> fileFor(int productId) async {
    final dir = await _ensureDir();
    final cached = _pathMemo[productId];
    if (cached != null) {
      final f = File(cached);
      if (await f.exists()) return f;
      _pathMemo.remove(productId);
    }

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
      if (key == fotoUrlKey) {
        // Marca como usada recentemente (a poda remove as mais antigas primeiro).
        try {
          await existing.setLastModified(DateTime.now());
        } catch (_) {}
        return existing.path;
      }
    }

    try {
      final resp = await http
          .get(Uri.parse(fullUrl))
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
        return existing?.path;
      }
      // Foto gigante não vai para o disco (continua visível pela rede, com decodificação reduzida).
      if (resp.bodyBytes.length > _limiteArquivoBytes) {
        return existing?.path;
      }

      final ext = _extFrom(resp.headers['content-type'], fullUrl);
      await _clearProductFiles(dir, productId);

      final out = File(p.join(dir.path, '$productId.$ext'));
      await out.writeAsBytes(resp.bodyBytes, flush: true);
      await meta.writeAsString(fotoUrlKey, flush: true);
      _pathMemo[productId] = out.path;
      unawaited(_podar(dir, manter: productId));
      return out.path;
    } catch (_) {
      return existing?.path;
    }
  }

  /// Apaga as fotos mais antigas até o cache voltar a ~80% do teto.
  Future<void> _podar(Directory dir, {required int manter}) async {
    if (_podando) return;
    _podando = true;
    try {
      final fotos = <({File arquivo, int bytes, DateTime data, String id})>[];
      var total = 0;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final nome = p.basename(entity.path);
        if (nome.endsWith('.meta')) continue;
        final stat = await entity.stat();
        total += stat.size;
        fotos.add((
          arquivo: entity,
          bytes: stat.size,
          data: stat.modified,
          id: nome.split('.').first,
        ));
      }
      if (total <= _limiteBytes) return;

      fotos.sort((a, b) => a.data.compareTo(b.data));
      final alvo = (_limiteBytes * 0.8).round();
      for (final foto in fotos) {
        if (total <= alvo) break;
        if (foto.id == '$manter') continue;
        try {
          await foto.arquivo.delete();
          final id = int.tryParse(foto.id);
          if (id != null) {
            _pathMemo.remove(id);
            final meta = _metaFile(dir, id);
            if (await meta.exists()) await meta.delete();
          }
          total -= foto.bytes;
        } catch (_) {}
      }
    } catch (_) {
      // Poda é só higiene: nunca atrapalha a exibição da foto.
    } finally {
      _podando = false;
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
