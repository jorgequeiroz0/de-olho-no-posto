import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/area_cache.dart';
import '../data/repository.dart';
import '../logic/filters.dart';
import '../logic/geo.dart';
import '../logic/search.dart';
import '../models/posto.dart';

enum LoadState { loading, ready, empty, error }

/// Estado com carga por área: `todos` é o conjunto já carregado nesta
/// sessão (células visitadas + buscas), nunca o estado inteiro. Filtros
/// e lista atuam sobre esse conjunto — a UI mostra a nota de escopo.
class AppState extends ChangeNotifier {
  final PostosRepository _repo;
  AppState([PostosRepository? repo]) : _repo = repo ?? PostosRepository() {
    unawaited(_carregarFiltrosSalvos());
  }

  /// Teto de células por viewport: acima disso (zoom muito aberto) não
  /// baixa nada e pede p/ aproximar — 64 células de 0,25° = 2°×2°.
  static const maxCellsPorViewport = 64;

  LoadState loadState = LoadState.loading;
  final Map<String, Posto> _porCnpj = {};
  Filtros filtros = const Filtros();
  Posto? selecionado;
  bool temaEscuro = false; // tema claro é o padrão
  String origem = ''; // api | cache | seed | cache (offline) ...
  // true só quando a rede falhou e a tela está com cache/seed; cache
  // fresco sem tentativa de rede NÃO é offline (origem 'cache').
  bool offline = false;
  DateTime? cacheEm; // ts do cache em uso (badge offline / microcopy)
  String? erro;
  bool carregandoArea = false;
  bool buscando = false;
  bool precisaAproximar = false;
  bool buscaTruncada = false; // última busca textual bateu no teto da API
  bool mediasCarregando = false; // escopo novo, média ainda não chegou
  String? municipioAtual, ufAtual;
  Map<String, double> _mediasApi = {};
  String? _mediasEscopo;
  String? _mediasEmVoo; // escopo com fetch de médias em andamento
  bool _mediasPronta = false; // fetch do escopo atual já concluiu
  BBox? _ultimoBBox;
  BBox? get ultimoBBox => _ultimoBBox; // p/ retry da UI
  bool _filtrosTocados = false; // usuário já mexeu: não sobrescrever
  int _geracao = 0; // descarta resposta de área que já não é a atual
  // Busca por cidade já baixou o município inteiro; o movimento do mapa
  // p/ lá dispararia um fetch por bbox da mesma área. Suprime só a
  // primeira carga cuja caixa intersecta a cidade, por até 10 s.
  BBox? _suprimirBBoxEm;
  DateTime? _suprimirBBoxAte;

  List<Posto> get todos => _porCnpj.values.toList();
  List<Posto> get visiveis => aplicarFiltros(todos, filtros);
  // Média da API escopada à cidade/área. Enquanto a média do escopo
  // novo carrega, devolve vazio (UI mostra "carregando") — nunca a
  // média da cidade anterior. Sem média da API, média local ANP só
  // dos postos do escopo atual (não da sessão inteira).
  Map<String, double> get medias {
    if (mediasCarregando) return const {};
    if (_mediasApi.isNotEmpty) return _mediasApi;
    if (municipioAtual != null) {
      return mediasAnp(todos.where((p) =>
          p.municipio == municipioAtual &&
          (ufAtual == null || p.uf == ufAtual)));
    }
    final bbox = _ultimoBBox;
    if (bbox != null) {
      return mediasAnp(todos.where(
          (p) => p.temCoords && bbox.contem(p.lat!, p.lon!)));
    }
    return mediasAnp(todos);
  }
  List<String> get bandeiras =>
      (todos.map((p) => p.bandeira).where((b) => b.isNotEmpty).toSet().toList()
        ..sort());
  String? get cidadeAtual =>
      municipioAtual == null ? null : '$municipioAtual/${ufAtual ?? ''}';

