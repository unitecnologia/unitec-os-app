import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/diag/app_diag.dart';
import 'package:unitec_os_app/session/app_session.dart';

/// (json, valido): corpo vazio vale como `{}` válido; JSON malformado/HTML é inválido.
/// Função de topo: roda em isolate sem capturar estado do cliente.
({Map<String, dynamic> json, bool valido}) _decodificarCorpo(String raw) {
  if (raw.trim().isEmpty) return (json: <String, dynamic>{}, valido: true);
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return (json: decoded, valido: true);
    return (json: <String, dynamic>{}, valido: true);
  } on FormatException {
    return (json: <String, dynamic>{}, valido: false);
  }
}

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  /// Falhas de transporte/resposta geradas no próprio app (o ERP não respondeu como ERP).
  static const codeRede = 'rede';
  static const codeTimeout = 'timeout';
  static const codeTls = 'tls';
  static const codeRespostaInvalida = 'resposta_invalida';

  /// Resposta HTTP que NÃO veio do ERP (HTML de túnel/proxy/portal cativo, 401/403 sem JSON
  /// do Laravel). Nunca é tratada como recusa da sessão nem como erro definitivo do item.
  static const codeRespostaNaoErp = 'resposta_nao_erp';

  bool get isAuth =>
      (statusCode == 401 || statusCode == 403) && code != codeRespostaNaoErp;

  /// Túnel/proxy/servidor sem atender (Cloudflare 52x, 502/503/504).
  bool get isServidorIndisponivel {
    final s = statusCode;
    if (s == null) return false;
    return s == 502 || s == 503 || s == 504 || (s >= 520 && s <= 530);
  }

  /// O ERP não respondeu: rede, timeout, DNS, TLS, túnel fora do ar ou resposta que não é
  /// do ERP. Nunca é revogação de acesso.
  bool get isOffline => statusCode == null || isServidorIndisponivel;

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

  /// Falha gerada no próprio app (sem token) — o ERP não chegou a responder.
  static const codeSemTokenLocal = 'sem_token_local';

  /// ERP respondeu 403 recusando esta sessão (usuário bloqueado, sem permissão,
  /// token de outro aparelho/usuário/empresa).
  static const _codesSessaoBloqueada = {
    'os_user_blocked',
    'os_token_device_mismatch',
    'os_device_other_user',
    'os_device_user_mismatch',
    'os_device_empresa',
    'os_token_ability',
    'empresa_required',
  };

  /// Bloqueio/revogação CONFIRMADOS pelo ERP para a sessão atual:
  /// 401 devolvido pelo servidor (token revogado/expirado) ou 403 com código de bloqueio.
  /// Nunca é verdadeiro para rede/timeout, nem para a recusa local por falta de token,
  /// nem para resposta de túnel/proxy que não veio do ERP.
  bool get isSessaoRecusada {
    if (code == codeRespostaNaoErp) return false;
    if (statusCode == 401) return code != codeSemTokenLocal;
    if (statusCode == 403) {
      return _codesSessaoBloqueada.contains(code) || isDeviceBlocked;
    }
    return false;
  }

  bool get isNotModified => statusCode == 304;

  /// Falha que não depende do item enviado (rede, túnel, ERP ocupado/indisponível):
  /// a fila para e tenta de novo no próximo ciclo.
  bool get isTransitorio {
    final s = statusCode;
    if (s == null) return true;
    if (code == codeRespostaNaoErp) return true;
    return s == 408 || s == 425 || s == 429 || s >= 502;
  }

  /// A OS mudou no ERP depois da última leitura do app (concorrência otimista).
  bool get isConflitoOs => statusCode == 409 && code == 'os_conflito';

  /// Bloqueio fiscal passageiro ("em operação fiscal… aguarde", NFS-e em transmissão).
  /// Não é motivo para descartar nem reconciliar a edição pendente.
  bool get isOsBloqueioTemporario {
    final m = message.toLowerCase();
    return m.contains('aguarde') ||
        m.contains('em transmissão') ||
        m.contains('em transmissao') ||
        m.contains('operação fiscal por outro processo') ||
        m.contains('operacao fiscal por outro processo');
  }

  /// Recusa definitiva do ERP para ESTE item (validação, OS fora do escopo, etc.):
  /// o item fica guardado com o motivo e não trava os demais.
  bool get isErroPermanenteDeItem {
    final s = statusCode;
    if (s == null || isTransitorio || isSessaoRecusada) return false;
    return s >= 400 && s < 500;
  }

  /// OS faturada, cancelada ou com trava fiscal definitiva — não deve continuar suja na fila.
  bool get isOsBloqueada {
    if (isOsBloqueioTemporario) return false;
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

  /// Chamado quando uma requisição AUTENTICADA recebe do ERP a recusa da sessão
  /// (401 do servidor ou 403 de bloqueio). Registrado pelo AuthService.
  static void Function(ApiException e)? onSessaoRecusada;

  void _notificarRecusaDaSessao(ApiException e) {
    if (!e.isSessaoRecusada) return;
    try {
      onSessaoRecusada?.call(e);
    } catch (_) {}
  }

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

  /// Traduz falha de transporte (rede, DNS, TLS, protocolo HTTP, corpo ilegível) em
  /// [ApiException] sem status HTTP — o ERP não respondeu, o que NÃO é revogação de acesso.
  ApiException _erroDeTransporte(Object e) {
    final base = ApiConfig.erpBaseUrl;
    if (e is TimeoutException) {
      return ApiException(
        'Tempo esgotado ao falar com $base.',
        code: ApiException.codeTimeout,
      );
    }
    if (e is TlsException) {
      return ApiException(
        'Falha de segurança (TLS/SSL) ao conectar em $base. '
        'Confira o endereço do ERP e a data/hora do aparelho.',
        code: ApiException.codeTls,
      );
    }
    if (e is SocketException) {
      final detalhe = e.message.isNotEmpty ? e.message : 'Host inacessível';
      return ApiException(
        'Sem conexão com o ERP em $base.\n$detalhe',
        code: ApiException.codeRede,
      );
    }
    if (e is HttpException) {
      return ApiException(
        'Resposta HTTP inválida de $base: ${e.message}',
        code: ApiException.codeRede,
      );
    }
    if (e is FormatException) {
      return ApiException(
        'O servidor em $base devolveu uma resposta ilegível. '
        'Verifique o endereço do ERP ou tente novamente.',
        code: ApiException.codeRespostaInvalida,
      );
    }
    return ApiException(
      'Falha de comunicação com o ERP em $base.',
      code: ApiException.codeRede,
    );
  }

  /// Erro HTTP cujo corpo NÃO é JSON (HTML de Cloudflare/túnel/proxy, página de erro).
  ApiException _erroSemJson(int status) {
    if (status == 502 || status == 503 || status == 504 || (status >= 520 && status <= 530)) {
      return ApiException(
        'O ERP está indisponível no momento (servidor ou túnel fora do ar, erro $status). '
        'Tente novamente em instantes.',
        statusCode: status,
      );
    }
    if (status >= 500) {
      return ApiException('Erro interno do servidor (HTTP $status).', statusCode: status);
    }
    return ApiException(
      'O endereço configurado não respondeu como o ERP (HTTP $status). '
      'Verifique o endereço do servidor.',
      statusCode: status,
      code: ApiException.codeRespostaNaoErp,
    );
  }

  /// 2xx cujo corpo não é JSON (portal cativo, página de túnel): não é o ERP.
  ApiException _respostaInvalida() {
    return ApiException(
      'O servidor em ${ApiConfig.erpBaseUrl} devolveu uma resposta que não é do ERP. '
      'Verifique o endereço ou a conexão.',
      code: ApiException.codeRespostaInvalida,
    );
  }

  /// Corpos grandes (catálogo paginado, listas de OS) são decodificados em outro isolate:
  /// o `jsonDecode` de centenas de KB travaria a interface em aparelho simples.
  Future<({Map<String, dynamic> json, bool valido})> _decodificar(String raw) {
    if (raw.length < _limiteDecodificarEmIsolate) {
      return Future.value(_decodificarCorpo(raw));
    }
    return Isolate.run(() => _decodificarCorpo(raw));
  }

  static const _limiteDecodificarEmIsolate = 64 * 1024;

  Future<Map<String, dynamic>> postJson(
    String path, {
    Map<String, dynamic>? body,
    bool auth = false,
    bool device = true,
    Duration? timeout,
    String? bearer,
  }) {
    return _request(
      'POST',
      path,
      body: body,
      auth: auth,
      device: device,
      timeout: timeout,
      bearer: bearer,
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

  Future<HttpClientRequest> _abrir(String method, String path) async {
    final uri = Uri.parse('${ApiConfig.apiBase}$path');
    try {
      return switch (method) {
        'GET' => await _http.getUrl(uri),
        'PUT' => await _http.putUrl(uri),
        _ => await _http.postUrl(uri),
      };
    } on IOException catch (e) {
      _throwDiag(method, path, _erroDeTransporte(e), cause: e);
    } on FormatException catch (e) {
      _throwDiag(method, path, _erroDeTransporte(e), cause: e);
    }
  }

  void _autenticar(
    HttpClientRequest req,
    String method,
    String path, {
    required bool auth,
    required bool device,
    String? bearer,
  }) {
    if (device) {
      req.headers.set('X-OS-Device', DeviceIdentity.uuid);
    }
    if (auth) {
      final token = (bearer != null && bearer.isNotEmpty) ? bearer : AppSession.token;
      if (token == null || token.isEmpty) {
        _throwDiag(
          method,
          path,
          ApiException(
            'Sessão expirada. Faça login novamente.',
            statusCode: 401,
            code: ApiException.codeSemTokenLocal,
          ),
        );
      }
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
  }

  /// Download binário (PDF etc.). Não registra corpo no diagnóstico.
  Future<Uint8List> getBytes(
    String path, {
    bool auth = true,
    bool device = true,
    Duration? timeout,
    Map<String, String>? headers,
  }) async {
    final req = await _abrir('GET', path);

    req.headers.set(HttpHeaders.acceptHeader, 'application/pdf, application/json');
    req.headers.set('X-Requested-With', 'XMLHttpRequest');
    headers?.forEach((k, v) {
      if (v.trim().isEmpty) return;
      req.headers.set(k, v);
    });
    _autenticar(req, 'GET', path, auth: auth, device: device);

    try {
      final limite = timeout ?? const Duration(seconds: 60);
      final res = await req.close().timeout(limite);
      // O timeout também cobre a leitura do corpo (túnel que para de entregar bytes).
      final bytes = await res
          .fold<List<int>>(
            <int>[],
            (prev, chunk) => prev..addAll(chunk),
          )
          .timeout(limite);
      final data = Uint8List.fromList(bytes);

      if (res.statusCode >= 200 && res.statusCode < 300) {
        if (data.isEmpty) {
          _throwDiag(
            'GET',
            path,
            ApiException('PDF vazio retornado pelo ERP.', statusCode: res.statusCode),
          );
        }
        // HTML com status 200 (portal cativo/túnel) não é PDF.
        final inicio = data.length >= 5 ? String.fromCharCodes(data.sublist(0, 5)) : '';
        if (inicio != '%PDF-') {
          _throwDiag('GET', path, _respostaInvalida());
        }
        return data;
      }

      ApiException erro;
      try {
        final decoded = jsonDecode(utf8.decode(data));
        if (decoded is Map<String, dynamic>) {
          erro = ApiException(
            _extractError(decoded) ?? 'Erro HTTP ${res.statusCode}',
            statusCode: res.statusCode,
            code: decoded['code']?.toString(),
          );
        } else {
          erro = _erroSemJson(res.statusCode);
        }
      } catch (_) {
        erro = _erroSemJson(res.statusCode);
      }
      if (auth) _notificarRecusaDaSessao(erro);
      _throwDiag('GET', path, erro);
    } on ApiException {
      rethrow;
    } on TimeoutException catch (e) {
      try {
        req.abort(); // libera a conexão pendurada
      } catch (_) {}
      _throwDiag('GET', path, _erroDeTransporte(e), cause: e);
    } on IOException catch (e) {
      _throwDiag('GET', path, _erroDeTransporte(e), cause: e);
    } on FormatException catch (e) {
      _throwDiag('GET', path, _erroDeTransporte(e), cause: e);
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
    final boundary = '----UnitecOS${DateTime.now().millisecondsSinceEpoch}';
    final req = await _abrir('POST', path);

    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.headers.set('X-Requested-With', 'XMLHttpRequest');
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'multipart/form-data; boundary=$boundary',
    );
    _autenticar(req, 'POST', path, auth: auth, device: device);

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
      final raw = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 60));
      final d = await _decodificar(raw);

      if (res.statusCode >= 200 && res.statusCode < 300) {
        if (!d.valido) _throwDiag('POST', path, _respostaInvalida());
        return d.json;
      }

      final erro = d.valido
          ? ApiException(
              _extractError(d.json) ?? 'Erro HTTP ${res.statusCode}',
              statusCode: res.statusCode,
              code: d.json['code']?.toString(),
            )
          : _erroSemJson(res.statusCode);
      if (auth) _notificarRecusaDaSessao(erro);
      _throwDiag('POST', path, erro);
    } on ApiException {
      rethrow;
    } on TimeoutException catch (e) {
      try {
        req.abort(); // libera a conexão pendurada
      } catch (_) {}
      _throwDiag('POST', path, _erroDeTransporte(e), cause: e);
    } on IOException catch (e) {
      _throwDiag('POST', path, _erroDeTransporte(e), cause: e);
    } on FormatException catch (e) {
      _throwDiag('POST', path, _erroDeTransporte(e), cause: e);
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
    String? bearer,
  }) async {
    final req = await _abrir(method, path);

    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.headers.contentType = ContentType.json;
    req.headers.set('X-Requested-With', 'XMLHttpRequest');
    _autenticar(req, method, path, auth: auth, device: device, bearer: bearer);

    headers?.forEach((k, v) {
      if (v.trim().isEmpty) return;
      req.headers.set(k, v);
    });

    if (body != null) {
      req.add(utf8.encode(jsonEncode(body)));
    }

    try {
      final limite = timeout ?? const Duration(seconds: 20);
      final res = await req.close().timeout(limite);
      final etag = res.headers.value('etag')?.replaceAll('"', '');
      // O timeout também cobre a leitura do corpo (túnel que para de entregar bytes).
      final raw = await res.transform(utf8.decoder).join().timeout(limite);

      if (allowNotModified && res.statusCode == 304) {
        return ApiResponse(statusCode: 304, body: const {}, etag: etag);
      }

      final d = await _decodificar(raw);

      if (res.statusCode >= 200 && res.statusCode < 300) {
        if (!d.valido) _throwDiag(method, path, _respostaInvalida());
        return ApiResponse(statusCode: res.statusCode, body: d.json, etag: etag);
      }

      final erro = d.valido
          ? ApiException(
              _extractError(d.json) ?? 'Erro HTTP ${res.statusCode}',
              statusCode: res.statusCode,
              code: d.json['code']?.toString(),
            )
          : _erroSemJson(res.statusCode);
      if (auth) _notificarRecusaDaSessao(erro);
      _throwDiag(method, path, erro);
    } on ApiException {
      rethrow;
    } on TimeoutException catch (e) {
      try {
        req.abort(); // libera a conexão pendurada
      } catch (_) {}
      _throwDiag(method, path, _erroDeTransporte(e), cause: e);
    } on IOException catch (e) {
      _throwDiag(method, path, _erroDeTransporte(e), cause: e);
    } on FormatException catch (e) {
      _throwDiag(method, path, _erroDeTransporte(e), cause: e);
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
