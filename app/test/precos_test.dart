import 'package:flutter_test/flutter_test.dart';
import 'package:postos_uberlandia_anp/data/area_cache.dart';
import 'package:postos_uberlandia_anp/logic/filters.dart';
import 'package:postos_uberlandia_anp/models/posto.dart';

Posto daApi(Map<String, dynamic> precos) => Posto.fromJson({
      'nome': 'X', 'cnpj': '1', 'bandeira': 'Vibra', 'endereco': '',
      'bairro': '', 'status': 'nao', 'lat': -18.9, 'lon': -48.2,
      'precos': precos,
    });

void main() {
  group('fonte do preço (Baratão não é ANP)', () {
    test('só Baratão: temPrecoAnp falso, fora do filtro Só c/ preço ANP', () {
      final p = daApi({
        'gasolina': {'preco': 5.99, 'data_coleta': '2026-12-27',
            'fonte': 'baratao_2026_12_27'},
      });
      expect(p.temPrecoAnp, isFalse);
      expect(p.temPrecoBaratao, isTrue);
      expect(p.precosAnp, isEmpty);
      expect(p.precosBaratao.keys, ['gasolina']);
      expect(aplicarFiltros([p], const Filtros(soPreco: true)), isEmpty);
      expect(aplicarFiltros([p], const Filtros()), hasLength(1));
    });

    test('misto: ANP e Baratão separados, com data de cada um', () {
      final p = daApi({
        'gasolina': {'preco': 6.11, 'data_coleta': '2026-12-22',
            'fonte': 'anp_2026_12_22'},
        'etanol': {'preco': 4.29, 'data_coleta': '2026-12-27',
            'fonte': 'baratao_2026_12_27'},
      });
      expect(p.temPrecoAnp, isTrue);
      expect(p.temPrecoBaratao, isTrue);
      expect(p.precos['gasolina']!.dataColeta, '2026-12-22');
      expect(fmtDataColeta(p.precos['gasolina']!.dataColeta), '22/12/2026');
      expect(fmtDataColeta(p.precos['etanol']!.dataColeta), '27/12/2026');
      expect(p.coleta, '22/12/2026'); // coleta ANP, não a do Baratão
      expect(aplicarFiltros([p], const Filtros(soPreco: true)),
          hasLength(1));
    });

    test('fonte desconhecida não vira ANP', () {
      final p = daApi({
        'gasolina': {'preco': 6.0, 'data_coleta': '2026-12-22'},
      });
      expect(p.temPrecoAnp, isFalse);
      expect(p.precosOutros.keys, ['gasolina']);
    });

    test('seed/cache legado: numérico + coleta é ANP com data', () {
      final p = daApi({'gasolina': 6.59, 'etanol': 4.45,
          'coleta': '21/12/2026'});
      expect(p.temPrecoAnp, isTrue);
      expect(p.temPrecoBaratao, isFalse);
      expect(p.precos['gasolina']!.dataColeta, '21/12/2026');
      expect(p.coleta, '21/12/2026');
      expect(p.precoDe('etanol'), 4.45);
    });

    test('roundtrip toJson/fromJson preserva fonte e data (cache)', () {
      final p = daApi({
        'gasolina': {'preco': 6.11, 'data_coleta': '2026-12-22',
            'fonte': 'anp_2026_12_22'},
        'etanol': {'preco': 4.29, 'data_coleta': '2026-12-27',
            'fonte': 'baratao_2026_12_27'},
      });
      final q = Posto.fromJson(p.toJson());
      expect(q.precos, p.precos);
      expect(q.temPrecoAnp, isTrue);
      expect(q.temPrecoBaratao, isTrue);
      // E via célula do cache por área.
      final hit = AreaCache.decodeCell(
          AreaCache.encodeCell([p], DateTime.utc(2026, 12, 30)))!;
      expect(hit.postos.single.precos, p.precos);
    });

    test('mediasAnp local ignora Baratão', () {
      final anp = daApi({
        'gasolina': {'preco': 6.50, 'fonte': 'anp_2026_12_22',
            'data_coleta': '2026-12-22'},
      });
      final baratao = daApi({
        'gasolina': {'preco': 5.50, 'fonte': 'baratao_2026_12_27',
            'data_coleta': '2026-12-27'},
        'etanol': {'preco': 4.00, 'fonte': 'baratao_2026_12_27',
            'data_coleta': '2026-12-27'},
      });
      expect(mediasAnp([anp, baratao]), {'gasolina': 6.50});
    });

    test('regra70 só com etanol e gasolina da mesma fonte', () {
      final misto = daApi({
        'gasolina': {'preco': 6.00, 'fonte': 'anp_2026_12_22'},
        'etanol': {'preco': 4.20, 'fonte': 'baratao_2026_12_27'},
      });
      expect(regra70(misto), isNull);
      final baratao = daApi({
        'gasolina': {'preco': 6.00, 'fonte': 'baratao_2026_12_27'},
        'etanol': {'preco': 4.20, 'fonte': 'baratao_2026_12_27'},
      });
      expect(regra70Info(baratao)!.fonteLabel, 'Baratão');
      expect(regra70(baratao), closeTo(0.70, 0.001));
    });
  });

  group('interdição no seed (mesma regra da API)', () {
    Fiscalizacao detalhe(String motivo) =>
        Fiscalizacao.fromDetalhe('13/07 a 17/07/2026: $motivo', 'limpo');
    test('"sem auto/interdição/apreensão" não é interdição', () {
      expect(detalhe('fiscalizado, sem auto/interdição/apreensão')
          .interdicao, isFalse);
      expect(detalhe('sem interdição').interdicao, isFalse);
    });
    test('interdição de verdade conta', () {
      expect(detalhe('Interdição cautelar de bomba').interdicao, isTrue);
      expect(detalhe('bomba interditada por vazamento').interdicao, isTrue);
    });
  });

  group('cache enxuto', () {
    test('motivo truncado em ~300 no cache, status/período intactos', () {
      final longo = 'x' * 1000;
      final p = Posto.fromJson({
        'nome': 'X', 'cnpj': '1', 'bandeira': 'Vibra', 'endereco': '',
        'bairro': '', 'status': 'grave',
        'fiscalizacoes': [{'periodo': '2 a 6/2/2026', 'status': 'grave',
            'interdicao_cautelar': true, 'motivo': longo}],
      });
      final hit = AreaCache.decodeCell(
          AreaCache.encodeCell([p], DateTime.utc(2026, 12, 30)))!;
      final f = hit.postos.single.motivos.single;
      expect(f.motivo.length, lessThanOrEqualTo(301));
      expect(f.status, 'grave');
      expect(f.periodo, '2 a 6/2/2026');
      expect(f.interdicao, isTrue);
      // O objeto em memória não é truncado.
      expect(p.motivos.single.motivo.length, 1000);
    });
  });
}
