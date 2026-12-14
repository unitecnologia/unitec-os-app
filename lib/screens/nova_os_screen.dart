import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:unitec_os_app/models/ordem_servico.dart';
import 'package:unitec_os_app/screens/detalhe_os_screen.dart';
import 'package:unitec_os_app/services/api_client.dart';
import 'package:unitec_os_app/services/os_service.dart';
import 'package:unitec_os_app/services/sync_service.dart';
import 'package:unitec_os_app/theme/app_theme.dart';
import 'package:unitec_os_app/utils/placa_veiculo.dart';

class NovaOsScreen extends StatefulWidget {
  const NovaOsScreen({super.key, this.clienteInicial});

  static const route = '/nova-os';

  /// Cliente já selecionado ao abrir (ex.: "Nova OS" a partir da lista de Clientes).
  /// Os demais campos ficam em branco, como no fluxo normal.
  final ClienteResumo? clienteInicial;

  @override
  State<NovaOsScreen> createState() => _NovaOsScreenState();
}

class _NovaOsScreenState extends State<NovaOsScreen> {
  final _osService = OsService();

  final _buscaCliente = TextEditingController();
  final _cliente = TextEditingController();
  final _fantasia = TextEditingController();
  final _cpfCnpj = TextEditingController();
  final _telefone = TextEditingController();
  final _email = TextEditingController();
  final _cep = TextEditingController();
  final _endereco = TextEditingController();
  final _numero = TextEditingController();
  final _bairro = TextEditingController();
  final _cidade = TextEditingController();
  final _uf = TextEditingController();

  final _buscaEquipamento = TextEditingController();
  final _equipamento = TextEditingController();
  final _modelo = TextEditingController();
  final _ano = TextEditingController();
  final _numeroSerie = TextEditingController();
  final _placa = TextEditingController();
  final _km = TextEditingController();
  final _cor = TextEditingController();
  final _chassi = TextEditingController();
  final _descricao2 = TextEditingController();
  final _problema = TextEditingController();

  final _buscaClienteFocus = FocusNode();
  final _cpfCnpjFocus = FocusNode();
  final _cepFocus = FocusNode();
  final _numeroFocus = FocusNode();
  final _buscaEquipFocus = FocusNode();
  final _placaFocus = FocusNode();

  int? _clienteId;
  List<ClienteResumo> _sugestoesCliente = [];
  List<OrdemServico> _sugestoesEquip = [];
  bool _buscandoCliente = false;
  bool _buscandoEquip = false;
  bool _buscandoCnpj = false;
  bool _buscandoCep = false;
  bool _consultandoPlaca = false;
  bool _salvando = false;
  bool _preenchendoAuto = false;
  bool _enderecoViaCnpj = false;
  bool _cadastroClienteAberto = false;
  bool _cadastroEquipAberto = false;
  String? _ultimoCnpjConsultado;
  String? _ultimoCepConsultado;
  String? _placaResolvida;
  final Set<String> _tocado = {};
  Timer? _debounceCliente;
  Timer? _debounceEquip;

