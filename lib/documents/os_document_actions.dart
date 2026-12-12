import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:unitec_os_app/documents/os_pdf_cache.dart';
import 'package:unitec_os_app/models/ordem_servico.dart';
import 'package:unitec_os_app/services/api_client.dart';
import 'package:unitec_os_app/services/sync_service.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/theme/app_theme.dart';

/// Ações de PDF da OS (modelo oficial do ERP via API Unitec OS).
/// Padrão de compartilhamento alinhado ao Força de Vendas.
class OsDocumentActions {
  OsDocumentActions._();

  static final _client = ApiClient();

  static String _fileName(OrdemServico os) {
    final n = os.numeroExibicao.replaceAll(RegExp(r'[^\w\-]+'), '_');
    return 'OS-$n.pdf';
  }

  static String mensagemPadrao(OrdemServico os) {
    final n = os.numeroExibicao.trim();
    final cliente = os.cliente.trim();
    if (n.isNotEmpty && cliente.isNotEmpty) {
      return 'Segue Ordem de Serviço nº $n ($cliente).';
    }
    if (n.isNotEmpty) return 'Segue Ordem de Serviço nº $n.';
    return 'Segue Ordem de Serviço.';
  }

  static String assuntoEmail(OrdemServico os) {
    final n = os.numeroExibicao.trim();
    return n.isEmpty ? 'ORDEM DE SERVICO' : 'ORDEM DE SERVICO N.$n';
  }

  /// Obtém bytes do PDF oficial. O cache só serve quando o ERP está inalcançável:
  /// qualquer resposta do ERP (permissão negada, OS removida, sessão recusada) apaga o
  /// PDF guardado dessa OS.
  static Future<Uint8List> _obterPdfBytes(OrdemServico os) async {
    final id = os.id;
    if (id == null || id <= 0) {
      throw ApiException(
        'OS ainda não sincronizada. Sincronize para gerar o PDF oficial.',
      );
    }

    // Sem sessão ativa o cache não é entregue.
    if (!AppSession.isLoggedIn) {
      await OsPdfCache.remover(id);
      throw ApiException('Sessão expirada. Faça login novamente.');
    }

    final online = SyncService.instance.podeTentarErp;

    if (online) {
      try {
        final bytes = await _client.getBytes(
          '/ordens/$id/pdf',
          timeout: const Duration(seconds: 90),
        );
        try {
          await OsPdfCache.gravar(id, bytes);
          unawaited(OsPdfCache.podar());
        } catch (_) {}
        return bytes;
      } on ApiException catch (e) {
        if (e.isOffline || e.isTransitorio) {
          // ERP/rede indisponível: o PDF em cache continua sendo a melhor resposta.
          final guardado = await OsPdfCache.ler(id);
          if (guardado != null) return Uint8List.fromList(guardado);
        } else {
          // O ERP respondeu recusando/removendo: o PDF guardado deixa de valer.
          await OsPdfCache.remover(id);
        }
        rethrow;
      }
    }

    final guardado = await OsPdfCache.ler(id);
    if (guardado != null) return Uint8List.fromList(guardado);
    throw ApiException(
      'Sem conexão com o ERP e sem PDF em cache. Conecte-se para gerar.',
    );
  }

