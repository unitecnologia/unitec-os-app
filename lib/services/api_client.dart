import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/diag/app_diag.dart';
import 'package:unitec_os_app/session/app_session.dart';

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  bool get isAuth => statusCode == 401 || statusCode == 403;

  /// Rede, timeout, DNS ou túnel — o ERP não respondeu.
  bool get isOffline => statusCode == null;

  /// ERP respondeu recusando o aparelho (diferente de ERP indisponível).
  bool get isDeviceBlocked =>
      code == 'device_not_approved' ||
      code == 'device_revoked' ||
      code == 'device_required' ||
      message.toLowerCase().contains('aguardando autorização') ||
      message.toLowerCase().contains('aguardando autorizacao') ||
      message.toLowerCase().contains('aparelho não autorizado') ||
      message.toLowerCase().contains('aparelho nao autorizado') ||
      message.toLowerCase().contains('aparelho revogado');

  bool get isNotModified => statusCode == 304;

  /// OS faturada, cancelada ou com trava fiscal — não deve continuar suja na fila.
  bool get isOsBloqueada {
    final m = message.toLowerCase();
    return m.contains('faturada') ||
        m.contains('cancelada não pode') ||
        m.contains('cancelada nao pode') ||
        m.contains('nfs-e') ||
        m.contains('nf-e') ||
        m.contains('nfc-e') ||
        m.contains('operação fiscal') ||
        m.contains('operacao fiscal') ||
        m.contains('não pode ser finalizada ou cancelada') ||
        m.contains('nao pode ser finalizada ou cancelada') ||
        m.contains('fluxo oficial no erp');
  }

  @override
  String toString() => message;
}

class ApiResponse {
  const ApiResponse({
    required this.statusCode,
    required this.body,
    this.etag,
  });

  final int statusCode;
  final Map<String, dynamic> body;
  final String? etag;

  bool get isNotModified => statusCode == 304;
}

