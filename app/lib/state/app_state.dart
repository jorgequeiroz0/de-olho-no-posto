import 'dart:async';
import 'package:flutter/foundation.dart';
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
  AppState([PostosRepository? repo]) : _repo = repo ?? PostosRepository();

  /// Teto de células por viewport: acima disso (zoom muito aberto) não
  /// baixa nada e pede p/ aproximar — 64 células de 0,25° = 2°×2°.
  static const maxCellsPorViewport = 64;

  LoadState loadState = LoadState.loading;
  final Map<String, Posto> _porCnpj = {};
  Filtros filtros = const Filtros();
  Posto? selecionado;
  bool temaEscuro = false; // tema claro é o padrão
  String origem = ''; // api | cache | seed | cache (offline) ...
  String? erro;
  bool carregandoArea = false;
  bool buscando = false;
  bool precisaAproximar = false;
  String? municipioAtual, ufAtual;
  Map<String, double> _mediasApi = {};
  String? _mediasEscopo;
  BBox? _ultimoBBox;
  int _geracao = 0; // descarta resposta de área que já não é a atual

  List<Posto> get todos => _porCnpj.values.toList();
  List<Posto> get visiveis => aplicarFiltros(todos, filtros);
  // Média da API escopada à cidade/área; sem ela, média local do carregado.
  Map<String, double> get medias =>
      _mediasApi.isNotEmpty ? _mediasApi : mediasAnp(todos);
  List<String> get bandeiras =>
      (todos.map((p) => p.bandeira).where((b) => b.isNotEmpty).toSet().toList()
        ..sort());
  String? get cidadeAtual =>
      municipioAtual == null ? null : '$municipioAtual/${ufAtual ?? ''}';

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
    final cells = cellsIntersecting(bbox);
    final agora = DateTime.now();
    final faltam = <GridCell>[];
    var veioDoCache = false;
    for (final cell in cells) {
      final hit = await _repo.cache.ler(cell);
      if (hit == null) {
        faltam.add(cell);
      } else {
        _mesclar(hit.postos);
        veioDoCache = true;
        if (!AreaCache.fresco(hit.ts, agora)) faltam.add(cell);
      }
    }
    _atualizarCidadeAtual(bbox);
    if (faltam.isEmpty) {
      _geracao++;
      carregandoArea = false;
      origem = veioDoCache ? 'cache' : origem;
      loadState = LoadState.ready;
      notifyListeners();
      unawaited(_atualizarMedias());
      return;
    }
    final geracao = ++_geracao;
    carregandoArea = true;
    notifyListeners();
    try {
      final uniao = bboxOfCells(faltam);
      final remotos = await _repo.fetchBBox(uniao);
      // Grava cada célula da união (resposta cobre a união inteira, então
      // célula sem posto na resposta é célula vazia de verdade). Mesmo
      // resposta "velha" (usuário já moveu o mapa) vale p/ o cache; só
      // não mexe na tela nem no conjunto em memória.
      final porCelula = <GridCell, List<Posto>>{
        for (final c in cellsIntersecting(uniao)) c: []
      };
      for (final p in remotos) {
        if (p.temCoords) porCelula[cellFor(p.lat!, p.lon!)]?.add(p);
      }
      for (final e in porCelula.entries) {
        await _repo.cache.gravar(e.key, e.value);
      }
      if (geracao != _geracao) return;
      _mesclar(remotos);
      _atualizarCidadeAtual(bbox);
      origem = 'api';
      erro = null;
    } catch (e) {
      if (geracao != _geracao) return;
      erro = e.toString();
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
    } finally {
      if (geracao == _geracao) {
        carregandoArea = false;
        loadState = LoadState.ready;
        notifyListeners();
        unawaited(_atualizarMedias());
      }
    }
  }

  Future<void> _atualizarMedias() async {
    final escopo = municipioAtual != null
        ? 'mun:$municipioAtual/$ufAtual'
        : (_ultimoBBox != null ? 'bbox:${_ultimoBBox!.toApiParam()}' : null);
    if (escopo == null || escopo == _mediasEscopo) return;
    _mediasEscopo = escopo;
    try {
      final m = await _repo.fetchMedias(
          municipio: municipioAtual, uf: ufAtual, bbox: _ultimoBBox);
      if (_mediasEscopo != escopo) return; // escopo mudou no caminho
      if (m.isNotEmpty) {
        _mediasApi = m;
        notifyListeners();
      }
    } catch (_) {
      _mediasEscopo = null; // tenta de novo na próxima área
    }
  }

  /// Envio da busca unificada (ver regra em logic/search.dart).
  Future<ResultadoBusca> buscarRemoto(String query) async {
    final q = query.trim();
    if (q.isEmpty) {
      return const ResultadoBusca(TipoBusca.nenhum, mensagem: '');
    }
    buscando = true;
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
        _mediasEscopo = null;
        // Limpa o texto: ele filtraria os postos da própria cidade.
        filtros = filtros.copyWith(busca: '');
        origem = 'api';
        loadState = LoadState.ready;
        final d = destinoPara(daCidade);
        unawaited(_atualizarMedias());
        return ResultadoBusca(TipoBusca.cidade,
            lat: d?.lat, lon: d?.lon, zoom: d?.zoom,
            municipio: municipioAtual, uf: ufAtual,
            total: daCidade.length,
            mensagem: '${daCidade.length} postos em $cidadeAtual');
      }
      final achados = await _repo.fetchBusca(q);
      if (achados.isNotEmpty) {
        _mesclar(achados);
        origem = 'api';
        loadState = LoadState.ready;
        final d = destinoPara(achados);
        return ResultadoBusca(TipoBusca.postos,
            lat: d?.lat, lon: d?.lon, zoom: d?.zoom,
            total: achados.length,
            mensagem: '${achados.length} posto(s) encontrados');
      }
      return ResultadoBusca(TipoBusca.nenhum,
          mensagem: 'Nada encontrado para "$q"');
    } catch (e) {
      return ResultadoBusca(TipoBusca.nenhum,
          mensagem: 'Busca falhou (sem rede?)');
    } finally {
      buscando = false;
      notifyListeners();
    }
  }

  void atualizarFiltros(Filtros f) { filtros = f; notifyListeners(); }
  void selecionar(Posto? p) { selecionado = p; notifyListeners(); }
  void alternarTema() { temaEscuro = !temaEscuro; notifyListeners(); }
}
