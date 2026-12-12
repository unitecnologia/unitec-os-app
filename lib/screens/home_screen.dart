import 'package:flutter/material.dart';
import 'package:unitec_os_app/config/app_version.dart';
import 'package:unitec_os_app/data/local/app_database.dart';
import 'package:unitec_os_app/screens/consulta_catalogo_screen.dart';
import 'package:unitec_os_app/screens/login_screen.dart';
import 'package:unitec_os_app/screens/minhas_os_screen.dart';
import 'package:unitec_os_app/screens/nova_os_screen.dart';
import 'package:unitec_os_app/services/auth_service.dart';
import 'package:unitec_os_app/services/sync_service.dart';
import 'package:unitec_os_app/session/app_session.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';
import 'package:unitec_os_app/ui/home_menu_card.dart';
import 'package:unitec_os_app/update/app_updater.dart';
import 'package:unitec_os_app/update/update_dialog.dart';

/// Tela inicial — padrão visual do App Vendas Internas, adaptada ao OS.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  static const route = '/home';

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _sync = SyncService.instance;
  final _auth = AuthService();
  final _db = AppDatabase.instance;

  int _produtos = 0;
  int _clientes = 0;
  int _osAbertas = 0;

  @override
  void initState() {
    super.initState();
    _sync.addListener(_onSyncChanged);
    _atualizarContadores();
  }

  @override
  void dispose() {
    _sync.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSyncChanged() {
    if (!mounted) return;
    if (_sync.syncing) {
      setState(() {});
      return;
    }
    _atualizarContadores();
  }

  Future<void> _atualizarContadores() async {
    final produtos = await _db.countProdutosLocal();
    final clientes = await _db.countClientesLocal();
    final osAbertas = await _db.countOsAbertasLocal();
    if (!mounted) return;
    setState(() {
      _produtos = produtos;
      _clientes = clientes;
      _osAbertas = osAbertas;
    });
  }

  Future<void> _abrir(Widget tela) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => tela));
    await _atualizarContadores();
  }

  Future<void> _sincronizar() async {
    await _sync.tentarSincronizar();
    await _atualizarContadores();
  }

  Future<void> _verificarUpdate() async {
    final r = await AppUpdater.instance.consultar(forcar: true);
    if (!mounted) return;
    if (r.release != null) {
      await mostrarAtualizacaoDisponivel(context, r.release!);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          r.falhou
              ? 'Não foi possível verificar atualização.'
              : 'Aplicativo já está na versão mais recente.',
        ),
      ),
    );
  }

  Future<void> _confirmarSair() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sair'),
        content: const Text('Deseja encerrar a sessão?'),
        actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        actions: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: FvBrand.blue,
                    side: const BorderSide(color: FvBrand.blue, width: 1.6),
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Cancelar'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFD32F2F),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.logout, size: 20),
                  label: const Text('Sair'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _auth.logout();
    if (!mounted) return;
    Navigator.of(context).pushReplacementNamed(LoginScreen.route);
  }

  @override
  Widget build(BuildContext context) {
    final pendentes = _sync.pending;
    final itens = <_MenuItem>[
      _MenuItem(
        'Nova OS',
        Icons.note_add_rounded,
        FvBrand.blue,
        onTap: () => _abrir(const NovaOsScreen()),
        destaque: true,
      ),
      _MenuItem(
        'Minhas OS',
        Icons.assignment_outlined,
        const Color(0xFF6366F1),
        onTap: () => _abrir(const MinhasOsScreen()),
      ),
      _MenuItem(
        'Clientes',
        Icons.people_alt_rounded,
        const Color(0xFF0D9488),
        onTap: () =>
            _abrir(const ConsultaCatalogoScreen(tipo: ConsultaTipo.clientes)),
      ),
      _MenuItem(
        'Produtos /\nConsulta',
        Icons.inventory_2_rounded,
        const Color(0xFF2563EB),
        onTap: () =>
            _abrir(const ConsultaCatalogoScreen(tipo: ConsultaTipo.produtos)),
      ),
      _MenuItem(
        'Sincronizar',
        Icons.sync_rounded,
        FvBrand.blue,
        onTap: _sincronizar,
      ),
      _MenuItem(
        'Sair',
        Icons.logout_rounded,
        const Color(0xFFDC2626),
        onTap: _confirmarSair,
      ),
    ];

    return Scaffold(
      backgroundColor: FvBrand.bg,
      body: RefreshIndicator(
        onRefresh: () async {
          await _sincronizar();
        },
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: _Header(onVerificarUpdate: _verificarUpdate),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: _SyncCard(sync: _sync, onSync: _sincronizar),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Row(
                  children: [
                    _MiniStat(
                      label: 'Produtos',
                      value: _produtos,
                      icon: Icons.inventory_2_rounded,
                      color: FvBrand.blue,
                    ),
                    const SizedBox(width: 10),
                    _MiniStat(
                      label: 'Clientes',
                      value: _clientes,
                      icon: Icons.people_alt_rounded,
                      color: FvBrand.green,
                    ),
                    const SizedBox(width: 10),
                    _MiniStat(
                      label: 'OS abertas',
                      value: _osAbertas,
                      icon: Icons.assignment_outlined,
                      color: const Color(0xFF6366F1),
                    ),
                  ],
                ),
              ),
            ),
            if (pendentes > 0)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: Material(
                    color: const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _abrir(const MinhasOsScreen()),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.cloud_upload_outlined,
                              color: Color(0xFFC2410C),
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Itens pendentes de envio: $pendentes',
                                style: const TextStyle(
                                  color: Color(0xFF9A3412),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                            const Icon(
                              Icons.chevron_right,
                              color: Color(0xFFC2410C),
                              size: 20,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                16,
                24 + MediaQuery.paddingOf(context).bottom,
              ),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.45,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, i) => HomeMenuCard(
                    label: itens[i].label,
                    icon: itens[i].icon,
                    color: itens[i].color,
                    onTap: itens[i].onTap,
                    destaque: itens[i].destaque,
                  ),
                  childCount: itens.length,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onVerificarUpdate});

  final VoidCallback onVerificarUpdate;

  @override
  Widget build(BuildContext context) {
    final empresa = (AppSession.empresaNome ?? '').trim().isEmpty
        ? 'UNITEC OS'
        : AppSession.empresaNome!.toUpperCase();
    final usuario = AppSession.usuarioLogin.trim().isEmpty
        ? 'USUÁRIO'
        : AppSession.usuarioLogin.toUpperCase();
    final tecnico = AppSession.tecnico.trim().isEmpty
        ? usuario
        : AppSession.tecnico.toUpperCase();
    final estoque = (AppSession.estoqueNome ?? '').trim().isEmpty
        ? '—'
        : AppSession.estoqueNome!.toUpperCase();

    return Container(
      decoration: const BoxDecoration(
        color: FvBrand.blue,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 4, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: Colors.white,
                ),
                child: const Icon(
                  Icons.assignment_outlined,
                  color: FvBrand.blue,
                  size: 26,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      empresa,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    _metaLinha(Icons.person_outline, 'Usuário', usuario),
                    const SizedBox(height: 2),
                    _metaLinha(Icons.build_outlined, 'Técnico', tecnico),
                    const SizedBox(height: 2),
                    _metaLinha(Icons.inventory_2_outlined, 'Estoque', estoque),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        kAppVersionLabel,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Verificar atualização',
                icon: const Icon(
                  Icons.system_update_alt,
                  color: Colors.white,
                  size: 22,
                ),
                onPressed: onVerificarUpdate,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _metaLinha(IconData icon, String label, String valor) {
    return Row(
      children: [
        Icon(icon, color: Colors.white70, size: 13),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            '$label: $valor',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11.5,
              height: 1.2,
            ),
          ),
        ),
      ],
    );
  }
}

