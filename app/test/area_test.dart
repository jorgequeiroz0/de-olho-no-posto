import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:postos_uberlandia_anp/data/area_cache.dart';
import 'package:postos_uberlandia_anp/data/repository.dart';
import 'package:postos_uberlandia_anp/logic/clustering.dart';
import 'package:postos_uberlandia_anp/logic/geo.dart';
import 'package:postos_uberlandia_anp/logic/search.dart';
import 'package:postos_uberlandia_anp/models/posto.dart';
import 'package:postos_uberlandia_anp/state/app_state.dart';

Posto mk(String cnpj, double lat, double lon,
        {String nome = 'Posto', String? municipio, String? uf,
        Map<String, double> precos = const {}}) =>
    Posto(nome: nome, cnpj: cnpj, bandeira: 'Vibra', endereco: 'Rua A',
        bairro: 'Centro', status: 'nao', lat: lat, lon: lon,
        municipio: municipio, uf: uf,
        precos: precos.map((k, v) => MapEntry(
            k, PrecoInfo(v, fonte: 'anp_2026_12_22',
                dataColeta: '2026-12-22'))));

class FakeRepo extends PostosRepository {
  List<Posto> bboxResult = [];
  List<Posto> municipioResult = [];
  List<Posto> buscaResult = [];
  bool buscaTruncado = false;
  Map<String, Map<String, double>> mediasPorMunicipio = {};
  Completer<Map<String, double>>? mediasGate;
  int bboxCalls = 0;
  Completer<List<Posto>>? bboxGate;
  Object? bboxError;
  @override Future<List<Posto>> fetchBBox(BBox bbox) async {
    bboxCalls++;
    if (bboxError != null) throw bboxError!;
    if (bboxGate != null) return bboxGate!.future;
    return bboxResult;
  }
  @override Future<List<Posto>> fetchMunicipio(String cidade,
      {String? uf}) async => municipioResult;
  @override Future<({List<Posto> postos, bool truncado})> fetchBusca(
          String q) async =>
      (postos: buscaResult, truncado: buscaTruncado);
  @override Future<Map<String, double>> fetchMedias(
      {String? municipio, String? uf, BBox? bbox}) async {
    if (mediasGate != null) return mediasGate!.future;
    return mediasPorMunicipio[municipio] ?? {};
  }
  @override Future<List<Posto>> carregarCacheLegado() async => [];
  @override Future<List<Posto>> carregarSeed() async =>
      [mk('99999999000199', -18.92, -48.28,
          municipio: 'Uberlândia', uf: 'MG')];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('geo/células', () {
    test('cellFor e cellsIntersecting', () {
      expect(cellFor(-18.92, -48.28), const GridCell(-194, -76));
      final cells = cellsIntersecting(
          const BBox(-48.35, -19.05, -48.15, -18.85));
      expect(cells.length, 4); // 2x2 células de 0,25°
      expect(cellCountFor(const BBox(-48.35, -19.05, -48.15, -18.85)), 4);
      final uniao = bboxOfCells(cells);
      expect(uniao.minLon, -48.5);
      expect(uniao.maxLat, -18.75);
    });
    test('merge por CNPJ: novo vence, sem duplicar', () {
      final a = mk('11111111000111', -18.9, -48.2, precos: {'gasolina': 6.0});
      final b = mk('11111111000111', -18.9, -48.2, precos: {'gasolina': 5.9});
      final c = mk('22222222000122', -18.9, -48.2);
      final m = mergePostos([a, c], [b]);
      expect(m.length, 2);
      expect(m['11111111000111']!.precoDe('gasolina'), 5.9);
    });
    test('centroid/bounds/zoom de cidade', () {
      final ps = [mk('1', -17.74, -48.62), mk('2', -17.70, -48.58)];
      expect(centroid(ps)!.lat, closeTo(-17.72, 0.001));
      final z = zoomForBounds(boundsOf(ps)!);
      expect(z, inInclusiveRange(10, 14));
    });
  });

