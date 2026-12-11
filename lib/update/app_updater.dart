import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unitec_os_app/config/app_version.dart';

/// Versão publicada na GitHub Release, com os assets do APK e do SHA-256.
class AppRelease {
  AppRelease({
    required this.tag,
    required this.versionName,
    required this.versionCode,
    required this.apkName,
    required this.apkUrl,
    required this.apkSize,
    required this.sha256Url,
  });

  final String tag;
  final String versionName;

  /// versionCode declarado nas notas da Release (null em releases antigas).
  final int? versionCode;
  final String apkName;
  final String apkUrl;
  final int apkSize;
  final String sha256Url;
}

class AtualizacaoException implements Exception {
  AtualizacaoException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Resultado de uma consulta à GitHub Release.
/// [release] só vem preenchido quando existe versão mais nova.
class ResultadoAtualizacao {
  const ResultadoAtualizacao({this.release, this.falhou = false});

  final AppRelease? release;
  final bool falhou;
}

/// Atualização do APK pela GitHub Release pública do canal Unitec OS (sem token).
///
/// Canal próprio: `unitecnologia/unitec-os-app` — não interfere no Força de Vendas.
/// Só troca o APK: não toca em SQLite, sessão, vínculo, fila de sync nem configuração.
/// O instalador do Android exige a mesma assinatura e confirmação do usuário.
class AppUpdater {
  AppUpdater._();

  static final AppUpdater instance = AppUpdater._();

  static const _repo = 'unitecnologia/unitec-os-app';
  // OS_UPDATE_URL só existe em build de teste local (sem o limite de 24 h).
  static const _buildTeste = bool.hasEnvironment('OS_UPDATE_URL');
  static const _latestUrl = String.fromEnvironment(
    'OS_UPDATE_URL',
    defaultValue: 'https://api.github.com/repos/$_repo/releases/latest',
  );
  static const _prefUltimaConsulta = 'os_update_ultima_consulta_ms';
  static const _intervalo = Duration(hours: 24);
  static const _channel = MethodChannel('br.com.unitecnologia.unitec_os_app/updater');

  static const msgHashInvalido =
      'Não foi possível validar o arquivo de atualização.';

  Future<String?>? _downloadEmAndamento;

  bool get baixando => _downloadEmAndamento != null;

  /// Consulta a Release mais nova. Sem [forcar], no máximo uma vez a cada 24 h.
  /// Nunca lança: offline/timeout/GitHub fora apenas retornam null.
  Future<AppRelease?> verificar({bool forcar = false}) async {
    final r = await consultar(forcar: forcar);
    return r.release;
  }

  /// Igual a [verificar], mas distingue "já está atualizado" de falha de rede.
  /// O botão da tela de login usa [forcar] para ignorar o intervalo de 24 h.
  Future<ResultadoAtualizacao> consultar({bool forcar = false}) async {
    if (!Platform.isAndroid) return const ResultadoAtualizacao();
    try {
      final prefs = await SharedPreferences.getInstance();
      final ultima = prefs.getInt(_prefUltimaConsulta) ?? 0;
      final agora = DateTime.now().millisecondsSinceEpoch;
      if (!forcar &&
          !_buildTeste &&
          agora - ultima < _intervalo.inMilliseconds &&
          agora >= ultima) {
        return const ResultadoAtualizacao();
      }
      if (!baixando) await _limparDownloadsAntigos();

      final r = await http.get(Uri.parse(_latestUrl), headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'unitec-os-app/$kAppVersion+$kAppBuild',
      }).timeout(const Duration(seconds: 8));
      // Resposta do GitHub (mesmo sem release) conta como consulta feita.
      if (r.statusCode == 200 || r.statusCode == 404) {
        await prefs.setInt(_prefUltimaConsulta, agora);
      }
      if (r.statusCode != 200) {
        return ResultadoAtualizacao(falhou: r.statusCode != 404);
      }

      final release = parseRelease(jsonDecode(r.body));
      if (release == null || !ehMaisNova(release)) {
        return const ResultadoAtualizacao();
      }
      return ResultadoAtualizacao(release: release);
    } catch (_) {
      return const ResultadoAtualizacao(falhou: true);
    }
  }

  /// JSON de `releases/latest` → release instalável (exige APK + `.sha256`).
  /// Draft e prerelease não liberam (controle de publicação).
  static AppRelease? parseRelease(dynamic data) {
    if (data is! Map) return null;
    if (data['draft'] == true || data['prerelease'] == true) return null;
    final tag = (data['tag_name'] ?? '').toString().trim();
    final versionName = tag.startsWith('v') ? tag.substring(1) : tag;
    if (versionName.isEmpty) return null;

    final assets = (data['assets'] as List? ?? []).whereType<Map>().toList();
    Map? apk;
    for (final a in assets) {
      final name = (a['name'] ?? '').toString();
      if (name.toLowerCase().endsWith('.apk')) {
        apk = a;
        break;
      }
    }
    if (apk == null) return null;
    final apkName = apk['name'].toString();
    Map? sha;
    for (final a in assets) {
      if ((a['name'] ?? '').toString() == '$apkName.sha256') {
        sha = a;
        break;
      }
    }
    // Sem SHA-256 publicado não há como validar o arquivo: não oferece.
    if (sha == null) return null;

    final body = (data['body'] ?? '').toString();
    final match =
        RegExp(r'versionCode\s*(\d+)', caseSensitive: false).firstMatch(body);
    return AppRelease(
      tag: tag,
      versionName: versionName,
      versionCode: match == null ? null : int.tryParse(match.group(1)!),
      apkName: apkName,
      apkUrl: (apk['browser_download_url'] ?? '').toString(),
      apkSize: apk['size'] is int ? apk['size'] as int : 0,
      sha256Url: (sha['browser_download_url'] ?? '').toString(),
    );
  }

