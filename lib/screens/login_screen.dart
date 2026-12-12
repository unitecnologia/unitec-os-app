import 'dart:async';

import 'package:flutter/material.dart';
import 'package:unitec_os_app/auth/auth_diag.dart';
import 'package:unitec_os_app/auth/credential_store.dart';
import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/config/app_version.dart';
import 'package:unitec_os_app/config/erp_url.dart';
import 'package:unitec_os_app/screens/home_screen.dart';
import 'package:unitec_os_app/services/api_client.dart';
import 'package:unitec_os_app/services/auth_service.dart';
import 'package:unitec_os_app/services/sync_service.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/update/app_updater.dart';
import 'package:unitec_os_app/update/update_dialog.dart';
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  static const route = '/login';

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _auth = AuthService();
  final _url = TextEditingController(text: ApiConfig.erpBaseUrl);
  final _usuario = TextEditingController();
  final _senha = TextEditingController();

  bool _manterConectado = false;
  bool _carregando = false;
  bool _aparelhoAprovado = false;
  bool _erpOnline = false;
  bool _modoOffline = false;
  bool _consultandoAtualizacao = false;
  String? _pairingCode;
  String? _statusAparelho;
  String? _erro;

  List<EmpresaOption> _empresas = [];
  EmpresaOption? _empresa;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _url.dispose();
    _usuario.dispose();
    _senha.dispose();
    super.dispose();
  }

  /// Último endereço do ERP aceito neste aparelho (o da abertura da tela, ou o confirmado).
  late String _urlConfirmada = ErpUrl.normalize(ApiConfig.erpBaseUrl);

  /// Mudar o endereço antes do login enviaria usuário/senha e o identificador do aparelho
  /// a outro servidor. Se o aparelho já tem vínculo com um ERP (sessão/credenciais
  /// offline), a troca só vale depois de o usuário confirmar. Retorna false e restaura
  /// o endereço anterior se recusar.
  Future<bool> _confirmarTrocaDeServidor() async {
    final nova = ErpUrl.normalize(_url.text);
    if (nova.isEmpty || nova == _urlConfirmada) return true;

    final temVinculo = (AppSession.serverUid ?? '').trim().isNotEmpty ||
        AppSession.offlineReady ||
        await CredentialStore.hasVerifier();
    if (!temVinculo) {
      _urlConfirmada = nova;
      return true;
    }
    if (!mounted) return false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Alterar servidor do ERP?'),
        content: Text(
          'Seu usuário e senha serão enviados para:\n\n$nova\n\n'
          'Continue somente se este for o endereço oficial do seu ERP.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Alterar'),
          ),
        ],
      ),
    );
    if (ok == true) {
      _urlConfirmada = nova;
      return true;
    }
    _url.text = _urlConfirmada;
    return false;
  }

  /// Mensagem segura para o usuário (sem despejar a exceção crua).
  String _mensagemDeFalha(Object e) {
    if (e is ApiException) return e.message;
    return 'Não foi possível concluir a conexão com o ERP. '
        'Verifique o endereço e a conexão e tente novamente.';
  }

  Future<void> _bootstrap() async {
    setState(() {
      _carregando = true;
      _erro = null;
      _modoOffline = false;
      _erpOnline = false;
      _manterConectado = AppSession.manterConectado;
    });

    await DeviceIdentity.ensureReady();
    if (!mounted) return;

    // Troca de servidor num aparelho que já tem vínculo exige confirmação explícita.
    await _confirmarTrocaDeServidor();
    if (!mounted) return;

    // Autorização local (padrão FV): não depende da API para reabrir.
    // NÃO restaura sessão a partir do cache — após Sair fica no login (como FV).
    final aprovadoLocal = DeviceIdentity.approvedCached;
    setState(() {
      _aparelhoAprovado = aprovadoLocal;
      _pairingCode = DeviceIdentity.pairingCodeCached;
      _statusAparelho = aprovadoLocal ? 'autorizado (local)' : 'pendente';
    });

    // Sem rede: não tenta descobrir servidor (evita ficar preso na API).
    if (aprovadoLocal && SyncService.instance.semRede) {
      await _aplicarModoOffline(
        mensagem: AppSession.manterConectado || AppSession.offlineReady
            ? 'Sem internet. Informe usuário e senha para entrar offline.'
            : 'Sem internet. Aparelho autorizado — use login offline se já '
                  'entrou online com Manter conectado neste aparelho.',
      );
      return;
    }

    // Já tem credencial offline: ping rápido; se falhar, entra no modo local.
    if (aprovadoLocal && await CredentialStore.hasVerifier()) {
      final pingOk = await _auth.ping();
      if (!pingOk) {
        await _aplicarModoOffline(
          mensagem:
              'ERP indisponível. Use usuário e senha para entrar offline '
              '(exige login online prévio com Manter conectado).',
        );
        return;
      }
    }

    try {
      final found = await _auth.discoverDevServer(preferred: _url.text);
      if (found == null) {
        _url.text = ApiConfig.erpBaseUrl;
        await _aplicarModoOffline(
          mensagem: aprovadoLocal
              ? 'ERP indisponível. Use login offline ou Continuar offline '
                    'se houver sessão neste aparelho.'
              : 'ERP indisponível. A autorização do aparelho exige conexão com o ERP.',
        );
        return;
      }
      _url.text = found;
      _urlConfirmada = ErpUrl.normalize(found);
      ApiConfig.setErpBaseUrl(found);
      await ApiConfig.saveUrl();
      _erpOnline = true;
      _modoOffline = false;
      await _registrarAparelho();
    } on ApiException catch (e) {
      if (e.isDeviceBlocked) {
        await DeviceIdentity.setApproved(false);
        if (!mounted) return;
        setState(() {
          _erro = e.message;
          _carregando = false;
          _aparelhoAprovado = false;
          _statusAparelho = 'não autorizado';
          _modoOffline = false;
        });
        _iniciarPolling();
        return;
      }
      // Indisponibilidade do ERP NÃO invalida sessão/autorização local.
      if (aprovadoLocal) {
        await _aplicarModoOffline(
          mensagem: 'ERP indisponível. Trabalho local liberado neste aparelho.',
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        _erro = e.message;
        _carregando = false;
      });
    } catch (e) {
      if (aprovadoLocal) {
        await _aplicarModoOffline(
          mensagem: 'ERP indisponível. Trabalho local liberado neste aparelho.',
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        _erro = _mensagemDeFalha(e);
        _carregando = false;
      });
    }
  }

  /// Offline com aparelho já autorizado: libera login/continuar sem esperar API.
  Future<void> _aplicarModoOffline({required String mensagem}) async {
    final aprovado = DeviceIdentity.approvedCached;
    if (!aprovado) {
      if (!mounted) return;
      setState(() {
        _modoOffline = true;
        _erpOnline = false;
        _aparelhoAprovado = false;
        _statusAparelho = 'pendente';
        _pairingCode = DeviceIdentity.pairingCodeCached;
        _erro = mensagem;
        _carregando = false;
      });
      return;
    }

    final empresas = await _auth.listarEmpresasCache();
    EmpresaOption? empresa;
    if (empresas.isNotEmpty) {
      if (AppSession.empresaId != null) {
        for (final e in empresas) {
          if (e.id == AppSession.empresaId) {
            empresa = e;
            break;
          }
        }
      }
      empresa ??= empresas.length == 1 ? empresas.first : empresa;
      if (empresa == null && AppSession.empresaNome != null) {
        final nome = AppSession.empresaNome!.toUpperCase();
        for (final e in empresas) {
          if (e.nome.toUpperCase() == nome) {
            empresa = e;
            break;
          }
        }
      }
      empresa ??= empresas.first;
    } else if (AppSession.empresaId != null) {
      empresa = EmpresaOption(
        id: AppSession.empresaId!,
        nome: (AppSession.empresaNome ?? 'EMPRESA').toUpperCase(),
      );
    }

    if (!mounted) return;
    setState(() {
      _modoOffline = true;
      _erpOnline = false;
      _aparelhoAprovado = true;
      _statusAparelho = 'autorizado (offline)';
      _pairingCode = DeviceIdentity.pairingCodeCached;
      _empresas = empresas.isNotEmpty
          ? empresas
          : (empresa != null ? [empresa] : <EmpresaOption>[]);
      _empresa = empresa;
      if (empresa != null) AppSession.empresaNome = empresa.nome;
      // Prefere o login digitado (campo), não o nome de exibição.
      if (_usuario.text.trim().isEmpty) {
        if (AppSession.loginCampo.isNotEmpty) {
          _usuario.text = AppSession.loginCampo;
        } else if (AppSession.usuarioLogin.isNotEmpty &&
            AppSession.usuarioLogin != 'USUÁRIO') {
          _usuario.text = AppSession.usuarioLogin;
        }
      }
      _erro = mensagem;
      _carregando = false;
    });
  }

  Future<void> _registrarAparelho() async {
    await DeviceIdentity.ensureReady();

    DeviceStatus status;
    try {
      // Já autorizado localmente: só confirma no servidor (padrão FV).
      if (DeviceIdentity.approvedCached) {
        try {
          status = await _auth.deviceStatus();
          if (!status.approved) {
            status = await _auth.registerDevice();
          }
        } on ApiException catch (e) {
          if (e.isOffline) {
            await _aplicarModoOffline(
              mensagem:
                  'ERP indisponível. Aparelho já autorizado — modo local ativo.',
            );
            return;
          }
          if (e.isDeviceBlocked) {
            await DeviceIdentity.setApproved(false);
            status = await _auth.registerDevice();
          } else {
            rethrow;
          }
        }
      } else {
        status = await _auth.registerDevice();
      }
    } on ApiException catch (e) {
      if (e.isOffline && DeviceIdentity.approvedCached) {
        await _aplicarModoOffline(
          mensagem:
              'ERP indisponível. Aparelho já autorizado — modo local ativo.',
        );
        return;
      }
      rethrow;
    }

    if (!mounted) return;
    setState(() {
      _pairingCode = status.pairingCode ?? DeviceIdentity.pairingCodeCached;
      _statusAparelho = status.status;
      _aparelhoAprovado = status.approved;
      _modoOffline = false;
      _erpOnline = true;
      _carregando = false;
      _erro = null;
    });

    if (status.approved) {
      await _carregarEmpresas();
      _iniciarPollingRevalidacao();
    } else {
      _iniciarPolling();
    }
  }

  void _iniciarPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (!SyncService.instance.podeTentarErp && !_erpOnline) return;
      try {
        final status = await _auth.deviceStatus();
        if (!mounted) return;
        setState(() {
          _pairingCode = status.pairingCode ?? _pairingCode;
          _statusAparelho = status.status;
          _aparelhoAprovado = status.approved;
          _modoOffline = false;
          _erpOnline = true;
          if (status.approved) _erro = null;
        });
        if (status.approved) {
          _poll?.cancel();
          await _carregarEmpresas();
          _iniciarPollingRevalidacao();
        }
      } on ApiException catch (e) {
        if (e.isDeviceBlocked && mounted) {
          setState(() {
            _aparelhoAprovado = false;
            _statusAparelho = 'não autorizado';
          });
        }
      } catch (_) {}
    });
  }

  /// Com aparelho já autorizado: reconsulta o ERP periodicamente quando online.
  void _iniciarPollingRevalidacao() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 45), (_) async {
      if (!SyncService.instance.podeTentarErp) return;
      final status = await _auth.revalidarAparelho();
      if (!mounted || status == null) return;
      if (!status.approved) {
        setState(() {
          _aparelhoAprovado = false;
          _statusAparelho = status.status;
          _erro = 'Aparelho não autorizado no ERP. Solicite nova autorização.';
        });
        _iniciarPolling();
      }
    });
  }

  Future<void> _carregarEmpresas({bool offline = false}) async {
    setState(() {
      _carregando = true;
      if (!_modoOffline) _erro = null;
    });
    try {
      final empresas = offline
          ? await _auth.listarEmpresasCache()
          : await _auth.listarEmpresas();
      if (!mounted) return;
      if (empresas.isEmpty && !offline) {
        final cached = await _auth.listarEmpresasCache();
        if (cached.isNotEmpty) {
          setState(() {
            _empresas = cached;
            _empresa = _escolherEmpresa(cached);
            AppSession.empresaNome = _empresa?.nome;
            _modoOffline = true;
            _carregando = false;
          });
          return;
        }
      }
      setState(() {
        _empresas = empresas;
        _empresa = _escolherEmpresa(empresas);
        AppSession.empresaNome = _empresa?.nome;
        _carregando = false;
      });
    } on ApiException catch (e) {
      final voltouEspera = await _auth.syncDeviceApprovalFromError(e);
      if (!mounted) return;
      if (voltouEspera) {
        setState(() {
          _aparelhoAprovado = false;
          _carregando = false;
          _erro = e.message;
        });
        _iniciarPolling();
        return;
      }
      if (e.isOffline || DeviceIdentity.approvedCached) {
        final cached = await _auth.listarEmpresasCache();
        if (cached.isNotEmpty) {
          setState(() {
            _empresas = cached;
            _empresa = _escolherEmpresa(cached);
            AppSession.empresaNome = _empresa?.nome;
            _modoOffline = true;
            _aparelhoAprovado = true;
            _erro = 'ERP indisponível. Empresas do cache local.';
            _carregando = false;
          });
          return;
        }
      }
      setState(() {
        _erro = e.isOffline
            ? 'ERP indisponível. Sem empresas em cache neste aparelho.'
            : e.message;
        _carregando = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _erro = 'Falha ao carregar empresas.';
        _carregando = false;
      });
    }
  }

  EmpresaOption? _escolherEmpresa(List<EmpresaOption> empresas) {
    if (empresas.isEmpty) return null;
    if (AppSession.empresaId != null) {
      for (final e in empresas) {
        if (e.id == AppSession.empresaId) return e;
      }
    }
    if (empresas.length == 1) return empresas.first;
    return _empresa != null && empresas.any((e) => e.id == _empresa!.id)
        ? _empresa
        : null;
  }

  /// Só com sessão ATIVA já carregada (token). Não promove cache offline.
  Future<void> _continuarOffline() async {
    if (!DeviceIdentity.approvedCached && !_aparelhoAprovado) {
      _toast('Aparelho ainda não autorizado. Conecte online para liberar.');
      return;
    }
    if (!AppSession.isLoggedIn) {
      _toast('Informe usuário e senha para entrar.');
      return;
    }
    AppSession.manterConectado = _manterConectado;
    await AppSession.persist();
    SyncService.instance.aposLogin();
    if (!mounted) return;
    Navigator.of(context).pushReplacementNamed(HomeScreen.route);
  }

  Future<void> _entrar() async {
    final usuario = _usuario.text.trim();
    final senha = _senha.text;
    final empresa = _empresa;

    if (!_aparelhoAprovado && !DeviceIdentity.approvedCached) {
      _toast(
        _modoOffline
            ? 'Aparelho ainda não autorizado. Conecte online para liberar.'
            : 'Aguarde a autorização do aparelho no ERP.',
      );
      return;
    }
    if (empresa == null) {
      _toast('Selecione a empresa.');
      return;
    }

    if (usuario.isEmpty || senha.isEmpty) {
      _toast('Informe usuário e senha.');
      return;
    }

    if (!await _confirmarTrocaDeServidor()) return;
    if (!mounted) return;

    setState(() => _carregando = true);
    final anterior = ApiConfig.erpBaseUrl;
    try {
      ApiConfig.setErpBaseUrl(_url.text);
      if (empresa.nome.trim().isNotEmpty) {
        AppSession.empresaNome = empresa.nome;
      }
      await _auth.login(
        usuario: usuario,
        senha: senha,
        empresaId: empresa.id,
        forcarOffline: _modoOffline || SyncService.instance.semRede,
        manterConectado: _manterConectado,
      );
      // Só abre a Home depois da persistência confirmada (feita dentro do login).
      await AuthDiag.snapshot('ui.antes_home');
      await ApiConfig.saveUrl();
      SyncService.instance.aposLogin();
      if (!mounted) return;
      Navigator.of(context).pushReplacementNamed(HomeScreen.route);
    } on ApiException catch (e) {
      await _auth.syncDeviceApprovalFromError(e);
      if (e.isDeviceBlocked) {
        if (!mounted) return;
        setState(() {
          _aparelhoAprovado = false;
          _statusAparelho = 'não autorizado';
          _erro = e.message;
        });
        _iniciarPolling();
        _toast(e.message);
      } else if (e.isOffline) {
        ApiConfig.setErpBaseUrl(anterior);
        _url.text = ApiConfig.erpBaseUrl;
        // Offline: tenta login local com hash+token (sem contornar autenticação).
        try {
          await _auth.login(
            usuario: usuario,
            senha: senha,
            empresaId: empresa.id,
            forcarOffline: true,
            manterConectado: _manterConectado,
          );
          SyncService.instance.aposLogin();
          if (!mounted) return;
          Navigator.of(context).pushReplacementNamed(HomeScreen.route);
        } on ApiException catch (offlineErr) {
          if (mounted) setState(() {});
          _toast(
            AuthDiag.lastGate == null
                ? offlineErr.message
                : '${offlineErr.message}\nGate: ${AuthDiag.lastGate}',
          );
        }
      } else {
        _toast(e.message);
      }
    } catch (_) {
      ApiConfig.setErpBaseUrl(anterior);
      _url.text = ApiConfig.erpBaseUrl;
      try {
        await _auth.login(
          usuario: usuario,
          senha: senha,
          empresaId: empresa.id,
          forcarOffline: true,
          manterConectado: _manterConectado,
        );
        SyncService.instance.aposLogin();
        if (!mounted) return;
        Navigator.of(context).pushReplacementNamed(HomeScreen.route);
      } catch (e) {
        if (mounted) setState(() {});
        final base = e is ApiException
            ? e.message
            : 'ERP não respondeu. Sem sessão offline válida neste aparelho.';
        _toast(
          AuthDiag.lastGate == null
              ? base
              : '$base\nGate: ${AuthDiag.lastGate}',
        );
      }
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _abrirConfiguracao() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        return Padding(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 4,
            bottom: MediaQuery.viewInsetsOf(ctx).bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Configuração do servidor',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.text,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _url,
                enabled: !_carregando,
                decoration: InputDecoration(
                  labelText: 'URL do ERP',
                  hintText: 'https://loja.unierp.uk',
                  prefixIcon: const Icon(Icons.dns_outlined),
                  helperText:
                      'Túnel Cloudflare / unierp.uk: só HTTPS, sem :8000.\n'
                      'Ex.: https://minimercadoayalamatriz.unierp.uk',
                ),
                keyboardType: TextInputType.url,
                onSubmitted: (_) async {
                  Navigator.of(ctx).pop();
                  await _bootstrap();
                },
              ),
              const SizedBox(height: 8),
              Text(
                'Conectando em: ${ApiConfig.erpBaseUrl}',
                style: const TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
              const SizedBox(height: 6),
              Text(
                'Versão ${AppVersion.label}',
                style: const TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _carregando
                    ? null
                    : () async {
                        Navigator.of(ctx).pop();
                        await _bootstrap();
                      },
                icon: const Icon(Icons.sync),
                label: const Text('Conectar / atualizar aparelho'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 4, 0),
              child: Row(
                children: [
                  const Spacer(),
                  _botaoAtualizar(),
                  const SizedBox(width: 2),
                  IconButton(
                    tooltip: 'Configuração do servidor',
                    onPressed: _carregando ? null : _abrirConfiguracao,
                    icon: const Icon(Icons.settings_outlined),
                    color: AppTheme.primaryBlue,
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.manual,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: constraints.maxHeight - 8,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text(
                                'UNI SISTEMAS',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: AppTheme.primaryBlue,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1.2,
                                ),
                              ),
                              const SizedBox(height: 6),
                              const Text(
                                'Unitec OS',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: AppTheme.primaryBlueDark,
                                  fontSize: 28,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Versão ${AppVersion.label}',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: AppTheme.muted,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (AuthDiag.lastGate != null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  'Gate offline: ${AuthDiag.lastGate}',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFB45309),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 16),
                              if (_erro != null) ...[
                                Text(
                                  _erro!,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Color(0xFFB45309),
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],
                              if (AppSession.isLoggedIn &&
                                  (_aparelhoAprovado ||
                                      DeviceIdentity.approvedCached)) ...[
                                ElevatedButton(
                                  onPressed: _carregando
                                      ? null
                                      : _continuarOffline,
                                  child: Text(
                                    _modoOffline
                                        ? 'Continuar offline'
                                        : 'Continuar com sessão local',
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],
                              if (!_aparelhoAprovado) ...[
                                Card(
                                  child: Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: Column(
                                      children: [
                                        Text(
                                          _modoOffline
                                              ? 'ERP indisponível'
                                              : 'Aguardando autorização do aparelho',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        if (!_modoOffline) ...[
                                          Text(
                                            'Código: ${_pairingCode ?? '—'}',
                                            style: const TextStyle(
                                              fontSize: 22,
                                              fontWeight: FontWeight.w800,
                                              color: AppTheme.primaryBlue,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                        ],
                                        Text(
                                          'Aparelho: ${DeviceIdentity.shortId}',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: AppTheme.muted,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          'Status: ${_statusAparelho ?? (_modoOffline ? 'sem conexão' : 'pendente')}',
                                          style: const TextStyle(
                                            color: AppTheme.muted,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          _modoOffline
                                              ? 'Sem resposta do ERP (rede/túnel). '
                                                    'A autorização local só é gravada após a 1ª liberação online.\n'
                                                    'OS e pendências deste aparelho permanecem salvas.'
                                              : 'No ERP: Terminais → aba Aparelhos → Autorizar (F2).\n'
                                                    'Valida 1 vez. O código não muda ao sair e voltar.',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.muted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ] else ...[
                                DropdownButtonFormField<EmpresaOption>(
                                  key: ValueKey(_empresa?.id ?? 'empresa-none'),
                                  initialValue: _empresa,
                                  decoration: const InputDecoration(
                                    labelText: 'Empresa',
                                    prefixIcon: Icon(Icons.business_outlined),
                                  ),
                                  items: _empresas
                                      .map(
                                        (e) => DropdownMenuItem(
                                          value: e,
                                          child: Text(
                                            e.nome,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: _carregando
                                      ? null
                                      : (v) => setState(() {
                                          _empresa = v;
                                          AppSession.empresaNome = v?.nome;
                                        }),
                                ),
                                const SizedBox(height: 12),
                                TextField(
                                  controller: _usuario,
                                  enabled: !_carregando,
                                  decoration: const InputDecoration(
                                    labelText: 'Usuário',
                                    prefixIcon: Icon(Icons.person_outline),
                                  ),
                                  textInputAction: TextInputAction.next,
                                ),
                                const SizedBox(height: 12),
                                TextField(
                                  controller: _senha,
                                  enabled: !_carregando,
                                  obscureText: true,
                                  decoration: const InputDecoration(
                                    labelText: 'Senha',
                                    prefixIcon: Icon(Icons.lock_outline),
                                  ),
                                  onSubmitted: (_) {
                                    if (!_carregando) _entrar();
                                  },
                                ),
                                const SizedBox(height: 8),
                                CheckboxListTile(
                                  value: _manterConectado,
                                  onChanged: _carregando
                                      ? null
                                      : (v) => setState(
                                          () => _manterConectado = v ?? false,
                                        ),
                                  contentPadding: EdgeInsets.zero,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  dense: true,
                                  title: const Text(
                                    'Manter conectado',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                ElevatedButton(
                                  onPressed: _carregando ? null : _entrar,
                                  child: _carregando
                                      ? const SizedBox(
                                          height: 22,
                                          width: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.4,
                                            color: Colors.white,
                                          ),
                                        )
                                      : Text(
                                          _modoOffline
                                              ? 'Entrar offline'
                                              : 'Entrar',
                                        ),
                                ),
                              ],
                              if (_carregando &&
                                  !_aparelhoAprovado &&
                                  _erro == null) ...[
                                const SizedBox(height: 16),
                                const Center(
                                  child: CircularProgressIndicator(),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _consultarAtualizacao() async {
    if (_consultandoAtualizacao) return;
    setState(() => _consultandoAtualizacao = true);
    try {
      final resultado = await AppUpdater.instance.consultar(forcar: true);
      if (!mounted) return;
      setState(() => _consultandoAtualizacao = false);
      final release = resultado.release;
      if (release != null) {
        await mostrarAtualizacaoDisponivel(context, release);
        return;
      }
      if (!mounted) return;
      final msg = resultado.falhou
          ? 'Não foi possível consultar a atualização. Verifique a internet.'
          : 'O aplicativo já está na versão mais recente.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (_) {
      if (!mounted) return;
      setState(() => _consultandoAtualizacao = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Não foi possível consultar a atualização. Verifique a internet.',
          ),
        ),
      );
    }
  }

  Widget _botaoAtualizar() {
    return Material(
      color: AppTheme.primaryBlue.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: _consultandoAtualizacao ? null : _consultarAtualizacao,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: AppTheme.primaryBlue.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_consultandoAtualizacao)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.primaryBlue,
                  ),
                )
              else
                const Icon(
                  Icons.system_update_alt,
                  size: 14,
                  color: AppTheme.primaryBlue,
                ),
              const SizedBox(width: 5),
              const Text(
                'Atualizar',
                style: TextStyle(
                  color: AppTheme.primaryBlue,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