  group('cache por área', () {
    test('encode/decode + TTL 48h', () {
      final ts = DateTime.utc(2026, 12, 30, 12);
      final raw = AreaCache.encodeCell(
          [mk('11111111000111', -18.9, -48.2, municipio: 'Uberlândia', uf: 'MG')], ts);
      final hit = AreaCache.decodeCell(raw)!;
      expect(hit.postos.single.municipio, 'Uberlândia');
      expect(AreaCache.fresco(ts, ts.add(const Duration(hours: 47))), isTrue);
      expect(AreaCache.fresco(ts, ts.add(const Duration(hours: 49))), isFalse);
      expect(AreaCache.decodeCell('lixo'), isNull);
      expect(AreaCache.decodeCell(null), isNull);
    });
    test('gravar/ler célula via shared_preferences', () async {
      final cache = AreaCache();
      const cell = GridCell(-194, -76);
      await cache.gravar(cell, [mk('11111111000111', -18.92, -48.28)]);
      final hit = await cache.ler(cell);
      expect(hit!.postos.single.cnpj, '11111111000111');
      expect(await cache.ler(const GridCell(0, 0)), isNull);
    });
  });

  group('clustering', () {
    test('agrupa em zoom baixo, separa em zoom alto, respeita teto', () {
      // 900 postos numa grade sobre BH
      final ps = <Posto>[];
      var i = 0;
      for (var x = 0; x < 30; x++) {
        for (var y = 0; y < 30; y++) {
          ps.add(mk('${10000000000000 + i++}',
              -19.99 + y * 0.006, -44.02 + x * 0.006));
        }
      }
      final baixo = clusterPostos(ps, 10);
      expect(baixo.length, lessThan(ps.length));
      expect(baixo.fold<int>(0, (s, c) => s + c.count), ps.length);
      expect(baixo.any((c) => c.count > 1), isTrue);
      final teto = clusterPostos(ps, 13, maxMarkers: 50);
      expect(teto.length, lessThanOrEqualTo(50));
      final alto = clusterPostos(ps.take(20).toList(), 17);
      expect(alto.every((c) => c.isSingle), isTrue);
      expect(clusterPostos(const [], 12), isEmpty);
    });
  });

  group('busca', () {
    test('parseCidadeUf', () {
      expect(parseCidadeUf('Caldas Novas/GO'),
          (cidade: 'Caldas Novas', uf: 'GO'));
      expect(parseCidadeUf('Belo Horizonte - MG').uf, 'MG');
      expect(parseCidadeUf('caldas novas'), (cidade: 'caldas novas', uf: null));
      expect(parseCidadeUf('Posto Central').uf, isNull);
    });
    test('aceitarComoCidade: exata vence, parcial só sem local', () {
      final caldas = [mk('1', -17.74, -48.62,
          municipio: 'Caldas Novas', uf: 'GO')];
      expect(aceitarComoCidade(cidade: 'caldas novas',
          resultadosCidade: caldas, resultadosLocais: 3), isTrue);
      expect(aceitarComoCidade(cidade: 'caldas',
          resultadosCidade: caldas, resultadosLocais: 0), isTrue);
      expect(aceitarComoCidade(cidade: 'caldas',
          resultadosCidade: caldas, resultadosLocais: 2), isFalse);
      expect(aceitarComoCidade(cidade: 'x',
          resultadosCidade: const [], resultadosLocais: 0), isFalse);
    });
    test('municipioDominante e destino', () {
      final ps = [
        mk('1', -17.74, -48.62, municipio: 'Caldas Novas', uf: 'GO'),
        mk('2', -17.75, -48.63, municipio: 'Caldas Novas', uf: 'GO'),
        mk('3', -18.92, -48.28, municipio: 'Uberlândia', uf: 'MG'),
      ];
      expect(municipioDominante(ps)!.municipio, 'Caldas Novas');
      expect(destinoPara([ps.first])!.zoom, 15);
      expect(destinoPara(const []), isNull);
    });
    test('pickMedias prefere ANP mais recente', () {
      final m = PostosRepository.pickMedias([
        {'combustivel': 'gasolina', 'fonte': 'baratao_2026_12_27',
         'data_coleta': '2026-12-27', 'media': 5.94},
        {'combustivel': 'gasolina', 'fonte': 'anp_2026_12_15',
         'data_coleta': '2026-12-15', 'media': 6.50},
        {'combustivel': 'gasolina', 'fonte': 'anp_2026_12_22',
         'data_coleta': '2026-12-22', 'media': 6.60},
        {'combustivel': 'etanol', 'fonte': 'anp_2026_12_22',
         'data_coleta': '2026-12-22', 'media': 4.10},
      ]);
      expect(m, {'gasolina': 6.60, 'etanol': 4.10});
    });
  });

