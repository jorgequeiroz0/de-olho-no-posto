import 'package:flutter_test/flutter_test.dart';
import 'package:postos_uberlandia_anp/logic/filters.dart';
import 'package:postos_uberlandia_anp/models/posto.dart';
Posto mk(String nome, String status, {double? lat, Map<String,double> precos = const {},
  List<String> apps = const [], String bandeira = 'Vibra', String bairro = 'Centro'}) =>
  Posto(nome: nome, cnpj: '12345678000199', bandeira: bandeira, endereco: 'Rua A',
    bairro: bairro, status: status, lat: lat, lon: lat == null ? null : -48.2,
    precos: precos.map((k, v) => MapEntry(
        k, PrecoInfo(v, fonte: 'anp_2026_12_22', dataColeta: '2026-12-22'))),
    apps: apps);
void main() {
  test('parsing com lat/lon nulo', () {
    final p = Posto.fromJson({'nome':'X','cnpj':'1','bandeira':'Vibra','endereco':'',
      'bairro':'','status':'nao','lat':null,'lon':null});
    expect(p.temCoords, isFalse);
  });
  test('busca sem acento', () {
    final ps = [mk('Posto São José', 'limpo', bairro: 'Santa Mônica')];
    expect(aplicarFiltros(ps, const Filtros(busca: 'sao jose')).length, 1);
    expect(aplicarFiltros(ps, const Filtros(busca: 'monica')).length, 1);
  });
  test('filtros combináveis', () {
    final ps = [mk('A','grave', precos: {'gasolina':6.0}, apps: ['kmv']),
                mk('B','grave'), mk('C','limpo', precos: {'gasolina':5.9})];
    final out = aplicarFiltros(ps, const Filtros(
      status: {'grave'}, soPreco: true, apps: {'kmv'}));
    expect(out.map((p) => p.nome), ['A']);
  });
  test('ordenação por menor preço', () {
    final ps = [mk('A','limpo', precos: {'gasolina':6.5}),
                mk('B','limpo', precos: {'gasolina':5.97})];
    final out = aplicarFiltros(ps, const Filtros(combustivel: 'gasolina'));
    expect(out.first.nome, 'B');
  });
  test('motivo da fiscalização via API e via seed', () {
    final api = Posto.fromJson({'nome':'X','cnpj':'1','bandeira':'Vibra',
      'endereco':'','bairro':'','status':'grave',
      'fiscalizacoes':[{'periodo':'2 a 6/2/2026','status':'grave',
        'interdicao_cautelar':true,'motivo':'Gasolina fora de especificação'}]});
    expect(api.motivos.single.motivo, 'Gasolina fora de especificação');
    expect(api.motivos.single.interdicao, isTrue);
    expect(Posto.fromJson(api.toJson()).motivos.single.periodo, '2 a 6/2/2026');
    final seed = Posto.fromJson({'nome':'Y','cnpj':'2','bandeira':'Ale',
      'endereco':'','bairro':'','status':'formal',
      'detalhes':['9 a 13/3/2026: Termodensímetro EHC sem funcionamento']});
    expect(seed.motivos.single.periodo, '9 a 13/3/2026');
    expect(seed.motivos.single.motivo, contains('Termodensímetro'));
  });
  test('regra dos 70%', () {
    expect(regra70(mk('A','limpo', precos: {'etanol':4.2,'gasolina':6.0})),
      closeTo(0.70, 0.001));
    expect(regra70(mk('B','limpo')), isNull);
  });
}
