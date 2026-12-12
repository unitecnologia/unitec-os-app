import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:unitec_os_app/data/local/app_database.dart';

/// Cache em disco dos PDFs oficiais das OS (uso offline).
///
/// - Separado por servidor + empresa + usuário (escopo do banco local).
/// - O ERP é a fonte da permissão: se ele recusar o acesso (401/403/404…), o PDF em cache
///   daquela OS é apagado e não é mais servido.
/// - Limpo no encerramento de sessão recusada/sem "Manter conectado" e podado por idade.
class OsPdfCache {
  OsPdfCache._();

  static const _idadeMaxima = Duration(days: 7);

  static Future<Directory> _raiz() async {
    final dir = await getTemporaryDirectory();
    return Directory(p.join(dir.path, 'os_pdf'));
  }

  static Future<File> arquivo(int serverId) async {
    final raiz = await _raiz();
    final pasta = Directory(p.join(raiz.path, AppDatabase.instance.escopoTag));
    if (!await pasta.exists()) {
      await pasta.create(recursive: true);
    }
    return File(p.join(pasta.path, 'os_$serverId.pdf'));
  }

  /// Bytes em cache (e ainda dentro da validade) ou null.
  static Future<List<int>?> ler(int serverId) async {
    try {
      final f = await arquivo(serverId);
      if (!await f.exists() || await f.length() == 0) return null;
      final idade = DateTime.now().difference(await f.lastModified());
      if (idade > _idadeMaxima) {
        await f.delete();
        return null;
      }
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  static Future<void> gravar(int serverId, List<int> bytes) async {
    final f = await arquivo(serverId);
    await f.writeAsBytes(bytes, flush: true);
  }

  /// O ERP recusou/removeu o acesso a esta OS: o PDF guardado deixa de valer.
  static Future<void> remover(int serverId) async {
    try {
      final f = await arquivo(serverId);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Apaga todos os PDFs em cache (e cópias temporárias de compartilhamento).
  static Future<void> limparTudo() async {
    try {
      final raiz = await _raiz();
      if (await raiz.exists()) await raiz.delete(recursive: true);
    } catch (_) {}
    await _limparTemporariosDeCompartilhamento(Duration.zero);
  }

  /// Remove PDFs vencidos do cache e cópias temporárias antigas.
  static Future<void> podar() async {
    try {
      final raiz = await _raiz();
      if (await raiz.exists()) {
        await for (final e in raiz.list(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          final idade = DateTime.now().difference(await e.lastModified());
          if (idade > _idadeMaxima) {
            try {
              await e.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    await _limparTemporariosDeCompartilhamento(const Duration(days: 1));
  }

  static Future<void> _limparTemporariosDeCompartilhamento(Duration idade) async {
    try {
      final dir = await getTemporaryDirectory();
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final nome = p.basename(e.path);
        if (!nome.startsWith('OS-') || !nome.endsWith('.pdf')) continue;
        if (idade > Duration.zero &&
            DateTime.now().difference(await e.lastModified()) < idade) {
          continue;
        }
        try {
          await e.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }
}