  group('AppState por área', () {
    const udi = BBox(-48.35, -19.0, -48.15, -18.85);

    test('busca só células que faltam e grava cache', () async {
      final repo = FakeRepo()
        ..bboxResult = [mk('11111111000111', -18.92, -48.28,
            municipio: 'Uberlândia', uf: 'MG')];
      final s = AppState(repo);
      await s.garantirArea(udi);
      expect(repo.bboxCalls, 1);
      expect(s.todos.length, 1);
      expect(s.cidadeAtual, 'Uberlândia/MG');
      // Segunda vez na mesma área: cache fresco, sem rede.
      await s.garantirArea(udi);
      expect(repo.bboxCalls, 1);
      expect(s.origem, 'cache');
    });

    test('célula expirada refaz fetch e atualiza', () async {
      final repo = FakeRepo()
        ..bboxResult = [mk('11111111000111', -18.92, -48.28,
            precos: {'gasolina': 5.9})];
      final s = AppState(repo);
      await s.garantirArea(udi);
      // Envelhece o cache além do TTL e muda o preço "na API".
      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys().where((k) => k.startsWith('area_cache_v2_'))) {
        final hit = AreaCache.decodeCell(prefs.getString(k));
        if (hit != null) {
          await prefs.setString(k, AreaCache.encodeCell(hit.postos,
              DateTime.now().subtract(const Duration(hours: 72))));
        }
      }
      repo.bboxResult = [mk('11111111000111', -18.92, -48.28,
          precos: {'gasolina': 6.1})];
      await s.garantirArea(udi);
      expect(repo.bboxCalls, 2);
      expect(s.todos.single.precoDe('gasolina'), 6.1);
    });

    test('zoom aberto demais não baixa nada', () async {
      final repo = FakeRepo();
      final s = AppState(repo);
      await s.garantirArea(const BBox(-51, -23, -39, -14)); // MG inteiro
      expect(repo.bboxCalls, 0);
      expect(s.precisaAproximar, isTrue);
    });

    test('resposta velha não entra na tela, mas vai p/ cache', () async {
      final repo = FakeRepo();
      final s = AppState(repo);
      final gate = Completer<List<Posto>>();
      repo.bboxGate = gate;
      final primeira = s.garantirArea(udi);
      // Espera a 1ª chamada chegar no fetch (preso no gate).
      while (repo.bboxCalls == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      // Usuário move p/ outra área antes da resposta chegar.
      repo.bboxGate = null;
      repo.bboxResult = [mk('22222222000122', -17.74, -48.62,
          municipio: 'Caldas Novas', uf: 'GO')];
      await s.garantirArea(const BBox(-48.75, -17.85, -48.5, -17.65));
      expect(s.todos.map((p) => p.cnpj), ['22222222000122']);
      // Resposta antiga chega agora: ignorada na tela, mas cacheada.
      gate.complete([mk('11111111000111', -18.92, -48.28,
          municipio: 'Uberlândia', uf: 'MG')]);
      await primeira;
      expect(s.todos.map((p) => p.cnpj), ['22222222000122']);
      final hit = await repo.cache.ler(cellFor(-18.92, -48.28));
      expect(hit!.postos.single.cnpj, '11111111000111');
    });

    test('offline sem cache cai no seed', () async {
      final repo = FakeRepo()..bboxError = StateError('sem rede');
      final s = AppState(repo);
      await s.garantirArea(udi);
      expect(s.todos.length, 1);
      expect(s.origem, contains('seed'));
    });

    test('busca por cidade limpa filtro e move; por nome mantém', () async {
      final repo = FakeRepo()
        ..municipioResult = [
          mk('11111111000111', -17.74, -48.62,
              municipio: 'Caldas Novas', uf: 'GO'),
          mk('22222222000122', -17.75, -48.63,
              municipio: 'Caldas Novas', uf: 'GO'),
        ];
      final s = AppState(repo);
      final r = await s.buscarRemoto('Caldas Novas');
      expect(r.tipo, TipoBusca.cidade);
      expect(r.temDestino, isTrue);
      expect(s.filtros.busca, '');
      expect(s.cidadeAtual, 'Caldas Novas/GO');
      expect(s.visiveis.length, 2);

      repo.municipioResult = [];
      repo.buscaResult = [mk('33333333000133', -18.9, -48.2, nome: 'Baguari')];
      final r2 = await s.buscarRemoto('baguari');
      expect(r2.tipo, TipoBusca.postos);
      expect(s.todos.length, 3);
    });

    test('médias: troca de cidade limpa a média anterior', () async {
      final repo = FakeRepo()
        ..municipioResult = [
          mk('11111111000111', -18.92, -48.28,
              municipio: 'Uberlândia', uf: 'MG',
              precos: {'gasolina': 6.50}),
        ]
        ..mediasPorMunicipio = {
          'Uberlândia': {'gasolina': 6.50},
          'Caldas Novas': {'gasolina': 5.90},
        };
      final s = AppState(repo);
      await s.buscarRemoto('Uberlândia');
      await Future<void>.delayed(Duration.zero);
      expect(s.medias, {'gasolina': 6.50});

      // Cidade nova com a média ainda em voo: nada da anterior.
      repo.municipioResult = [
        mk('22222222000122', -17.74, -48.62,
            municipio: 'Caldas Novas', uf: 'GO'),
      ];
      final gate = Completer<Map<String, double>>();
      repo.mediasGate = gate;
      await s.buscarRemoto('Caldas Novas');
      expect(s.mediasCarregando, isTrue);
      expect(s.medias, isEmpty);
      gate.complete({'gasolina': 5.90});
      await Future<void>.delayed(Duration.zero);
      expect(s.mediasCarregando, isFalse);
      expect(s.medias, {'gasolina': 5.90});
    });

    test('médias: cidade sem média não herda a anterior', () async {
      final repo = FakeRepo()
        ..municipioResult = [
          mk('11111111000111', -18.92, -48.28,
              municipio: 'Uberlândia', uf: 'MG'),
        ]
        ..mediasPorMunicipio = {'Uberlândia': {'gasolina': 6.50}};
      final s = AppState(repo);
      await s.buscarRemoto('Uberlândia');
      await Future<void>.delayed(Duration.zero);
      expect(s.medias, {'gasolina': 6.50});
      repo.municipioResult = [
        mk('22222222000122', -17.74, -48.62,
            municipio: 'Caldas Novas', uf: 'GO'),
      ];
      await s.buscarRemoto('Caldas Novas'); // API devolve {} p/ ela
      await Future<void>.delayed(Duration.zero);
      expect(s.medias, isEmpty);
    });

    test('sem coordenada: cache por município mescla na leitura',
        () async {
      final repo = FakeRepo()
        ..municipioResult = [
          mk('11111111000111', -17.74, -48.62,
              municipio: 'Caldas Novas', uf: 'GO'),
          const Posto(nome: 'Sem Coord', cnpj: '22222222000122',
              bandeira: 'Vibra', endereco: 'Rua B', bairro: 'Centro',
              status: 'nao', municipio: 'Caldas Novas', uf: 'GO'),
        ];
      final s = AppState(repo);
      await s.buscarRemoto('Caldas Novas');
      expect(s.todos.length, 2);

      // Sessão nova, só com o cache: bbox traz o com coordenada e o
      // sem-coordenada volta do cache por município p/ a lista.
      final repo2 = FakeRepo()
        ..bboxResult = [
          mk('11111111000111', -17.74, -48.62,
              municipio: 'Caldas Novas', uf: 'GO'),
        ];
      final s2 = AppState(repo2);
      await s2.garantirArea(const BBox(-48.75, -17.85, -48.5, -17.65));
      expect(s2.todos.map((p) => p.cnpj),
          containsAll(['11111111000111', '22222222000122']));
      expect(
          s2.todos.firstWhere((p) => p.cnpj == '22222222000122').temCoords,
          isFalse);
      // Direto no cache, chave sem acento/caixa.
      final hit = await repo2.cache.lerSemCoord('caldas novas', 'go');
      expect(hit!.postos.single.cnpj, '22222222000122');
    });

    test('busca por cidade não baixa a área de novo por bbox', () async {
      final repo = FakeRepo()
        ..municipioResult = [
          mk('11111111000111', -17.74, -48.62,
              municipio: 'Caldas Novas', uf: 'GO'),
          mk('22222222000122', -17.75, -48.63,
              municipio: 'Caldas Novas', uf: 'GO'),
        ];
      final s = AppState(repo);
      await s.buscarRemoto('Caldas Novas');
      // Movimento do mapa p/ a cidade (debounce) — suprimido 1 vez.
      await s.garantirArea(const BBox(-48.75, -17.85, -48.5, -17.65));
      expect(repo.bboxCalls, 0);
      // Próxima carga na área volta ao normal (células p/ cache).
      repo.bboxResult = repo.municipioResult;
      await s.garantirArea(const BBox(-48.75, -17.85, -48.5, -17.65));
      expect(repo.bboxCalls, 1);
    });

    test('busca truncada sobe flag e aviso', () async {
      final repo = FakeRepo()
        ..buscaResult = [mk('11111111000111', -18.9, -48.2, nome: 'Central')]
        ..buscaTruncado = true;
      final s = AppState(repo);
      final r = await s.buscarRemoto('central');
      expect(r.truncado, isTrue);
      expect(r.mensagem, contains('resultados truncados, refine a busca'));
      expect(s.buscaTruncada, isTrue);
    });

    test('falha ao gravar cache não esconde a área buscada', () async {
      final repo = FakeRepo()
        ..bboxResult = [mk('11111111000111', -18.92, -48.28,
            municipio: 'Uberlândia', uf: 'MG')];
      final s = AppState(_RepoCacheQuebrado(repo));
      await s.garantirArea(udi);
      expect(s.todos.length, 1);
      expect(s.origem, 'api');
      expect(s.erro, isNull);
    });
  });
}


class _CacheQuebrado extends AreaCache {
  @override Future<void> gravar(GridCell cell, List<Posto> postos,
      {DateTime? agora}) async =>
      throw StateError('quota do localStorage estourada');
  @override Future<void> gravarSemCoord(String municipio, String? uf,
      List<Posto> postos, {DateTime? agora}) async =>
      throw StateError('quota do localStorage estourada');
}

/// Mesmo FakeRepo, mas com cache cuja gravação sempre falha.
class _RepoCacheQuebrado extends PostosRepository {
  final FakeRepo _inner;
  _RepoCacheQuebrado(this._inner) : super(cache: _CacheQuebrado());
  @override Future<List<Posto>> fetchBBox(BBox bbox) =>
      _inner.fetchBBox(bbox);
  @override Future<Map<String, double>> fetchMedias(
          {String? municipio, String? uf, BBox? bbox}) async =>
      {};
}
