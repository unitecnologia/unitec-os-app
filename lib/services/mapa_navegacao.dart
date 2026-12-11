import 'package:flutter/material.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';
import 'package:url_launcher/url_launcher.dart';

/// Abre navegação externa (Google Maps / Waze) — padrão Força de Vendas.
class MapaNavegacao {
  static Future<void> abrir(
    BuildContext context, {
    required String endereco,
  }) async {
    final destino = endereco.trim();
    if (destino.isEmpty || destino == '—') {
      _toast(context, 'Cliente sem endereço cadastrado.');
      return;
    }

    final escolha = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFCBD5E1),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const Text(
                'Abrir no mapa',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
              const SizedBox(height: 4),
              Text(
                destino,
                style: const TextStyle(color: Colors.black54, fontSize: 13),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE8F0FE),
                  child: Icon(Icons.map_outlined, color: FvBrand.blue),
                ),
                title: const Text('Google Maps'),
                onTap: () => Navigator.pop(ctx, 'google'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE3F2FD),
                  child: Icon(Icons.navigation_outlined, color: Color(0xFF33CCFF)),
                ),
                title: const Text('Waze'),
                onTap: () => Navigator.pop(ctx, 'waze'),
              ),
            ],
          ),
        ),
      ),
    );

    if (escolha == null || !context.mounted) return;

    final uri = escolha == 'waze'
        ? Uri.parse(
            'https://waze.com/ul?q=${Uri.encodeComponent(destino)}&navigate=yes',
          )
        : Uri.parse(
            'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(destino)}',
          );

    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      _toast(context, 'Não foi possível abrir o aplicativo de mapas.');
    }
  }

  static void _toast(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}
