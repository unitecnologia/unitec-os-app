import 'package:flutter/material.dart';

/// Cores do layout (Força de Vendas / Vendas Internas).
class FvBrand {
  FvBrand._();

  static const Color blue = Color(0xFF1565C0);
  static const Color green = Color(0xFF2E7D32);
  static const Color bg = Color(0xFFE4E9EF);
  static const Color surface = Color(0xFFFFFFFF);

  /// Rótulos dos cards do menu home (mesmo cálculo do Vendas Internas).
  static const double homeMenuLabelSize = 13.5 + (2 * 160 / 25.4);

  static List<BoxShadow> get cardShadow => const [
        BoxShadow(
          color: Color(0x1A0F172A),
          blurRadius: 10,
          offset: Offset(0, 3),
        ),
      ];

  static BoxDecoration surfaceCard({double radius = 12}) => BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: cardShadow,
      );

  static const Color estoqueAtual = Color(0xFF0F2847);
  static const Color estoqueReservado = Color(0xFFFFC107);
  static const Color estoqueReservadoText = Color(0xFF422006);
  static const Color estoqueDisponivel = Color(0xFF16A34A);
  static const Color produtoCodigo = Color(0xFF475569);
  static const Color precoVarejo = Color(0xFF16A34A);
}
