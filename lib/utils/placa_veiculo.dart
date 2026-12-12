/// Normalização / validação alinhadas ao ERP (`OsVeiculo`).
class PlacaVeiculo {
  PlacaVeiculo._();

  static String normalizar(String placa) {
    return placa.trim().toUpperCase().replaceAll(RegExp(r'[\s\-]'), '');
  }

  /// ABC1234 (antiga) ou ABC1D23 (Mercosul).
  static bool valida(String placa) {
    final p = normalizar(placa);
    return RegExp(r'^[A-Z]{3}[0-9]{4}$').hasMatch(p) ||
        RegExp(r'^[A-Z]{3}[0-9][A-Z][0-9]{2}$').hasMatch(p);
  }
}

/// Preview retornado por `POST /consulta-placa` (sem credenciais da Verifica Online).
class ConsultaPlacaResultado {
  const ConsultaPlacaResultado({
    required this.fonte,
    required this.message,
    required this.preview,
  });

  final String fonte; // local | api | nenhum
  final String message;
  final Map<String, String> preview;

  bool get temDados => preview.values.any((v) => v.trim().isNotEmpty);
}