  /// Filtros persistidos (sem a busca: texto de busca é da sessão).
  /// Best-effort: sem shared_preferences (teste/web sem plugin) segue
  /// com o padrão; se o usuário já mexeu nos filtros, não sobrescreve.
  Future<void> _carregarFiltrosSalvos() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('filtros_v1');
      if (raw == null || _filtrosTocados) return;
      final salvos = Filtros.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map));
      filtros = salvos.copyWith(busca: '');
      notifyListeners();
    } catch (_) {/* filtro salvo ilegível = padrão */}
  }

  Future<void> _salvarFiltros() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          'filtros_v1', jsonEncode(filtros.copyWith(busca: '').toJson()));
    } catch (_) {/* persistir filtro é best-effort */}
  }

  void _mesclar(Iterable<Posto> postos) {
    for (final p in postos) {
      if (p.cnpj.isNotEmpty) _porCnpj[p.cnpj] = p;
    }
  }

  void _atualizarCidadeAtual(BBox bbox) {
    final naArea = todos.where(
        (p) => p.temCoords && bbox.contem(p.lat!, p.lon!));
    final dom = municipioDominante(naArea);
    if (dom != null) {
      municipioAtual = dom.municipio;
      ufAtual = dom.uf;
    }
  }

  String? _escopoMedias() {
    if (municipioAtual != null) return 'mun:$municipioAtual/$ufAtual';
    final bbox = _ultimoBBox;
    if (bbox == null) return null;
    // Escopo por células da grade: pan pequeno não troca o escopo.
    final cells = cellsIntersecting(bbox).map((c) => c.key).toList()
      ..sort();
    return 'cells:${cells.join(',')}';
  }

  /// Se o escopo das médias mudou, zera a média anterior na hora —
  /// ela não pode aparecer como se fosse da cidade/área nova.
  void _sincronizarEscopoMedias() {
    final escopo = _escopoMedias();
    if (escopo == _mediasEscopo) return;
    _mediasEscopo = escopo;
    _mediasApi = {};
    _mediasPronta = false;
    mediasCarregando = escopo != null;
  }

  // Cache é best-effort: quota cheia (localStorage no navegador) não
  // pode esconder a área que a rede acabou de entregar.
  Future<void> _gravarCache(Future<void> Function() gravar) async {
    try {
      await gravar();
    } catch (_) {/* sem cache desta vez; a tela já tem os dados */}
  }

  /// Grava os sem-coordenada por município/UF. Com [mesclar], soma aos
  /// já cacheados (busca textual é parcial); sem, substitui (busca por
  /// cidade é o município inteiro).
  Future<void> _cachearSemCoord(Iterable<Posto> postos,
      {bool mesclar = false}) async {
    final porCidade = <(String, String?), List<Posto>>{};
    for (final p in postos) {
      if (!p.temCoords && p.municipio != null) {
        porCidade.putIfAbsent((p.municipio!, p.uf), () => []).add(p);
      }
    }
    for (final e in porCidade.entries) {
      await _gravarCache(() async {
        var lista = e.value;
        if (mesclar) {
          final atual = await _repo.cache.lerSemCoord(e.key.$1, e.key.$2);
          if (atual != null) {
            lista = mergePostos(atual.postos, lista).values.toList();
          }
        }
        await _repo.cache.gravarSemCoord(e.key.$1, e.key.$2, lista);
      });
    }
  }

  /// Mescla os sem-coordenada cacheados da cidade atual p/ eles
  /// seguirem na lista (sem marcador), inclusive offline/expirados.
  Future<void> _mesclarSemCoordCache() async {
    final mun = municipioAtual;
    if (mun == null) return;
    try {
      final hit = await _repo.cache.lerSemCoord(mun, ufAtual);
      if (hit != null) _mesclar(hit.postos);
    } catch (_) {/* cache ilegível = sem sem-coordenada */}
  }

  /// Garante os postos da caixa visível: lê as células do cache (frescas
  /// ou expiradas, p/ mostrar algo já), busca na API só as células que
  /// faltam/expiraram num único bbox alinhado à grade e mescla por CNPJ.
  Future<void> garantirArea(BBox bbox) async {
    _ultimoBBox = bbox;
    if (cellCountFor(bbox) > maxCellsPorViewport) {
      _geracao++; // invalida fetch de área anterior ainda em voo
      carregandoArea = false;
      precisaAproximar = true;
      if (loadState == LoadState.loading) loadState = LoadState.ready;
      notifyListeners();
      return;
    }
    precisaAproximar = false;
    // Movimento do mapa logo após busca por cidade: o município já
    // veio inteiro, não baixa a mesma área de novo por bbox.
    final suprimir = _suprimirBBoxEm;
    if (suprimir != null &&
        _suprimirBBoxAte != null &&
        DateTime.now().isBefore(_suprimirBBoxAte!) &&
        bbox.intersecta(suprimir)) {
      _suprimirBBoxEm = null;
      _suprimirBBoxAte = null;
      _geracao++;
      carregandoArea = false;
      offline = false;
      erro = null;
      loadState = LoadState.ready;
      _sincronizarEscopoMedias();
      notifyListeners();
      unawaited(_atualizarMedias());
      return;
    }
    final cells = cellsIntersecting(bbox);
    final agora = DateTime.now();
    final faltam = <GridCell>[];
    var veioDoCache = false;
    DateTime? cacheMaisAntigo;
    for (final cell in cells) {
      final hit = await _repo.cache.ler(cell);
      if (hit == null) {
        faltam.add(cell);
      } else {
        _mesclar(hit.postos);
        veioDoCache = true;
        if (cacheMaisAntigo == null || hit.ts.isBefore(cacheMaisAntigo)) {
          cacheMaisAntigo = hit.ts;
        }
        if (!AreaCache.fresco(hit.ts, agora)) faltam.add(cell);
      }
    }
    _atualizarCidadeAtual(bbox);
    await _mesclarSemCoordCache();
    _sincronizarEscopoMedias();
    if (faltam.isEmpty) {
      _geracao++;
      carregandoArea = false;
      offline = false; // cache fresco: salvo offline, não "sem rede"
      cacheEm = cacheMaisAntigo;
      erro = null;
      origem = veioDoCache ? 'cache' : origem;
      loadState = LoadState.ready;
      notifyListeners();
      unawaited(_atualizarMedias());
      return;
    }
    final geracao = ++_geracao;
    carregandoArea = true;
    notifyListeners();
    List<Posto> remotos;
    try {
      remotos = await _repo.fetchBBox(bboxOfCells(faltam));
    } catch (e) {
      if (geracao != _geracao) return;
      erro = e.toString();
      offline = true;
      cacheEm = cacheMaisAntigo;
      if (_porCnpj.isEmpty) {
        // Primeira abertura sem rede: cache legado ou seed de Uberlândia.
        final legado = await _repo.carregarCacheLegado();
        if (legado.isNotEmpty) {
          _mesclar(legado);
          origem = 'cache (offline)';
        } else {
          _mesclar(await _repo.carregarSeed());
          origem = 'seed (offline)';
        }
        municipioAtual ??= 'Uberlândia';
        ufAtual ??= 'MG';
      } else {
        origem = 'cache (offline)';
      }
      await _mesclarSemCoordCache();
      _sincronizarEscopoMedias();
      carregandoArea = false;
      loadState = LoadState.ready;
      notifyListeners();
      unawaited(_atualizarMedias());
      return;
    }
    // Fora do try da rede: gravar cache pode falhar (quota) sem
    // esconder a área buscada. Mesmo resposta "velha" (usuário já
    // moveu o mapa) vale p/ o cache; só não mexe na tela.
    final uniao = bboxOfCells(faltam);
    final porCelula = <GridCell, List<Posto>>{
      for (final c in cellsIntersecting(uniao)) c: []
    };
    for (final p in remotos) {
      if (p.temCoords) porCelula[cellFor(p.lat!, p.lon!)]?.add(p);
    }
    for (final e in porCelula.entries) {
      await _gravarCache(() => _repo.cache.gravar(e.key, e.value));
    }
    await _cachearSemCoord(remotos, mesclar: true);
    if (geracao != _geracao) return;
    _mesclar(remotos);
    _atualizarCidadeAtual(bbox);
    await _mesclarSemCoordCache();
    _sincronizarEscopoMedias();
    origem = 'api';
    offline = false;
    cacheEm = null;
    erro = null;
    carregandoArea = false;
    loadState = LoadState.ready;
    notifyListeners();
    unawaited(_atualizarMedias());
  }

  Future<void> _atualizarMedias() async {
    _sincronizarEscopoMedias();
    final escopo = _mediasEscopo;
    if (escopo == null) {
      mediasCarregando = false;
      return;
    }
    if (_mediasPronta || _mediasEmVoo == escopo) return;
    mediasCarregando = true;
    _mediasEmVoo = escopo;
    try {
      final m = await _repo.fetchMedias(
          municipio: municipioAtual, uf: ufAtual, bbox: _ultimoBBox);
      if (_mediasEscopo != escopo) return; // escopo mudou no caminho
      // Lista vazia = sem média neste escopo: fica o fallback local
      // escopado, nunca a média da cidade anterior.
      _mediasApi = m;
      _mediasPronta = true;
    } catch (_) {
      if (_mediasEscopo == escopo) _mediasEscopo = null; // tenta de novo
    } finally {
      if (_mediasEmVoo == escopo) _mediasEmVoo = null;
      if (_mediasEscopo == escopo || _mediasEscopo == null) {
        mediasCarregando = false;
        notifyListeners();
      }
    }
  }

  /// Envio da busca unificada (ver regra em logic/search.dart).
  Future<ResultadoBusca> buscarRemoto(String query) async {
    final q = query.trim();
    if (q.isEmpty) {
      return const ResultadoBusca(TipoBusca.nenhum, mensagem: '');
    }
    buscando = true;
    buscaTruncada = false;
    notifyListeners();
    try {
      final (cidade: cidade, uf: uf) = parseCidadeUf(q);
      final locais = aplicarFiltros(todos, Filtros(busca: q)).length;
      List<Posto> daCidade = [];
      try {
        daCidade = await _repo.fetchMunicipio(cidade, uf: uf);
      } catch (_) {/* cai p/ busca textual */}
      if (aceitarComoCidade(cidade: cidade, resultadosCidade: daCidade,
          resultadosLocais: locais)) {
        _mesclar(daCidade);
        final dom = municipioDominante(daCidade);
        municipioAtual = dom?.municipio ?? cidade;
        ufAtual = dom?.uf ?? uf;
        // Escopo novo: média da cidade anterior some já, não quando a
        // resposta chegar.
        _mediasEscopo = null;
        _mediasApi = {};
        mediasCarregando = true;
        // Limpa o texto: ele filtraria os postos da própria cidade.
        filtros = filtros.copyWith(busca: '');
        origem = 'api';
        offline = false;
        cacheEm = null;
        erro = null;
        loadState = LoadState.ready;
        final d = destinoPara(daCidade);
        // O mapa vai se mover p/ a cidade: não baixar a área de novo.
        final bounds = boundsOf(daCidade);
        if (bounds != null) {
          _suprimirBBoxEm = bounds.expandir(0.25);
          _suprimirBBoxAte =
              DateTime.now().add(const Duration(seconds: 10));
        }
        await _cachearSemCoord(daCidade);
        if (!daCidade.any((p) => !p.temCoords)) {
          // Cidade sem sem-coordenada agora: limpa entrada velha.
          await _gravarCache(() => _repo.cache
              .gravarSemCoord(municipioAtual!, ufAtual, const []));
        }
        unawaited(_atualizarMedias());
        return ResultadoBusca(TipoBusca.cidade,
            lat: d?.lat, lon: d?.lon, zoom: d?.zoom,
            municipio: municipioAtual, uf: ufAtual,
            total: daCidade.length,
            mensagem: '${daCidade.length} postos em $cidadeAtual');
      }
      final achados = await _repo.fetchBusca(q);
      buscaTruncada = achados.truncado;
      if (achados.postos.isNotEmpty) {
        _mesclar(achados.postos);
        origem = 'api';
        offline = false;
        cacheEm = null;
        erro = null;
        loadState = LoadState.ready;
        await _cachearSemCoord(achados.postos, mesclar: true);
        final d = destinoPara(achados.postos);
        return ResultadoBusca(TipoBusca.postos,
            lat: d?.lat, lon: d?.lon, zoom: d?.zoom,
            total: achados.postos.length,
            truncado: achados.truncado,
            mensagem: '${achados.postos.length} posto(s) encontrados'
                '${achados.truncado ? ' — resultados truncados, refine a busca' : ''}');
      }
      return ResultadoBusca(TipoBusca.nenhum,
          truncado: achados.truncado,
          mensagem: 'Nada encontrado para "$q"');
    } catch (e) {
      return ResultadoBusca(TipoBusca.nenhum,
          mensagem: 'Busca falhou (sem rede?)');
    } finally {
      buscando = false;
      notifyListeners();
    }
  }

  void atualizarFiltros(Filtros f) {
    filtros = f;
    _filtrosTocados = true;
    notifyListeners();
    unawaited(_salvarFiltros());
  }
  void selecionar(Posto? p) { selecionado = p; notifyListeners(); }
  void alternarTema() { temaEscuro = !temaEscuro; notifyListeners(); }
}
