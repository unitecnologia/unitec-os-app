import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/config/erp_url.dart';

/// Log de diagnóstico geral do app (persistente, sem senhas/tokens).
class AppDiag {
  AppDiag._();

  static const _tag = 'unitec_os_diag';
  static const _maxLines = 400;
  static const _maxChars = 220000;

  static final List<String> _lines = <String>[];
  static bool _ready = false;
  static Future<void>? _loading;
  static Timer? _flushTimer;
  static String? lastAuthGate;

  static Future<void> init() {
    return _loading ??= _load();
  }

  static Future<void> _load() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        final raw = await file.readAsString();
        final loaded = const LineSplitter()
            .convert(raw)
            .map((e) => e.trimRight())
            .where((e) => e.isNotEmpty)
            .toList();
        _lines
          ..clear()
          ..addAll(loaded);
        _trim();
      }
    } catch (e) {
      _lines.add(_formatLine(
        nivel: 'ERROR',
        operacao: 'diag.load',
        message: 'Falha ao carregar log persistente: ${_sanitize('$e')}',
      ));
    } finally {
      _ready = true;
    }
  }

  static Future<File> _file() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'diag'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, 'app_diag.log'));
  }

  static void _trim() {
    while (_lines.length > _maxLines) {
      _lines.removeAt(0);
    }
    var total = _lines.fold<int>(0, (a, b) => a + b.length + 1);
    while (total > _maxChars && _lines.isNotEmpty) {
      total -= _lines.first.length + 1;
      _lines.removeAt(0);
    }
  }

  static void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_flush());
    });
  }

  static Future<void> _flush() async {
    if (!_ready) await init();
    try {
      final file = await _file();
      await file.writeAsString('${_lines.join('\n')}\n', flush: true);
    } catch (_) {
      // Não quebra o app se o disco falhar.
    }
  }

  /// Contexto de rede (túnel vs local) — útil para falha de sync.
  static Map<String, String> redeContexto() {
    final base = ApiConfig.erpBaseUrl;
    final uri = Uri.tryParse(ErpUrl.normalize(base));
    final host = uri?.host ?? '';
    final via = ApiConfig.urlEhTunel
        ? 'tunel'
        : (ErpUrl.ehPublicaUrl(base) ? 'publico' : 'rede_local');
    return {
      'via': via,
      'host': host.isEmpty ? '?' : host,
      'scheme': uri?.scheme ?? '?',
      if (uri != null && uri.hasPort) 'port': '${uri.port}',
    };
  }

  static String sanitizeEndpoint(String? path) {
    if (path == null || path.trim().isEmpty) return '-';
    var pth = path.trim();
    // Remove query (pode carregar tokens/ids sensíveis).
    final q = pth.indexOf('?');
    if (q >= 0) pth = pth.substring(0, q);
    // Colapsa IDs numéricos longos na rota: /ordens/123 → /ordens/{id}
    pth = pth.replaceAllMapped(
      RegExp(r'/\d{2,}'),
      (_) => '/{id}',
    );
    return pth;
  }

  static String _sanitize(String raw) {
    var s = raw;
    s = s.replaceAll(
      RegExp(r'Bearer\s+\S+', caseSensitive: false),
      'Bearer ***',
    );
    s = s.replaceAll(
      RegExp(
        r'(senha|password|passwd|token|secret|authorization)\s*[=:]\s*\S+',
        caseSensitive: false,
      ),
      r'$1=***',
    );
    s = s.replaceAll(
      RegExp(r'"?(password|senha|token|secret)"?\s*:\s*"[^"]*"',
          caseSensitive: false),
      r'"$1":"***"',
    );
    // Hash/verificador longo.
    s = s.replaceAllMapped(
      RegExp(r'\b[a-f0-9]{40,}\b', caseSensitive: false),
      (m) => 'hash(len=${m.group(0)!.length})',
    );
    if (s.length > 600) s = '${s.substring(0, 600)}…';
    return s.replaceAll('\n', ' | ');
  }

  static String _formatLine({
    required String nivel,
    required String operacao,
    String? endpoint,
    int? http,
    String? code,
    String? message,
    Map<String, Object?>? campos,
  }) {
    final ts = DateTime.now().toIso8601String();
    final parts = <String>[
      ts,
      nivel,
      operacao,
      if (endpoint != null && endpoint.isNotEmpty)
        'endpoint=${sanitizeEndpoint(endpoint)}',
      if (http != null) 'http=$http',
      if (code != null && code.isNotEmpty) 'code=$code',
      ...redeContexto().entries.map((e) => '${e.key}=${e.value}'),
      if (campos != null)
        ...campos.entries
            .where((e) => e.value != null && '${e.value}'.isNotEmpty)
            .map((e) => '${e.key}=${_sanitize('${e.value}')}'),
      if (message != null && message.trim().isNotEmpty)
        'msg=${_sanitize(message)}',
    ];
    return parts.join(' | ');
  }

  static void _add(String line) {
    _lines.add(line);
    _trim();
    developer.log(line, name: _tag);
    // ignore: avoid_print
    print(line);
    if (_ready) {
      _scheduleFlush();
    } else {
      unawaited(init().then((_) => _scheduleFlush()));
    }
  }

  static void info(
    String operacao, {
    String? endpoint,
    String? message,
    Map<String, Object?>? campos,
  }) {
    _add(_formatLine(
      nivel: 'INFO',
      operacao: operacao,
      endpoint: endpoint,
      message: message,
      campos: campos,
    ));
  }

  /// Erro de diagnóstico — API, sync, SQLite, rede/túnel.
  static void erro({
    required String operacao,
    String? endpoint,
    int? http,
    String? code,
    String? message,
    Object? error,
    Map<String, Object?>? campos,
  }) {
    final extra = <String, Object?>{...?campos};
    if (error is SocketException) {
      extra['socket'] = error.message;
      if (error.osError != null) {
        extra['osError'] = '${error.osError!.message} (${error.osError!.errorCode})';
      }
      if (error.address != null) extra['addr'] = error.address!.host;
    } else if (error is TimeoutException) {
      extra['timeout'] = 'true';
      if (error.duration != null) {
        extra['timeoutMs'] = error.duration!.inMilliseconds;
      }
    } else if (error is HandshakeException) {
      extra['tls'] = error.message;
    } else if (error is HttpException) {
      extra['httpEx'] = error.message;
    } else if (error != null && message == null) {
      message = '$error';
    }

    _add(_formatLine(
      nivel: 'ERROR',
      operacao: operacao,
      endpoint: endpoint,
      http: http,
      code: code,
      message: message,
      campos: extra,
    ));
  }

  static void auth(String evento, [Map<String, Object?>? campos]) {
    info('auth.$evento', campos: campos);
    if (evento == 'loginOffline.gate' || evento.startsWith('loginOffline.gate')) {
      final falhou = campos?['falhou']?.toString();
      if (falhou != null) {
        lastAuthGate = falhou == 'nenhum' ? null : falhou;
      }
    }
  }

  static String dump() {
    if (_lines.isEmpty) {
      return '(nenhum log de diagnóstico ainda)';
    }
    final rede = redeContexto().entries.map((e) => '${e.key}=${e.value}').join(' ');
    final gate = lastAuthGate == null
        ? 'último gate offline: (nenhum)'
        : 'último gate offline: $lastAuthGate';
    return 'Unitec OS — Log de diagnóstico\n'
        '$gate\n'
        'rede: $rede\n'
        'erp: ${ApiConfig.erpBaseUrl}\n'
        'linhas: ${_lines.length} (máx $_maxLines)\n\n'
        '${_lines.join('\n')}';
  }

  static Future<void> clear() async {
    _lines.clear();
    lastAuthGate = null;
    _flushTimer?.cancel();
    try {
      final file = await _file();
      if (await file.exists()) await file.writeAsString('', flush: true);
    } catch (_) {}
  }
}
