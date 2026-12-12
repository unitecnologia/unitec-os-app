class ClienteResumo {
  const ClienteResumo({
    required this.id,
    required this.nome,
    this.fantasia = '',
    this.telefone = '',
    this.email = '',
    this.cpfCnpj = '',
    this.cep = '',
    this.endereco = '',
    this.enderecoCompleto = '',
    this.numero = '',
    this.bairro = '',
    this.cidade = '',
    this.uf = '',
  });

  final int id;
  final String nome;
  final String fantasia;
  final String telefone;
  final String email;
  final String cpfCnpj;
  final String cep;
  final String endereco;
  final String enderecoCompleto;
  final String numero;
  final String bairro;
  final String cidade;
  final String uf;

  String get cidadeUf {
    return [cidade, uf]
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .join(' - ');
  }

  String get enderecoLista {
    final n = numero.trim();
    return [
      endereco.trim(),
      if (n.isNotEmpty) 'nº $n',
      bairro.trim(),
      cidade.trim(),
      uf.trim(),
    ].where((e) => e.isNotEmpty).join(', ');
  }

  factory ClienteResumo.fromJson(Map<String, dynamic> json) {
    return ClienteResumo(
      id: json['id'] is int ? json['id'] as int : int.parse('${json['id']}'),
      nome: '${json['nome'] ?? json['nome_razao'] ?? ''}',
      fantasia: '${json['fantasia'] ?? json['apelido_fantasia'] ?? ''}',
      telefone: '${json['telefone'] ?? json['fone1'] ?? ''}',
      email: '${json['email'] ?? ''}',
      cpfCnpj: '${json['cpf_cnpj'] ?? ''}',
      cep: '${json['cep'] ?? ''}',
      endereco: '${json['endereco'] ?? ''}',
      enderecoCompleto: '${json['endereco_completo'] ?? json['endereco'] ?? ''}',
      numero: '${json['numero'] ?? ''}',
      bairro: '${json['bairro'] ?? ''}',
      cidade: '${json['cidade'] ?? json['cidade_nome'] ?? ''}',
      uf: '${json['uf'] ?? ''}',
    );
  }
}
