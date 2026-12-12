import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:unitec_os_app/auth/auth_diag.dart';
import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/config/app_version.dart';
import 'package:unitec_os_app/diag/app_diag.dart';
import 'package:unitec_os_app/screens/detalhe_os_screen.dart';
import 'package:unitec_os_app/screens/home_screen.dart';
import 'package:unitec_os_app/screens/login_screen.dart';
import 'package:unitec_os_app/screens/minhas_os_screen.dart';
import 'package:unitec_os_app/screens/nova_os_screen.dart';
import 'package:unitec_os_app/services/auth_service.dart';
import 'package:unitec_os_app/services/sync_service.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/update/app_updater.dart';
import 'package:unitec_os_app/update/update_dialog.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Oculta a barra preta de navegação do Android em todas as telas.
  await SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.manual,
    overlays: [SystemUiOverlay.top],
  );
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
    ),
  );

  // Mantém a tela ligada enquanto o app estiver aberto (igual Força de Vendas).
  await WakelockPlus.enable();

  await DeviceIdentity.ensureReady();
  await ApiConfig.loadSavedUrl();
  await AppDiag.init();
  await AppSession.load();
  try {
    await AppSession.aplicarEscopoDados();
  } catch (e) {
    AppDiag.erro(operacao: 'sqlite.escopo', message: '$e', error: e);
  }
  AuthService.registrarTratamentoDeRecusa();
  // Padrão FV: NÃO promove cachedToken → sessão no boot.
  // Fechar/reabrir com token ativo → Home; após Sair (token limpo) → Login.
  try {
    await AuthDiag.snapshot('boot');
  } catch (e) {
    AppDiag.erro(operacao: 'boot.snapshot', message: '$e', error: e);
  }
  try {
    await AppVersion.load();
  } catch (e) {
    AppDiag.erro(operacao: 'boot.versao', message: '$e', error: e);
  }
  // Falha de SQLite/rede na partida não pode impedir o app de abrir (nem apagar dados):
  // a tela de login/home continua disponível e o erro fica no diagnóstico.
  try {
    await SyncService.instance.start();
  } catch (e) {
    AppDiag.erro(operacao: 'sync.start', message: '$e', error: e);
  }
  runApp(const UnitecOsApp());
}

class UnitecOsApp extends StatefulWidget {
  const UnitecOsApp({super.key});

  @override
  State<UnitecOsApp> createState() => _UnitecOsAppState();
}

class _UnitecOsAppState extends State<UnitecOsApp> with WidgetsBindingObserver {
  final _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AuthService.sessaoRecusada.addListener(_aoSessaoRecusada);
    WidgetsBinding.instance.addPostFrameCallback((_) => _verificarAtualizacao());
  }

  /// ERP recusou/revogou a sessão: volta ao login (OS pendentes continuam guardadas).
  void _aoSessaoRecusada() {
    final nav = _navigatorKey.currentState;
    if (nav == null) return;
    nav.pushNamedAndRemoveUntil(LoginScreen.route, (_) => false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _navigatorKey.currentContext;
      if (ctx == null || !ctx.mounted) return;
      ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
        const SnackBar(
          content: Text(
            'O ERP encerrou esta sessão. Entre novamente. '
            'Suas OS pendentes continuam salvas neste aparelho.',
          ),
          duration: Duration(seconds: 6),
        ),
      );
    });
  }

  /// Ao abrir o app (no máximo 1x a cada 24 h): oferta a versão nova da GitHub Release.
  Future<void> _verificarAtualizacao() async {
    final release = await AppUpdater.instance.verificar();
    if (release == null || !mounted) return;
    final ctx = _navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    await mostrarAtualizacaoDisponivel(ctx, release);
  }

  @override
  void dispose() {
    AuthService.sessaoRecusada.removeListener(_aoSessaoRecusada);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      WakelockPlus.enable();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Padrão FV `_Root`: Home só com sessão ativa (token); Manter não bypassa login.
    final initial = AppSession.isLoggedIn && DeviceIdentity.approvedCached
        ? HomeScreen.route
        : LoginScreen.route;

    return MaterialApp(
      title: 'Unitec OS',
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      initialRoute: initial,
      routes: {
        LoginScreen.route: (_) => const LoginScreen(),
        HomeScreen.route: (_) => const HomeScreen(),
        MinhasOsScreen.route: (_) => const MinhasOsScreen(),
        NovaOsScreen.route: (_) => const NovaOsScreen(),
      },
      onGenerateRoute: (settings) {
        if (settings.name == DetalheOsScreen.route) {
          final raw = settings.arguments;
          final key = raw is String
              ? raw
              : (raw is int ? 's:$raw' : 's:${int.tryParse('$raw') ?? 0}');
          return MaterialPageRoute(
            builder: (_) => DetalheOsScreen(osKey: key),
            settings: settings,
          );
        }
        return null;
      },
    );
  }
}
