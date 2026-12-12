import 'package:flutter/material.dart';
import 'package:unitec_os_app/services/os_service.dart';
import 'package:unitec_os_app/ui/fv_brand.dart';
import 'package:unitec_os_app/ui/fv_format.dart';

class EstoqueLinhaGrid extends StatelessWidget {
  const EstoqueLinhaGrid({super.key, required this.produto});

  final ProdutoResumo produto;

  static const double _gap = 3;
  static const double _colChip = 54;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _celula('Cód.', produto.codigo, FvBrand.produtoCodigo, Colors.white),
        const SizedBox(width: _gap),
        _celula(
          'Atual',
          fmtEstoque(produto.estoque),
          FvBrand.estoqueAtual,
          Colors.white,
        ),
        const SizedBox(width: _gap),
        _celula(
          'Reserv.',
          fmtEstoque(produto.estoqueReservado),
          FvBrand.estoqueReservado,
          FvBrand.estoqueReservadoText,
        ),
        const SizedBox(width: _gap),
        _celula(
          'Disp.',
          fmtEstoque(produto.estoqueDisponivel),
          FvBrand.estoqueDisponivel,
          Colors.white,
        ),
      ],
    );
  }

  Widget _celula(String label, String valor, Color bg, Color fg) {
    return SizedBox(
      width: _colChip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          boxShadow: [
            BoxShadow(
              color: bg.withValues(alpha: 0.22),
              blurRadius: 1,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.clip,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w600,
                color: fg.withValues(alpha: 0.92),
                height: 1,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              valor,
              maxLines: 1,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: fg,
                height: 1,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Painel de estoque do detalhe (padrão FV).
class EstoquePainel extends StatelessWidget {
  const EstoquePainel({super.key, required this.produto});

  final ProdutoResumo produto;

  @override
  Widget build(BuildContext context) {
    final unidade = produto.unidade.trim();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Estoque',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Color(0xFF64748B),
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: _coluna(
                  'Atual',
                  fmtEstoque(produto.estoque),
                  unidade,
                  FvBrand.estoqueAtual,
                  Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _coluna(
                  'Reservado',
                  fmtEstoque(produto.estoqueReservado),
                  unidade,
                  FvBrand.estoqueReservado,
                  FvBrand.estoqueReservadoText,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _coluna(
                  'Disponível',
                  fmtEstoque(produto.estoqueDisponivel),
                  unidade,
                  FvBrand.estoqueDisponivel,
                  Colors.white,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _coluna(
    String titulo,
    String valor,
    String unidade,
    Color bg,
    Color fg,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: bg.withValues(alpha: 0.22),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        children: [
          Text(
            titulo,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w600,
              color: fg.withValues(alpha: 0.9),
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 2),
          Text(
            valor,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: fg,
            ),
            textAlign: TextAlign.center,
          ),
          if (unidade.isNotEmpty)
            Text(
              unidade,
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w600,
                color: fg.withValues(alpha: 0.85),
              ),
            ),
        ],
      ),
    );
  }
}