class _MenuItem {
  _MenuItem(
    this.label,
    this.icon,
    this.color, {
    required this.onTap,
    this.destaque = false,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final bool destaque;
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String label;
  final int value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        decoration: FvBrand.surfaceCard(radius: 14),
        child: Column(
          children: [
            HomeMenuIconFlat(icon: icon, color: color, size: 36),
            const SizedBox(height: 6),
            Text(
              '$value',
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: Color(0xFF1E293B),
              ),
            ),
            Text(
              label,
              style: const TextStyle(
                fontSize: 10,
                color: Color(0xFF64748B),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SyncCard extends StatelessWidget {
  const _SyncCard({required this.sync, required this.onSync});

  final SyncService sync;
  final Future<void> Function() onSync;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final Color color;
        final String label;
        String? extra;
        if (sync.syncing) {
          color = Colors.blue;
          label = 'Sincronizando...';
        } else if (sync.semRede || !sync.online) {
          color = Colors.orange;
          label = sync.semRede ? 'Sem internet' : 'ERP offline';
          extra = 'Catálogo local disponível · envio exige rede';
        } else if (sync.comErro) {
          color = Colors.deepOrange;
          final n = sync.bloqueados;
          label = n == 1 ? '1 pendência com erro' : '$n pendências com erro';
          extra = 'Os dados estão guardados. Abra a OS para ver o motivo '
              'ou toque em atualizar para tentar de novo.';
        } else if (sync.lastError != null && sync.lastError!.isNotEmpty) {
          color = Colors.red;
          label = 'Erro de sincronização';
          extra = sync.lastError;
        } else {
          color = FvBrand.green;
          label = 'Sincronizado';
        }

        final last = sync.lastSyncAt;
        final lastTxt = last == null
            ? '—'
            : '${last.hour.toString().padLeft(2, '0')}:'
                  '${last.minute.toString().padLeft(2, '0')}';
        final subtitle = extra == null || extra.isEmpty
            ? 'Última sincronização: $lastTxt'
            : 'Última sincronização: $lastTxt\n$extra';

        return DecoratedBox(
          decoration: FvBrand.surfaceCard(radius: 14),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 2,
            ),
            leading: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: sync.syncing
                  ? Padding(
                      padding: const EdgeInsets.all(10),
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: color,
                      ),
                    )
                  : Icon(
                      sync.online && !sync.semRede
                          ? Icons.sync_rounded
                          : Icons.cloud_off_rounded,
                      color: color,
                      size: 22,
                    ),
            ),
            title: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            subtitle: Text(
              subtitle,
              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
            ),
            isThreeLine: extra != null && extra.isNotEmpty,
            trailing: IconButton(
              icon: Icon(Icons.refresh_rounded, color: color),
              onPressed: onSync,
            ),
          ),
        );
      },
    );
  }
}