  static Future<File> _writeTempPdf(OrdemServico os, Uint8List bytes) async {
    final dir = await getTemporaryDirectory();
    final file = File(p.join(dir.path, _fileName(os)));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  static Rect? _shareOrigin(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  static Future<void> _sharePdfFile(
    BuildContext context, {
    required File file,
    required String fileName,
    required String text,
    required String subject,
  }) async {
    if (!await file.exists() || await file.length() == 0) {
      _snack(context, 'Não foi possível obter o PDF.');
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'application/pdf', name: fileName)],
        text: text,
        subject: subject,
        sharePositionOrigin: _shareOrigin(context),
      ),
    );
  }

  static Future<T?> _comLoading<T>(
    BuildContext context,
    Future<T> Function() job,
  ) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: Card(
          child: Padding(
            padding: EdgeInsets.all(20),
            child: SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
          ),
        ),
      ),
    );
    try {
      return await job();
    } finally {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }

  static Future<void> visualizar(BuildContext context, OrdemServico os) async {
    try {
      final bytes = await _comLoading(context, () => _obterPdfBytes(os));
      if (!context.mounted || bytes == null) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _OsPdfViewerPage(
            titulo: 'OS ${os.numeroExibicao}',
            bytes: bytes,
          ),
        ),
      );
    } on ApiException catch (e) {
      _snack(context, e.message);
    } catch (_) {
      _snack(context, 'Não foi possível abrir o PDF.');
    }
  }

  static Future<void> imprimir(BuildContext context, OrdemServico os) async {
    try {
      final bytes = await _comLoading(context, () => _obterPdfBytes(os));
      if (!context.mounted || bytes == null) return;
      await Printing.layoutPdf(onLayout: (_) async => bytes);
    } on ApiException catch (e) {
      _snack(context, e.message);
    } catch (_) {
      _snack(context, 'Não foi possível imprimir o PDF.');
    }
  }

  static Future<void> compartilhar(BuildContext context, OrdemServico os) async {
    try {
      final bytes = await _comLoading(context, () => _obterPdfBytes(os));
      if (!context.mounted || bytes == null) return;
      final file = await _writeTempPdf(os, bytes);
      if (!context.mounted) return;
      await _sharePdfFile(
        context,
        file: file,
        fileName: _fileName(os),
        text: mensagemPadrao(os),
        subject: assuntoEmail(os),
      );
    } on ApiException catch (e) {
      _snack(context, e.message);
    } catch (_) {
      _snack(context, 'Não foi possível compartilhar o PDF.');
    }
  }

  static Future<void> enviarWhatsApp(BuildContext context, OrdemServico os) async {
    final telefone = os.telefone.trim();
    if (telefone.isEmpty) {
      _snack(context, 'Informe o telefone do cliente na OS para enviar por WhatsApp.');
      return;
    }
    try {
      final bytes = await _comLoading(context, () => _obterPdfBytes(os));
      if (!context.mounted || bytes == null) return;
      final file = await _writeTempPdf(os, bytes);
      if (!context.mounted) return;

      final digits = telefone.replaceAll(RegExp(r'\D'), '');
      await Clipboard.setData(ClipboardData(text: digits));
      _snack(
        context,
        'Número copiado. Escolha WhatsApp e envie o PDF ao contato.',
      );
      await _sharePdfFile(
        context,
        file: file,
        fileName: _fileName(os),
        text: mensagemPadrao(os),
        subject: assuntoEmail(os),
      );
    } on ApiException catch (e) {
      _snack(context, e.message);
    } catch (_) {
      _snack(context, 'Não foi possível enviar por WhatsApp.');
    }
  }

  static Future<void> enviarEmail(BuildContext context, OrdemServico os) async {
    try {
      final bytes = await _comLoading(context, () => _obterPdfBytes(os));
      if (!context.mounted || bytes == null) return;
      final file = await _writeTempPdf(os, bytes);
      if (!context.mounted) return;

      _snack(
        context,
        'Escolha o app de e-mail e anexe o PDF.',
      );
      await _sharePdfFile(
        context,
        file: file,
        fileName: _fileName(os),
        text: mensagemPadrao(os),
        subject: assuntoEmail(os),
      );
    } on ApiException catch (e) {
      _snack(context, e.message);
    } catch (_) {
      _snack(context, 'Não foi possível enviar por e-mail.');
    }
  }

  static void _snack(BuildContext context, String msg) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}

class _OsPdfViewerPage extends StatelessWidget {
  const _OsPdfViewerPage({required this.titulo, required this.bytes});

  final String titulo;
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey.shade200,
      appBar: AppBar(
        title: Text(titulo),
        backgroundColor: AppTheme.primaryBlue,
        foregroundColor: Colors.white,
      ),
      body: PdfPreview(
        build: (_) async => bytes,
        canChangeOrientation: false,
        canChangePageFormat: false,
        canDebug: false,
        allowPrinting: true,
        allowSharing: true,
        pdfFileName: '$titulo.pdf',
      ),
    );
  }
}