  @override
  void initState() {
    super.initState();
    _buscaCliente.addListener(_onBuscaClienteChanged);
    _buscaEquipamento.addListener(_onBuscaEquipChanged);
    _cpfCnpjFocus.addListener(_onCpfCnpjFocusChanged);
    _cepFocus.addListener(_onCepFocusChanged);
    _placaFocus.addListener(_onPlacaFocusChanged);

    final inicial = widget.clienteInicial;
    if (inicial != null) {
      // Mesmo caminho de quem escolhe o cliente na pesquisa; depois descarta a busca
      // automática que o texto preenchido dispararia (não reabre a lista de sugestões).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _selecionarCliente(inicial);
        _debounceCliente?.cancel();
      });
    }
  }

  @override
  void dispose() {
    _debounceCliente?.cancel();
    _debounceEquip?.cancel();
    _buscaCliente.removeListener(_onBuscaClienteChanged);
    _buscaEquipamento.removeListener(_onBuscaEquipChanged);
    _cpfCnpjFocus.removeListener(_onCpfCnpjFocusChanged);
    _cepFocus.removeListener(_onCepFocusChanged);
    _placaFocus.removeListener(_onPlacaFocusChanged);
    _buscaCliente.dispose();
    _cliente.dispose();
    _fantasia.dispose();
    _cpfCnpj.dispose();
    _telefone.dispose();
    _email.dispose();
    _cep.dispose();
    _endereco.dispose();
    _numero.dispose();
    _bairro.dispose();
    _cidade.dispose();
    _uf.dispose();
    _buscaEquipamento.dispose();
    _equipamento.dispose();
    _modelo.dispose();
    _ano.dispose();
    _numeroSerie.dispose();
    _placa.dispose();
    _km.dispose();
    _cor.dispose();
    _chassi.dispose();
    _descricao2.dispose();
    _problema.dispose();
    _buscaClienteFocus.dispose();
    _cpfCnpjFocus.dispose();
    _cepFocus.dispose();
    _numeroFocus.dispose();
    _buscaEquipFocus.dispose();
    _placaFocus.dispose();
    super.dispose();
  }

  String _somenteDigitos(String v) => v.replaceAll(RegExp(r'\D'), '');

  bool _semConexao(Object e) {
    if (e is ApiException && e.isOffline) return true;
    final msg =
        e is ApiException ? e.message.toLowerCase() : e.toString().toLowerCase();
    return msg.contains('sem conexão') ||
        msg.contains('socket') ||
        msg.contains('host inacess') ||
        msg.contains('tls/ssl') ||
        msg.contains('tempo esgotado') ||
        msg.contains('network');
  }

  void _marcarTocado(String campo) {
    if (_preenchendoAuto) return;
    _tocado.add(campo);
  }

  void _setAuto(TextEditingController controller, String campo, String valor) {
    final v = valor.trim();
    if (v.isEmpty) return;
    if (_tocado.contains(campo)) return;
    _preenchendoAuto = true;
    controller.text = v;
    _preenchendoAuto = false;
  }

  void _focarNumero() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_cadastroClienteAberto) {
        _numeroFocus.requestFocus();
      }
    });
  }

  void _onBuscaClienteChanged() {
    _debounceCliente?.cancel();
    _debounceCliente =
        Timer(const Duration(milliseconds: 350), _buscarClientes);
  }

  void _onBuscaEquipChanged() {
    _debounceEquip?.cancel();
    _debounceEquip =
        Timer(const Duration(milliseconds: 350), _buscarEquipamentos);
  }

  void _onCpfCnpjFocusChanged() {
    if (!_cpfCnpjFocus.hasFocus) {
      unawaited(_aoDocumentoPronto());
    }
  }

  void _onCepFocusChanged() {
    if (!_cepFocus.hasFocus) {
      unawaited(_aoCepPronto());
    }
  }

  void _onPlacaFocusChanged() {
    if (!_placaFocus.hasFocus) {
      unawaited(_aoPlacaPronta(somenteLocal: true));
    }
  }

  Future<void> _aoPlacaPronta({required bool somenteLocal}) async {
    final placa = PlacaVeiculo.normalizar(_placa.text);
    if (!PlacaVeiculo.valida(placa)) {
      if (placa.isEmpty) _placaResolvida = null;
      return;
    }
    // Blur: só cadastro local (sem crédito). Botão Consultar: local → API.
    if (somenteLocal && placa == _placaResolvida) return;
    await _consultarPlaca(placa, somenteLocal: somenteLocal);
  }

  Future<void> _consultarPlacaPeloBotao() async {
    final placa = PlacaVeiculo.normalizar(_placa.text);
    if (!PlacaVeiculo.valida(placa)) {
      _toast('Informe uma placa válida (ABC1234 ou ABC1D23).');
      return;
    }
    await _consultarPlaca(placa, somenteLocal: false);
  }

  Future<void> _consultarPlaca(
    String placa, {
    required bool somenteLocal,
    bool forcarExterno = false,
  }) async {
    if (_consultandoPlaca) return;
    if (!SyncService.instance.podeTentarErp) {
      if (!somenteLocal) {
        _toast('Sem conexão com o ERP. Preencha o veículo manualmente.');
      }
      return;
    }

    setState(() => _consultandoPlaca = true);
    try {
      final result = await _osService.consultarPlaca(
        placa,
        somenteLocal: somenteLocal,
        forcarExterno: forcarExterno,
      );
      if (!mounted) return;
      if (!result.temDados) {
        if (!somenteLocal) {
          _toast(result.message.isNotEmpty
              ? result.message
              : 'Veículo não encontrado para esta placa.');
        }
        return;
      }
      // Placa trocada durante a consulta: descarta (evita misturar veículos).
      if (PlacaVeiculo.normalizar(_placa.text) != placa) return;
      _aplicarPreviewPlaca(placa, result.preview);
      if (!somenteLocal || result.fonte == 'local') {
        final msg = result.message.trim();
        if (msg.isNotEmpty) _toast(msg);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (somenteLocal && (e.isOffline || e.statusCode == 422)) return;
      _toast(e.message);
    } catch (_) {
      if (!mounted || somenteLocal) return;
      _toast('Não foi possível consultar a placa.');
    } finally {
      if (mounted) setState(() => _consultandoPlaca = false);
    }
  }

  void _aplicarPreviewPlaca(String placa, Map<String, String> preview) {
    setState(() {
      _preenchendoAuto = true;
      _placaResolvida = placa;
      _placa.text = placa;
      _equipamento.clear();
      _modelo.clear();
      _ano.clear();
      _cor.clear();
      _chassi.clear();

      final descricao = (preview['descricao'] ?? '').trim();
      final modelo = (preview['modelo'] ?? '').trim();
      final ano = (preview['ano'] ?? '').trim();
      final cor = (preview['cor'] ?? '').trim();
      final chassi = (preview['chassi'] ?? '').trim();

      if (descricao.isNotEmpty) {
        _equipamento.text = descricao.toUpperCase();
      }
      if (modelo.isNotEmpty) _modelo.text = modelo.toUpperCase();
      if (ano.isNotEmpty) _ano.text = ano;
      if (cor.isNotEmpty) _cor.text = cor.toUpperCase();
      if (chassi.isNotEmpty) _chassi.text = chassi.toUpperCase();
      _cadastroEquipAberto = true;
      _preenchendoAuto = false;
    });
  }

  Future<void> _buscarClientes() async {
    final termo = _buscaCliente.text.trim();
    if (termo.length < 2) {
      setState(() => _sugestoesCliente = []);
      return;
    }

    setState(() => _buscandoCliente = true);
    try {
      final lista = await _osService.buscarClientes(termo);
      if (!mounted) return;
      setState(() {
        _sugestoesCliente = lista;
        _buscandoCliente = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sugestoesCliente = [];
        _buscandoCliente = false;
      });
    }
  }

  Future<void> _buscarEquipamentos() async {
    final termo = _buscaEquipamento.text.trim();
    if (termo.length < 2) {
      setState(() => _sugestoesEquip = []);
      return;
    }

    setState(() => _buscandoEquip = true);
    try {
      final lista = await _osService.buscarEquipamentos(
        termo: termo,
        clienteId: _clienteId,
      );
      if (!mounted) return;
      setState(() {
        _sugestoesEquip = lista;
        _buscandoEquip = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sugestoesEquip = [];
        _buscandoEquip = false;
      });
    }
  }

  Future<void> _aoDocumentoPronto() async {
    final digits = _somenteDigitos(_cpfCnpj.text);
    if (digits.length == 11 || digits.length == 14) {
      try {
        final lista = await _osService.buscarClientes(digits);
        if (!mounted) return;
        final match = lista.where((c) {
          return _somenteDigitos(c.cpfCnpj) == digits;
        }).toList();
        if (match.isNotEmpty) {
          _selecionarCliente(match.first);
          return;
        }
      } catch (_) {}
    }

    if (digits.length == 14) {
      await _consultarCnpj(digits);
    }
  }

  Future<void> _consultarCnpj(String digits) async {
    if (_buscandoCnpj || digits == _ultimoCnpjConsultado) return;
    setState(() => _buscandoCnpj = true);
    try {
      final data = await _osService.consultarCnpj(digits);
      if (!mounted) return;
      _ultimoCnpjConsultado = digits;

      final razao = (data['nome_razao'] ?? '').trim();
      final fantasia = (data['apelido_fantasia'] ?? '').trim();
      final fone = (data['fone1'] ?? data['fone2'] ?? '').trim();
      final email = (data['email'] ?? '').trim();
      final cep = (data['cep'] ?? '').trim();
      final end = (data['endereco'] ?? '').trim();
      final num = (data['numero'] ?? '').trim();
      final bairro = (data['bairro'] ?? '').trim();
      final cidade = (data['cidade_nome'] ?? '').trim();
      final uf = (data['uf'] ?? '').trim();

      setState(() {
        _setAuto(_cliente, 'cliente', razao.toUpperCase());
        if (razao.isNotEmpty) {
          _clienteId = null;
          _buscaCliente.text = razao.toUpperCase();
        }
        _setAuto(_fantasia, 'fantasia', fantasia.toUpperCase());
        _setAuto(_telefone, 'telefone', fone);
        _setAuto(_email, 'email', email);
        if (cep.isNotEmpty) {
          _setAuto(_cep, 'cep', cep);
          _ultimoCepConsultado = _somenteDigitos(cep);
        }
        _setAuto(_endereco, 'endereco', end.toUpperCase());
        _setAuto(_numero, 'numero', num);
        _setAuto(_bairro, 'bairro', bairro.toUpperCase());
        _setAuto(_cidade, 'cidade', cidade.toUpperCase());
        _setAuto(_uf, 'uf', uf.toUpperCase());
        _enderecoViaCnpj = end.isNotEmpty ||
            bairro.isNotEmpty ||
            cidade.isNotEmpty ||
            uf.isNotEmpty;
        _sugestoesCliente = [];
        _cadastroClienteAberto = true;
        _buscandoCnpj = false;
      });

      _toast('Cadastro do CNPJ preenchido automaticamente.');
      if (_enderecoViaCnpj || cep.isNotEmpty) {
        _focarNumero();
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _buscandoCnpj = false);
      if (_semConexao(e)) {
        _toast('Sem conexão. Preencha o cadastro manualmente.');
      } else {
        _toast(e.message.trim().isEmpty ? 'CNPJ não encontrado.' : e.message);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _buscandoCnpj = false);
      _toast(_semConexao(e)
          ? 'Sem conexão. Preencha o cadastro manualmente.'
          : 'Não foi possível consultar o CNPJ.');
    }
  }

  Future<void> _aoCepPronto() async {
    final digits = _somenteDigitos(_cep.text);
    if (digits.length != 8 || digits == _ultimoCepConsultado || _buscandoCep) {
      return;
    }

    setState(() => _buscandoCep = true);
    try {
      final data = await _osService.consultarCep(digits);
      if (!mounted) return;
      _ultimoCepConsultado = digits;
      setState(() {
        _setAuto(_endereco, 'endereco', (data['endereco'] ?? '').trim());
        _setAuto(_bairro, 'bairro', (data['bairro'] ?? '').trim());
        _setAuto(_cidade, 'cidade', (data['cidade_nome'] ?? '').trim());
        _setAuto(_uf, 'uf', (data['uf'] ?? '').trim());
        final cepFmt = (data['cep'] ?? '').trim();
        if (cepFmt.isNotEmpty && !_tocado.contains('cep')) {
          _preenchendoAuto = true;
          _cep.text = cepFmt;
          _preenchendoAuto = false;
        }
        _buscandoCep = false;
      });
      _focarNumero();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _buscandoCep = false);
      if (_semConexao(e)) {
        _toast('Sem conexão. Preencha o endereço manualmente.');
      } else {
        _toast(e.message.trim().isEmpty ? 'CEP não encontrado.' : e.message);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _buscandoCep = false);
      if (_semConexao(e)) {
        _toast('Sem conexão. Preencha o endereço manualmente.');
      }
    }
  }

  void _selecionarCliente(ClienteResumo c) {
    setState(() {
      _preenchendoAuto = true;
      _clienteId = c.id;
      _cliente.text = c.nome;
      _buscaCliente.text = c.nome;
      if (c.cpfCnpj.isNotEmpty) {
        _cpfCnpj.text = c.cpfCnpj;
        _ultimoCnpjConsultado = _somenteDigitos(c.cpfCnpj);
      }
      if (c.email.isNotEmpty) _email.text = c.email;
      if (c.telefone.isNotEmpty) _telefone.text = c.telefone;
      if (c.cep.isNotEmpty) {
        _cep.text = c.cep;
        _ultimoCepConsultado = _somenteDigitos(c.cep);
      }
      if (c.endereco.isNotEmpty) _endereco.text = c.endereco;
      if (c.numero.isNotEmpty) _numero.text = c.numero;
      if (c.bairro.isNotEmpty) _bairro.text = c.bairro;
      if (c.cidade.isNotEmpty) _cidade.text = c.cidade;
      if (c.uf.isNotEmpty) _uf.text = c.uf;
      _sugestoesCliente = [];
      _enderecoViaCnpj = false;
      _cadastroClienteAberto = false;
      _preenchendoAuto = false;
    });
    _buscaClienteFocus.unfocus();
  }

  void _selecionarEquipamento(OrdemServico os) {
    setState(() {
      _preenchendoAuto = true;
      if (os.equipamento.trim().isNotEmpty) {
        _equipamento.text = os.equipamento;
      }
      if (os.modelo.trim().isNotEmpty) _modelo.text = os.modelo;
      if (os.ano.trim().isNotEmpty) _ano.text = os.ano;
      if (os.numeroSerie.trim().isNotEmpty) {
        _numeroSerie.text = os.numeroSerie;
      }
      if (os.placa.trim().isNotEmpty) _placa.text = os.placa;
      final placaNorm = PlacaVeiculo.normalizar(os.placa);
      _placaResolvida = PlacaVeiculo.valida(placaNorm) ? placaNorm : null;
      if (os.km != null) _km.text = '${os.km}';
      if (os.cor.trim().isNotEmpty) _cor.text = os.cor;
      if (os.chassi.trim().isNotEmpty) _chassi.text = os.chassi;
      if (os.descricao2.trim().isNotEmpty) {
        _descricao2.text = os.descricao2;
      }
      final rotulo = [
        if (os.equipamento.trim().isNotEmpty) os.equipamento.trim(),
        if (os.modelo.trim().isNotEmpty) os.modelo.trim(),
        if (os.placa.trim().isNotEmpty) os.placa.trim(),
      ].join(' · ');
      _buscaEquipamento.text = rotulo;
      _sugestoesEquip = [];
      _cadastroEquipAberto = false;
      _preenchendoAuto = false;
    });
    _buscaEquipFocus.unfocus();
  }

  void _aoAbrirCadastroCliente(bool aberto) {
    setState(() {
      _cadastroClienteAberto = aberto;
      if (aberto) {
        // Leva o texto da pesquisa para o campo de razão se ainda vazio.
        if (_cliente.text.trim().isEmpty &&
            _buscaCliente.text.trim().isNotEmpty) {
          _cliente.text = _buscaCliente.text.trim().toUpperCase();
        }
        _sugestoesCliente = [];
      }
    });
  }

  void _aoAbrirCadastroEquip(bool aberto) {
    setState(() {
      _cadastroEquipAberto = aberto;
      if (aberto) {
        if (_equipamento.text.trim().isEmpty &&
            _buscaEquipamento.text.trim().isNotEmpty) {
          _equipamento.text = _buscaEquipamento.text.trim().toUpperCase();
        }
        _sugestoesEquip = [];
      }
    });
  }

  Future<void> _salvar() async {
    // Se o usuário só digitou na busca e não abriu o cadastro, usa a busca.
    if (_cliente.text.trim().isEmpty && _buscaCliente.text.trim().isNotEmpty) {
      _cliente.text = _buscaCliente.text.trim();
    }

    final nome = _cliente.text.trim();
    if (nome.isEmpty) {
      _toast('Informe ou selecione o cliente.');
      return;
    }

    final docDigits = _somenteDigitos(_cpfCnpj.text);
    if (docDigits.isNotEmpty &&
        docDigits.length != 11 &&
        docDigits.length != 14) {
      _toast('CPF/CNPJ incompleto.');
      setState(() => _cadastroClienteAberto = true);
      return;
    }

    setState(() => _salvando = true);
    try {
      final kmDigits = _somenteDigitos(_km.text);
      final result = await _osService.criarOs(
        clienteId: _clienteId,
        cliente: nome,
        nomeFantasia: _fantasia.text,
        telefone: _telefone.text,
        email: _email.text,
        cpfCnpj: _cpfCnpj.text,
        cep: _cep.text,
        endereco: _endereco.text,
        numero: _numero.text,
        bairro: _bairro.text,
        cidade: _cidade.text,
        uf: _uf.text,
        equipamento: _equipamento.text,
        modelo: _modelo.text,
        ano: _ano.text,
        numeroSerie: _numeroSerie.text,
        placa: _placa.text,
        km: kmDigits.isEmpty ? null : int.tryParse(kmDigits),
        cor: _cor.text,
        chassi: _chassi.text,
        descricao2: _descricao2.text,
        problema: _problema.text,
      );
      if (!mounted) return;

      final msg = result.offline
          ? 'OS ${result.os.numero} salva offline (sincroniza depois).'
          : (result.clienteCriado
              ? 'OS ${result.os.numero} criada. Cliente novo cadastrado.'
              : 'OS ${result.os.numero} criada.');
      _toast(msg);

      Navigator.of(context).pushReplacementNamed(
        DetalheOsScreen.route,
        arguments: result.os.key,
      );
    } on ApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Falha ao salvar a OS.');
    } finally {
      if (mounted) setState(() => _salvando = false);
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Widget _campo({
    required TextEditingController controller,
    required String label,
    required String campoKey,
    FocusNode? focusNode,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    int maxLines = 1,
    int? maxLength,
    Widget? suffix,
    TextCapitalization textCapitalization = TextCapitalization.none,
    VoidCallback? onEditingComplete,
    ValueChanged<String>? onChanged,
    TextInputAction? textInputAction,
  }) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      enabled: !_salvando,
      maxLines: maxLines,
      maxLength: maxLength,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      textCapitalization: textCapitalization,
      textInputAction: textInputAction ?? TextInputAction.next,
      style: const TextStyle(fontSize: 14),
      onChanged: (v) {
        _marcarTocado(campoKey);
        onChanged?.call(v);
      },
      onEditingComplete: onEditingComplete,
      onSubmitted: (_) => onEditingComplete?.call(),
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        counterText: '',
        suffixIcon: suffix,
      ),
    );
  }

  Widget _gap([double h = 8]) => SizedBox(height: h);

  Widget _expansivel({
    required String titulo,
    required bool aberto,
    required ValueChanged<bool> onChanged,
    required List<Widget> filhos,
    String? subtitulo,
  }) {
    // Expansível controlado: controllers ficam no State (não perde dados ao recolher).
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: _salvando ? null : () => onChanged(!aberto),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          titulo,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: AppTheme.text,
                          ),
                        ),
                        if (subtitulo != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitulo,
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppTheme.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Icon(
                    aberto
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: AppTheme.primaryBlue,
                  ),
                ],
              ),
            ),
          ),
          if (aberto)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: filhos,
              ),
            ),
        ],
      ),
    );
  }

  String _rotuloEquipSugestao(OrdemServico os) {
    final partes = <String>[
      if (os.equipamento.trim().isNotEmpty) os.equipamento.trim(),
      if (os.modelo.trim().isNotEmpty) os.modelo.trim(),
    ];
    return partes.isEmpty ? 'Equipamento' : partes.join(' · ');
  }

  String _subEquipSugestao(OrdemServico os) {
    return [
      if (os.placa.trim().isNotEmpty) 'Placa ${os.placa.trim()}',
      if (os.numeroSerie.trim().isNotEmpty) 'Série ${os.numeroSerie.trim()}',
      if (os.ano.trim().isNotEmpty) 'Ano ${os.ano.trim()}',
      if (os.cliente.trim().isNotEmpty) os.cliente.trim(),
    ].join(' • ');
  }

  /// Já digitou algo? (cliente ou equipamento) — então sair sem salvar perderia dados.
  bool get _temDadosDigitados => [
        _buscaCliente,
        _cliente,
        _fantasia,
        _cpfCnpj,
        _telefone,
        _email,
        _cep,
        _endereco,
        _numero,
        _bairro,
        _cidade,
        _uf,
        _buscaEquipamento,
        _equipamento,
        _modelo,
        _ano,
        _numeroSerie,
        _placa,
        _km,
        _cor,
        _chassi,
        _descricao2,
        _problema,
      ].any((c) => c.text.trim().isNotEmpty);

  /// `true` = pode sair. Pergunta antes de descartar o que foi preenchido.
  Future<bool> _confirmarSaida() async {
    if (_salvando) return false;
    if (!_temDadosDigitados) return true;
    final sair = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Descartar nova OS?'),
        content: const Text(
          'Esta OS ainda não foi salva. Se sair agora, o que você preencheu será perdido.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Continuar editando'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Descartar'),
          ),
        ],
      ),
    );
    return sair == true;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final sair = await _confirmarSaida();
        if (!mounted || !sair) return;
        Navigator.of(context).pop();
      },
      child: _corpo(context),
    );
  }

  Widget _corpo(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Nova OS')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
        children: [
          TextField(
            controller: _buscaCliente,
            focusNode: _buscaClienteFocus,
            enabled: !_salvando,
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              labelText: 'Pesquisar cliente',
              hintText: 'Nome, fantasia ou documento',
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              suffixIcon: _buscandoCliente
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : const Icon(Icons.search, size: 20),
            ),
            textCapitalization: TextCapitalization.characters,
          ),
          if (_sugestoesCliente.isNotEmpty) ...[
            _gap(6),
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: _sugestoesCliente.take(8).map((c) {
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Text(
                      c.nome,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    subtitle: Text(
                      [
                        if (c.cpfCnpj.isNotEmpty) c.cpfCnpj,
                        if (c.telefone.isNotEmpty) c.telefone,
                        if (c.enderecoCompleto.isNotEmpty) c.enderecoCompleto,
                      ].join(' • '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11),
                    ),
                    onTap: () => _selecionarCliente(c),
                  );
                }).toList(),
              ),
            ),
          ],
          if (_clienteId != null || _cliente.text.trim().isNotEmpty) ...[
            _gap(6),
            Text(
              _clienteId != null
                  ? 'Cliente: ${_cliente.text.trim()}'
                  : 'Novo: ${_cliente.text.trim()}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppTheme.primaryBlue,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          _gap(8),
          _expansivel(
            titulo: 'Cadastrar novo cliente',
            aberto: _cadastroClienteAberto,
            onChanged: _aoAbrirCadastroCliente,
            subtitulo: 'CPF/CNPJ, endereço e contatos',
            filhos: [
              _campo(
                controller: _cpfCnpj,
                label: 'CPF ou CNPJ',
                campoKey: 'cpfCnpj',
                focusNode: _cpfCnpjFocus,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(14),
                ],
                onEditingComplete: () {
                  _cpfCnpjFocus.unfocus();
                  unawaited(_aoDocumentoPronto());
                },
                suffix: _buscandoCnpj
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : const Icon(Icons.badge_outlined, size: 20),
              ),
              _gap(),
              _campo(
                controller: _cliente,
                label: 'Razão Social / Cliente',
                campoKey: 'cliente',
                textCapitalization: TextCapitalization.characters,
                onChanged: (v) {
                  if (_clienteId != null &&
                      v.trim().toUpperCase() !=
                          _buscaCliente.text.trim().toUpperCase()) {
                    setState(() => _clienteId = null);
                  }
                },
              ),
              _gap(),
              _campo(
                controller: _fantasia,
                label: 'Nome Fantasia',
                campoKey: 'fantasia',
                textCapitalization: TextCapitalization.characters,
              ),
              _gap(),
              _campo(
                controller: _telefone,
                label: 'Telefone',
                campoKey: 'telefone',
                keyboardType: TextInputType.phone,
              ),
              _gap(),
              _campo(
                controller: _email,
                label: 'E-mail',
                campoKey: 'email',
                keyboardType: TextInputType.emailAddress,
              ),
              _gap(),
              _campo(
                controller: _cep,
                label: 'CEP',
                campoKey: 'cep',
                focusNode: _cepFocus,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(8),
                ],
                onEditingComplete: () {
                  _cepFocus.unfocus();
                  unawaited(_aoCepPronto());
                },
                onChanged: (_) {
                  if (!_preenchendoAuto) {
                    _enderecoViaCnpj = false;
                  }
                },
                suffix: _buscandoCep
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : const Icon(Icons.location_on_outlined, size: 20),
              ),
              _gap(),
              _campo(
                controller: _endereco,
                label: 'Endereço',
                campoKey: 'endereco',
                textCapitalization: TextCapitalization.characters,
              ),
              _gap(),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: _campo(
                      controller: _numero,
                      label: 'Número',
                      campoKey: 'numero',
                      focusNode: _numeroFocus,
                      keyboardType: TextInputType.text,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: _campo(
                      controller: _bairro,
                      label: 'Bairro',
                      campoKey: 'bairro',
                      textCapitalization: TextCapitalization.characters,
                    ),
                  ),
                ],
              ),
              _gap(),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _campo(
                      controller: _cidade,
                      label: 'Cidade',
                      campoKey: 'cidade',
                      textCapitalization: TextCapitalization.characters,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _campo(
                      controller: _uf,
                      label: 'UF',
                      campoKey: 'uf',
                      maxLength: 2,
                      textCapitalization: TextCapitalization.characters,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z]')),
                        LengthLimitingTextInputFormatter(2),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          _gap(12),
          TextField(
            controller: _buscaEquipamento,
            focusNode: _buscaEquipFocus,
            enabled: !_salvando,
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              labelText: 'Pesquisar equipamento / veículo',
              hintText: 'Descrição, placa, modelo ou nº série',
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              suffixIcon: _buscandoEquip
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : const Icon(Icons.search, size: 20),
            ),
            textCapitalization: TextCapitalization.characters,
          ),
          if (_sugestoesEquip.isNotEmpty) ...[
            _gap(6),
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: _sugestoesEquip.take(8).map((os) {
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Text(
                      _rotuloEquipSugestao(os),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    subtitle: Text(
                      _subEquipSugestao(os),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11),
                    ),
                    onTap: () => _selecionarEquipamento(os),
                  );
                }).toList(),
              ),
            ),
          ],
          if (_equipamento.text.trim().isNotEmpty ||
              _placa.text.trim().isNotEmpty) ...[
            _gap(6),
            Text(
              [
                if (_equipamento.text.trim().isNotEmpty)
                  _equipamento.text.trim(),
                if (_modelo.text.trim().isNotEmpty) _modelo.text.trim(),
                if (_placa.text.trim().isNotEmpty) _placa.text.trim(),
              ].join(' · '),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppTheme.primaryBlue,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          _gap(8),
          _expansivel(
            titulo: 'Cadastrar novo equipamento',
            aberto: _cadastroEquipAberto,
            onChanged: _aoAbrirCadastroEquip,
            subtitulo: 'Marca, modelo, placa, série e demais dados',
            filhos: [
              _campo(
                controller: _equipamento,
                label: 'Equipamento / Marca',
                campoKey: 'equipamento',
                textCapitalization: TextCapitalization.characters,
              ),
              _gap(),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _campo(
                      controller: _modelo,
                      label: 'Modelo',
                      campoKey: 'modelo',
                      textCapitalization: TextCapitalization.characters,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _campo(
                      controller: _ano,
                      label: 'Ano',
                      campoKey: 'ano',
                      keyboardType: TextInputType.text,
                      maxLength: 12,
                    ),
                  ),
                ],
              ),
              _gap(),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _campo(
                      controller: _placa,
                      label: 'Placa',
                      campoKey: 'placa',
                      focusNode: _placaFocus,
                      textCapitalization: TextCapitalization.characters,
                      maxLength: 8,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp(r'[a-zA-Z0-9]'),
                        ),
                        LengthLimitingTextInputFormatter(7),
                      ],
                      onEditingComplete: () => _placaFocus.unfocus(),
                      suffix: _consultandoPlaca
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : IconButton(
                              tooltip: 'Consultar placa',
                              icon: const Icon(Icons.search, size: 20),
                              onPressed: _salvando || _consultandoPlaca
                                  ? null
                                  : () => unawaited(_consultarPlacaPeloBotao()),
                            ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: _campo(
                      controller: _km,
                      label: 'KM',
                      campoKey: 'km',
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(7),
                      ],
                    ),
                  ),
                ],
              ),
              _gap(),
              _campo(
                controller: _numeroSerie,
                label: 'Nº Série / IMEI',
                campoKey: 'numeroSerie',
                textCapitalization: TextCapitalization.characters,
              ),
              _gap(),
              Row(
                children: [
                  Expanded(
                    child: _campo(
                      controller: _cor,
                      label: 'Cor',
                      campoKey: 'cor',
                      textCapitalization: TextCapitalization.characters,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: _campo(
                      controller: _chassi,
                      label: 'Chassi',
                      campoKey: 'chassi',
                      textCapitalization: TextCapitalization.characters,
                    ),
                  ),
                ],
              ),
              _gap(),
              _campo(
                controller: _descricao2,
                label: 'Complemento',
                campoKey: 'descricao2',
                textCapitalization: TextCapitalization.characters,
                maxLines: 2,
              ),
            ],
          ),
          _gap(12),
          _campo(
            controller: _problema,
            label: 'Problema informado',
            campoKey: 'problema',
            maxLines: 3,
          ),
          _gap(16),
          ElevatedButton(
            onPressed: _salvando ? null : _salvar,
            child: _salvando
                ? const SizedBox(
                    height: 22,
                    width: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: Colors.white,
                    ),
                  )
                : const Text('Salvar OS'),
          ),
          _gap(8),
          OutlinedButton(
            onPressed: _salvando ? null : () => Navigator.of(context).maybePop(),
            child: const Text('Cancelar'),
          ),
        ],
      ),
    );
  }
}
