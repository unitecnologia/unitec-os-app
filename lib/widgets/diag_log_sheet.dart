import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:unitec_os_app/auth/auth_diag.dart';
import 'package:unitec_os_app/diag/app_diag.dart';
import 'package:unitec_os_app/theme/app_theme.dart';

/// Bottom sheet do Log de diagnóstico (login e Configurações).
Future<void> mostrarLogDiagnostico(BuildContext context) async {
  await AppDiag.init();
  await AuthDiag.snapshot('ui.diag');
  if (!context.mounted) return;

  final texto = AppDiag.dump();
  final gate = AppDiag.lastAuthGate;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) {
      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 4,
            bottom: MediaQuery.viewInsetsOf(ctx).bottom + 16,
          ),
          child: SizedBox(
            height: MediaQuery.sizeOf(ctx).height * 0.78,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Log de diagnóstico',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.text,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  gate == null
                      ? 'Último gate offline: (nenhum)'
                      : 'Último gate offline: $gate',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: gate == null
                        ? AppTheme.muted
                        : const Color(0xFFB45309),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Rede/túnel, sync, fotos, API e SQLite. Sem senhas ou tokens.',
                  style: TextStyle(fontSize: 12, color: AppTheme.muted),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppTheme.border),
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(10),
                      child: SelectableText(
                        texto,
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.35,
                          fontFamily: 'monospace',
                          color: AppTheme.text,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          await AppDiag.clear();
                          await AuthDiag.clear();
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Log limpo.')),
                            );
                          }
                        },
                        child: const Text('Limpar'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await SharePlus.instance.share(
                            ShareParams(
                              text: texto,
                              subject: 'Unitec OS — diagnóstico',
                            ),
                          );
                        },
                        icon: const Icon(Icons.share_outlined, size: 18),
                        label: const Text('Compartilhar'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: texto));
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Log copiado.'),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.copy, size: 18),
                        label: const Text('Copiar'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