/// Cliente HTTP mínimo (dart:io) — sem bibliotecas extras.
class ApiClient {
  ApiClient({HttpClient? httpClient}) : _http = httpClient ?? HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 15);

  final HttpClient _http;

  Never _throwDiag(
    String method,
    String path,
    ApiException e, {
    Object? cause,
  }) {
    AppDiag.erro(
      operacao: 'api.$method',
      endpoint: path,
      http: e.statusCode,
      code: e.code,
      message: e.message,
      error: cause,
      campos: {
        'offline': e.isOffline,
        'auth': e.isAuth,
      },
    );
    throw e;
  }

  Future<Map<String, dynamic>> postJson(
    String path, {
    Map<String, dynamic>? body,
    bool auth = false,
    bool device = true,
    Duration? timeout,
  }) {
    return _request(
      'POST',
      path,
      body: body,
      auth: auth,
      device: device,
      timeout: timeout,
    ).then((r) => r.body);
  }

  Future<Map<String, dynamic>> getJson(
    String path, {
    bool auth = true,
    bool device = true,
    Duration? timeout,
    Map<String, String>? headers,
  }) {
    return _request(
      'GET',
      path,
      auth: auth,
      device: device,
      timeout: timeout,
      headers: headers,
    ).then((r) => r.body);
  }

  Future<ApiResponse> getRaw(
    String path, {
    bool auth = true,
    bool device = true,
    Duration? timeout,
    Map<String, String>? headers,
  }) {
    return _request(
      'GET',
      path,
      auth: auth,
      device: device,
      timeout: timeout,
      headers: headers,
      allowNotModified: true,
    );
  }

  /// Download binário (PDF etc.). Não registra corpo no diagnóstico.
  Future<Uint8List> getBytes(
    String path, {
    bool auth = true,
    bool device = true,
    Duration? timeout,
    Map<String, String>? headers,
  }) async {
    final base = ApiConfig.apiBase;
    final uri = Uri.parse('$base$path');
    late HttpClientRequest req;
    try {
      req = await _http.getUrl(uri);
    } on SocketException catch (e) {
      _throwDiag(
        'GET',
        path,
        ApiException(
          'Sem conexão com o ERP em ${ApiConfig.erpBaseUrl}.\n'
          '${e.message.isNotEmpty ? e.message : 'Host inacessível'}',
        ),
        cause: e,
      );
    } on HttpException catch (e) {
      _throwDiag('GET', path, ApiException('Falha HTTP: ${e.message}'), cause: e);
    } on HandshakeException catch (e) {
      _throwDiag(
        'GET',
        path,
        ApiException('Falha TLS/SSL ao conectar em ${ApiConfig.erpBaseUrl}.'),
        cause: e,
      );
    }

    req.headers.set(HttpHeaders.acceptHeader, 'application/pdf, application/json');
    req.headers.set('X-Requested-With', 'XMLHttpRequest');
    headers?.forEach((k, v) {
      if (v.trim().isEmpty) return;
      req.headers.set(k, v);
    });

    if (device) {
      req.headers.set('X-OS-Device', DeviceIdentity.uuid);
    }
    if (auth) {
      final token = AppSession.token;
      if (token == null || token.isEmpty) {
        _throwDiag(
          'GET',
          path,
          ApiException('Sessão expirada. Faça login novamente.', statusCode: 401),
        );
      }
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }

    try {
      final res = await req.close().timeout(timeout ?? const Duration(seconds: 60));
      final bytes = await res.fold<List<int>>(
        <int>[],
        (prev, chunk) => prev..addAll(chunk),
      );
      final data = Uint8List.fromList(bytes);

      if (res.statusCode >= 200 && res.statusCode < 300) {
        if (data.isEmpty) {
          _throwDiag(
            'GET',
            path,
            ApiException('PDF vazio retornado pelo ERP.', statusCode: res.statusCode),
          );
        }
        return data;
      }

      String msg = 'Erro HTTP ${res.statusCode}';
      try {
        final decoded = jsonDecode(utf8.decode(data));
        if (decoded is Map<String, dynamic>) {
          msg = _extractError(decoded) ?? msg;
        }
      } catch (_) {}
      _throwDiag(
        'GET',
        path,
        ApiException(msg, statusCode: res.statusCode),
      );
    } on ApiException {
      rethrow;
    } on TimeoutException catch (e) {
      _throwDiag(
        'GET',
        path,
        ApiException('Tempo esgotado ao falar com ${ApiConfig.erpBaseUrl}.'),
        cause: e,
      );
    } on SocketException catch (e) {
      _throwDiag(
        'GET',
        path,
        ApiException(
          'Conexão interrompida com ${ApiConfig.erpBaseUrl}.\n${e.message}',
        ),
        cause: e,
      );
    }
  }

  Future<Map<String, dynamic>> putJson(
    String path, {
    Map<String, dynamic>? body,
    bool auth = true,
    bool device = true,
  }) {
    return _request('PUT', path, body: body, auth: auth, device: device)
        .then((r) => r.body);
  }

  Future<Map<String, dynamic>> postMultipart(
    String path, {
    required String fieldName,
    required List<int> bytes,
    required String filename,
    String contentType = 'application/octet-stream',
    Map<String, String> fields = const {},
    bool auth = true,
    bool device = true,
  }) async {
    final base = ApiConfig.apiBase;
    final uri = Uri.parse('$base$path');
    final boundary = '----UnitecOS${DateTime.now().millisecondsSinceEpoch}';

    late HttpClientRequest req;
    try {
      req = await _http.postUrl(uri);
    } on SocketException catch (e) {
      _throwDiag(
        'POST',
        path,
        ApiException(
          'Sem conexão com o ERP em ${ApiConfig.erpBaseUrl}.\n'
          '${e.message.isNotEmpty ? e.message : 'Host inacessível'}',
        ),
        cause: e,
      );
    } on HttpException catch (e) {
      _throwDiag('POST', path, ApiException('Falha HTTP: ${e.message}'), cause: e);
    } on HandshakeException catch (e) {
      _throwDiag(
        'POST',
        path,
        ApiException('Falha TLS/SSL ao conectar em ${ApiConfig.erpBaseUrl}.'),
        cause: e,
      );
    }

    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.headers.set('X-Requested-With', 'XMLHttpRequest');
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'multipart/form-data; boundary=$boundary',
    );

    if (device) {
      req.headers.set('X-OS-Device', DeviceIdentity.uuid);
    }
    if (auth) {
      final token = AppSession.token;
      if (token == null || token.isEmpty) {
        _throwDiag(
          'POST',
          path,
          ApiException('Sessão expirada. Faça login novamente.', statusCode: 401),
        );
      }
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }

    final body = BytesBuilder();
    void writeString(String s) => body.add(utf8.encode(s));

    for (final entry in fields.entries) {
      writeString('--$boundary\r\n');
      writeString('Content-Disposition: form-data; name="${entry.key}"\r\n\r\n');
      writeString('${entry.value}\r\n');
    }

    writeString('--$boundary\r\n');
    writeString(
      'Content-Disposition: form-data; name="$fieldName"; filename="$filename"\r\n',
    );
    writeString('Content-Type: $contentType\r\n\r\n');
    body.add(bytes);
    writeString('\r\n--$boundary--\r\n');

    req.add(body.takeBytes());

    try {
      final res = await req.close().timeout(const Duration(seconds: 60));
      final raw = await res.transform(utf8.decoder).join();
      Map<String, dynamic> json = {};
      if (raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          json = decoded;
        }
      }

      if (res.statusCode >= 200 && res.statusCode < 300) {
        return json;
      }

      final msg = _extractError(json) ?? 'Erro HTTP ${res.statusCode}';
      _throwDiag(
        'POST',
        path,
        ApiException(
          msg,
          statusCode: res.statusCode,
          code: json['code']?.toString(),
        ),
      );
    } on ApiException {
      rethrow;
    } on TimeoutException catch (e) {
      _throwDiag(
        'POST',
        path,
        ApiException('Tempo esgotado ao falar com ${ApiConfig.erpBaseUrl}.'),
        cause: e,
      );
    } on SocketException catch (e) {
      _throwDiag(
        'POST',
        path,
        ApiException(
          'Conexão interrompida com ${ApiConfig.erpBaseUrl}.\n${e.message}',
        ),
        cause: e,
      );
    }
  }

  Future<ApiResponse> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool auth = false,
    bool device = true,
    Duration? timeout,
    Map<String, String>? headers,
    bool allowNotModified = false,
  }) async {
    final base = ApiConfig.apiBase;
    final uri = Uri.parse('$base$path');
    late HttpClientRequest req;

    try {
      req = switch (method) {
        'GET' => await _http.getUrl(uri),
        'PUT' => await _http.putUrl(uri),
        _ => await _http.postUrl(uri),
      };
    } on SocketException catch (e) {
      _throwDiag(
        method,
        path,
        ApiException(
          'Sem conexão com o ERP em ${ApiConfig.erpBaseUrl}.\n'
          '${e.message.isNotEmpty ? e.message : 'Host inacessível'}',
        ),
        cause: e,
      );
    } on HttpException catch (e) {
      _throwDiag(method, path, ApiException('Falha HTTP: ${e.message}'), cause: e);
    } on HandshakeException catch (e) {
      _throwDiag(
        method,
        path,
        ApiException('Falha TLS/SSL ao conectar em ${ApiConfig.erpBaseUrl}.'),
        cause: e,
      );
    }

    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.headers.contentType = ContentType.json;
    req.headers.set('X-Requested-With', 'XMLHttpRequest');

    if (device) {
      req.headers.set('X-OS-Device', DeviceIdentity.uuid);
    }

    if (auth) {
      final token = AppSession.token;
      if (token == null || token.isEmpty) {
        _throwDiag(
          method,
          path,
          ApiException('Sessão expirada. Faça login novamente.', statusCode: 401),
        );
      }
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }

    headers?.forEach((k, v) {
      if (v.trim().isEmpty) return;
      req.headers.set(k, v);
    });

    if (body != null) {
      req.add(utf8.encode(jsonEncode(body)));
    }

    try {
      final res = await req.close().timeout(timeout ?? const Duration(seconds: 20));
      final etag = res.headers.value('etag')?.replaceAll('"', '');
      final raw = await res.transform(utf8.decoder).join();
      Map<String, dynamic> json = {};
      if (raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          json = decoded;
        }
      }

      if (allowNotModified && res.statusCode == 304) {
        return ApiResponse(statusCode: 304, body: const {}, etag: etag);
      }

      if (res.statusCode >= 200 && res.statusCode < 300) {
        return ApiResponse(statusCode: res.statusCode, body: json, etag: etag);
      }

      final msg = _extractError(json) ?? 'Erro HTTP ${res.statusCode}';
      _throwDiag(
        method,
        path,
        ApiException(
          msg,
          statusCode: res.statusCode,
          code: json['code']?.toString(),
        ),
      );
    } on ApiException {
      rethrow;
    } on TimeoutException catch (e) {
      _throwDiag(
        method,
        path,
        ApiException('Tempo esgotado ao falar com ${ApiConfig.erpBaseUrl}.'),
        cause: e,
      );
    } on SocketException catch (e) {
      _throwDiag(
        method,
        path,
        ApiException(
          'Conexão interrompida com ${ApiConfig.erpBaseUrl}.\n${e.message}',
        ),
        cause: e,
      );
    }
  }

  String? _extractError(Map<String, dynamic> json) {
    final message = json['message'];
    if (message is String && message.trim().isNotEmpty) return message;

    final errors = json['errors'];
    if (errors is Map) {
      for (final value in errors.values) {
        if (value is List && value.isNotEmpty) {
          return value.first.toString();
        }
        if (value is String && value.isNotEmpty) return value;
      }
    }
    return null;
  }
}
