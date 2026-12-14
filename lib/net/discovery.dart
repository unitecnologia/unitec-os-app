import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:unitec_os_app/diag/app_diag.dart';

/// Servidor ERP encontrado na rede local.
class ServidorEncontrado {
  const ServidorEncontrado({required this.url, this.serverUid});

  /// Ex.: `http://192.168.0.10:8765` (sem barra final).
  final String url;

  /// Identificação do servidor devolvida pelo ping (pode vir vazia em ERP antigo).
  final String? serverUid;
}

/// Descoberta do servidor do ERP na rede local (LAN) — mesmo método do Força de Vendas.
///
/// Para cada IP da sub-rede do aparelho faz primeiro um teste TCP leve (`Socket.connect`
/// com timeout, fechando o socket na hora) e só confirma via HTTP no `/ping` da API
/// Unitec OS nos endereços que tiverem a porta aberta. Evita acumular conexões HTTP
/// penduradas (causa de falsos "não achou").
///
/// Não grava nem altera a URL configurada: só devolve o endereço encontrado.
class ServerDiscovery {
  static const int defaultPort = 8765;

  /// Portas testadas: 8765 (instalação/produção) e 8000 (dev).
  static const List<int> defaultPorts = [8765, 8000];

  /// Quantos IPs sondados em paralelo por lote (menor = menos congestão Wi-Fi).
  static const int batchSize = 16;

  /// Procura o ERP na(s) sub-rede(s) do aparelho. Retorna null se não achar ou se
  /// [cancelado] passar a retornar true.
  static Future<ServidorEncontrado?> find({
    List<int> ports = defaultPorts,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelado,
  }) async {
    final prefixes = await _localPrefixes();
    if (prefixes.isEmpty) {
      AppDiag.info(
        'rede.busca',
        message: 'Nenhuma sub-rede privada detectada no aparelho.',
      );
      return null;
    }

    AppDiag.info(
      'rede.busca',
      message:
          'Varredura: ${prefixes.map((p) => '$p.x').join(', ')} portas ${ports.join('/')}',
    );

    for (final prefix in prefixes) {
      if (cancelado?.call() ?? false) return null;
      final found = await _scanSubnet(prefix, ports, onProgress, cancelado);
      if (found != null) {
        AppDiag.info('rede.busca', message: 'Servidor encontrado: ${found.url}');
        return found;
      }
    }

    AppDiag.info(
      'rede.busca',
      message: (cancelado?.call() ?? false)
          ? 'Busca cancelada.'
          : 'Varredura concluída: nenhum servidor respondeu.',
    );
    return null;
  }

  /// Octetos iniciais (ex.: "192.168.0") das interfaces IPv4 privadas.
  static Future<List<String>> _localPrefixes() async {
    final prefixes = <String>{};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (_isPrivateIpv4(ip)) {
            final parts = ip.split('.');
            if (parts.length == 4) {
              prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
            }
          }
        }
      }
    } catch (e) {
      AppDiag.erro(operacao: 'rede.busca', message: 'Falha ao listar interfaces', error: e);
    }
    return prefixes.toList();
  }

  static bool _isPrivateIpv4(String ip) {
    if (ip.startsWith('192.168.')) return true;
    if (ip.startsWith('10.')) return true;
    final m = RegExp(r'^172\.(\d+)\.').firstMatch(ip);
    if (m != null) {
      final second = int.tryParse(m.group(1) ?? '') ?? 0;
      return second >= 16 && second <= 31;
    }
    return false;
  }

  static Future<ServidorEncontrado?> _scanSubnet(
    String prefix,
    List<int> ports,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelado,
  ) async {
    const total = 254;
    var done = 0;

    for (var start = 1; start <= total; start += batchSize) {
      if (cancelado?.call() ?? false) return null;
      final end = (start + batchSize - 1).clamp(1, total);
      final futures = <Future<ServidorEncontrado?>>[];

      for (var host = start; host <= end; host++) {
        futures.add(_probeHost('$prefix.$host', ports));
      }

      final results = await Future.wait(futures);
      done += (end - start + 1);
      onProgress?.call(done, total);

      for (final r in results) {
        if (r != null) return r;
      }
    }
    return null;
  }

  /// Testa as portas de um IP: TCP primeiro (rápido), HTTP só se a porta abrir.
  static Future<ServidorEncontrado?> _probeHost(String ip, List<int> ports) async {
    for (final port in ports) {
      final aberto = await _tcpOpen(ip, port, const Duration(milliseconds: 600));
      if (!aberto) continue;
      final base = 'http://$ip:$port';
      final r = await pingBase(base, timeout: const Duration(seconds: 2));
      if (r.ok) return ServidorEncontrado(url: base, serverUid: r.serverUid);
    }
    return null;
  }

  /// Conecta via TCP e fecha imediatamente. Retorna true se a porta aceitou.
  static Future<bool> _tcpOpen(String ip, int port, Duration timeout) async {
    Socket? socket;
    try {
      socket = await Socket.connect(ip, port, timeout: timeout);
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        socket?.destroy();
      } catch (_) {}
    }
  }

  /// Ping do ERP em [baseUrl] (sem usar nem alterar a URL configurada no app).
  /// Só vale se responder como a API Unitec OS (`/api/v1/unitec-os/ping`).
  static Future<({bool ok, String? serverUid})> pingBase(
    String baseUrl, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final uri = Uri.parse('$baseUrl/api/v1/unitec-os/ping');
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(timeout);
      if (res.statusCode != 200) {
        await res.drain<void>().timeout(timeout);
        return (ok: false, serverUid: null);
      }
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      final json = jsonDecode(body);
      if (json is! Map) return (ok: false, serverUid: null);
      final ok = json['ok'] == true && (json['app'] == null || json['app'] == 'unitec-os');
      final uid = json['server_uid']?.toString().trim();
      return (ok: ok, serverUid: (uid == null || uid.isEmpty) ? null : uid);
    } catch (_) {
      return (ok: false, serverUid: null);
    } finally {
      client.close(force: true);
    }
  }
}