  /// versionCode manda; sem ele (release antiga), compara o nome X.Y.Z.
  /// Prefere [AppVersion] já carregado do APK instalado; fallback nas constantes.
  static bool ehMaisNova(AppRelease r, {int? build, String? versao}) {
    final buildAtual = build ?? int.tryParse(AppVersion.build) ?? kAppBuild;
    final versaoAtual = (versao ?? AppVersion.name).trim();
    final code = r.versionCode;
    if (code != null) return code > buildAtual;
    return compararVersao(r.versionName, versaoAtual) > 0;
  }

  static int compararVersao(String a, String b) {
    List<int> partes(String v) =>
        v.split(RegExp(r'[.+-]')).map((s) => int.tryParse(s) ?? 0).toList();
    final pa = partes(a);
    final pb = partes(b);
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  Future<Directory> _pasta() async {
    final cache = await getTemporaryDirectory();
    return Directory(p.join(cache.path, 'atualizacao'));
  }

  Future<void> _limparDownloadsAntigos() async {
    try {
      final dir = await _pasta();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// Baixa e valida o APK. Retorna o caminho do arquivo pronto para instalar.
  /// Chamadas simultâneas reaproveitam o mesmo download.
  Future<String> baixar(AppRelease release,
      {void Function(int recebido, int total)? progresso}) {
    final atual = _downloadEmAndamento;
    if (atual != null) return atual.then((v) => v!);
    final f = _baixar(release, progresso);
    _downloadEmAndamento = f;
    return f.whenComplete(() => _downloadEmAndamento = null).then((v) => v!);
  }

  Future<String?> _baixar(
      AppRelease release, void Function(int, int)? progresso) async {
    final dir = await _pasta();
    await dir.create(recursive: true);
    final destino = File(p.join(dir.path, release.apkName));
    final parcial = File('${destino.path}.part');
    final client = http.Client();
    try {
      for (final f in [destino, parcial]) {
        if (await f.exists()) await f.delete();
      }

      final shaResp = await client.get(Uri.parse(release.sha256Url), headers: {
        'User-Agent': 'unitec-os-app/$kAppVersion+$kAppBuild',
      }).timeout(const Duration(seconds: 20));
      if (shaResp.statusCode != 200) {
        throw AtualizacaoException(
            'Não foi possível baixar a atualização (HTTP ${shaResp.statusCode}).');
      }
      final esperado = RegExp(r'\b[0-9a-fA-F]{64}\b')
          .firstMatch(shaResp.body)
          ?.group(0)
          ?.toLowerCase();
      if (esperado == null) throw AtualizacaoException(msgHashInvalido);

      final req = http.Request('GET', Uri.parse(release.apkUrl))
        ..headers['User-Agent'] = 'unitec-os-app/$kAppVersion+$kAppBuild';
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw AtualizacaoException(
            'Não foi possível baixar a atualização (HTTP ${resp.statusCode}).');
      }
      final total = resp.contentLength ?? release.apkSize;
      var recebido = 0;
      final sink = parcial.openWrite();
      try {
        await for (final chunk
            in resp.stream.timeout(const Duration(seconds: 60))) {
          sink.add(chunk);
          recebido += chunk.length;
          progresso?.call(recebido, total);
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && recebido != total) {
        throw AtualizacaoException('Download incompleto. Tente novamente.');
      }

      final calculado =
          (await sha256.bind(parcial.openRead()).first).toString();
      if (calculado != esperado) {
        throw AtualizacaoException(msgHashInvalido);
      }
      await parcial.rename(destino.path);
      await _conferirPacote(destino.path);
      return destino.path;
    } catch (e) {
      for (final f in [destino, parcial]) {
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      if (e is TimeoutException) {
        throw AtualizacaoException(
            'Tempo esgotado ao baixar a atualização. Tente novamente.');
      }
      if (e is SocketException || e is http.ClientException) {
        throw AtualizacaoException(
            'Sem conexão para baixar a atualização. Tente novamente.');
      }
      if (e is PlatformException) {
        throw AtualizacaoException(msgHashInvalido);
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  /// O arquivo precisa ser deste app e mais novo que o instalado.
  Future<void> _conferirPacote(String path) async {
    final info = await _channel
        .invokeMapMethod<String, dynamic>('apkInfo', {'path': path});
    final pacote = info?['packageName']?.toString();
    final atual = info?['currentPackage']?.toString();
    final code = (info?['versionCode'] as num?)?.toInt();
    final instalado =
        (info?['currentVersionCode'] as num?)?.toInt() ?? kAppBuild;
    if (info == null ||
        pacote == null ||
        atual == null ||
        pacote != atual ||
        code == null) {
      await File(path).delete();
      throw AtualizacaoException(msgHashInvalido);
    }
    if (code <= instalado) {
      await File(path).delete();
      throw AtualizacaoException(
          'O aplicativo já está na versão mais recente.');
    }
  }

  /// Android 8+: "Permitir desta fonte" liberado para este app.
  Future<bool> podeInstalar() async =>
      await _channel.invokeMethod<bool>('canInstall') ?? false;

  Future<void> abrirPermissaoInstalacao() async {
    await _channel.invokeMethod<bool>('openInstallSettings');
  }

  /// Abre o instalador padrão do Android (o usuário confirma).
  Future<bool> instalar(String path) async =>
      await _channel.invokeMethod<bool>('installApk', {'path': path}) ?? false;
}
