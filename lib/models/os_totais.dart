import 'package:unitec_os_app/models/peca_os.dart';

/// Totais da OS alinhados ao ERP (ErpOrdemServicoFormPage::recalcTotais).
///
/// subgrupo = Σ(qtd * preco)
/// totalgrupo = subgrupo - Σ(desconto item) - desconto global (vl_desc_*)
class OsTotais {
  const OsTotais({
    required this.subtotalPecas,
    required this.subtotalServicos,
    required this.descontoItensPecas,
    required this.descontoItensServicos,
    required this.vlDescPecas,
    required this.vlDescServicos,
    required this.totalPecas,
    required this.totalServicos,
    required this.totalGeral,
  });

  final double subtotalPecas;
  final double subtotalServicos;
  final double descontoItensPecas;
  final double descontoItensServicos;
  final double vlDescPecas;
  final double vlDescServicos;
  final double totalPecas;
  final double totalServicos;
  final double totalGeral;

  double get descontoPecas =>
      _r2(descontoItensPecas + vlDescPecas);

  double get descontoServicos =>
      _r2(descontoItensServicos + vlDescServicos);

  double get subtotalGeral => _r2(subtotalPecas + subtotalServicos);

  static OsTotais fromItens({
    required List<PecaOs> pecas,
    required List<PecaOs> servicos,
    double vlDescPecas = 0,
    double vlDescServicos = 0,
  }) {
    final subP = _r2(pecas.fold<double>(0, (s, i) => s + i.bruto));
    final subS = _r2(servicos.fold<double>(0, (s, i) => s + i.bruto));
    final descP = _r2(pecas.fold<double>(0, (s, i) => s + i.desconto));
    final descS = _r2(servicos.fold<double>(0, (s, i) => s + i.desconto));
    final globP = vlDescPecas < 0 ? 0.0 : _r2(vlDescPecas);
    final globS = vlDescServicos < 0 ? 0.0 : _r2(vlDescServicos);
    final totP = _r2((subP - descP - globP).clamp(0.0, double.infinity));
    final totS = _r2((subS - descS - globS).clamp(0.0, double.infinity));

    return OsTotais(
      subtotalPecas: subP,
      subtotalServicos: subS,
      descontoItensPecas: descP,
      descontoItensServicos: descS,
      vlDescPecas: globP,
      vlDescServicos: globS,
      totalPecas: totP,
      totalServicos: totS,
      totalGeral: _r2(totP + totS),
    );
  }

  static double _r2(double v) => (v * 100).roundToDouble() / 100.0;
}
