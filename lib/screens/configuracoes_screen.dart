import 'package:flutter/material.dart';
import 'package:unitec_os_app/config/api_config.dart';
import 'package:unitec_os_app/config/app_version.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';
import 'package:unitec_os_app/widgets/diag_log_sheet.dart';

/// Configurações do app (diagnóstico e informações).
class ConfiguracoesScreen extends StatelessWidget {
  const ConfiguracoesScreen({super.key});

  static const route = '/configuracoes';

  @override
  Widget build(BuildContext context) {
    final via = ApiConfig.urlEhTunel ? 'Túnel / nuvem' : 'Rede local';
    return Scaffold(
      backgroundColor: FvBrand.bg,
      appBar: AppBar(
        title: const Text('Configurações'),
        backgroundColor: FvBrand.blue,
        foregroundColor: Colors.white,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: AppTheme.border),
            ),
            child: ListTile(
              leading: const Icon(Icons.bug_report_outlined, color: FvBrand.blue),
              title: const Text(
                'Log de diagnóstico',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                'Erros de rede, túnel, sync, fotos, API e SQLite',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => mostrarLogDiagnostico(context),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: AppTheme.border),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Servidor',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    ApiConfig.erpBaseUrl,
                    style: const TextStyle(fontSize: 13, color: AppTheme.text),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    via,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.muted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Versão ${AppVersion.label}',
                    style: const TextStyle(fontSize: 12, color: AppTheme.muted),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
