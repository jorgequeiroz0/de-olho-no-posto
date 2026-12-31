import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import '../logic/clustering.dart';
import '../logic/geo.dart';
import '../logic/search.dart';
import '../models/posto.dart';
import '../state/app_state.dart';
import '../widgets/detail_card.dart';
import '../widgets/glass.dart';

const _centro = LatLng(-18.9186, -48.2772);
const _camadas = {
  'Claro': 'https://tile.openstreetmap.de/{z}/{x}/{y}.png',
  'Escuro': 'https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/{z}/{y}/{x}',
  'Relevo': 'https://tile.opentopomap.org/{z}/{x}/{y}.png',
  'Satélite': 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
};
// Crédito exigido por cada provedor de tiles, exibido no mapa.
const _atribuicoes = {
  'Claro': '© OpenStreetMap contributors',
  'Escuro': 'Esri, HERE, Garmin, OpenStreetMap contributors',
  'Relevo': '© OpenTopoMap (CC-BY-SA), © OpenStreetMap contributors',
  'Satélite': 'Esri, Maxar, Earthstar Geographics',
};

class HomeScreen extends StatefulWidget {
  final AppState state;
  const HomeScreen({super.key, required this.state});
  @override State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  final _map = MapController();
  final _busca = TextEditingController();
  final _topoKey = GlobalKey(); // mede o painel superior (mobile)
  double _alturaTopo = 214; // chute inicial até a 1ª medição
  late final AnimationController _pulse;
  String _camada = 'Claro'; // acompanha o tema claro padrão
  LatLng? _eu;
  LatLng _centroInicial = _centro;
  double _zoom = 12;
  BBox? _bounds;
  bool _mapPronto = false, _bootConcluido = false;
  Timer? _debounce;
  AppState get s => widget.state;

  @override void initState() {
    super.initState();
    // Pulso só roda com marcador grave visível (ver build).
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
    _boot();
  }
  @override void dispose() {
    _debounce?.cancel();
    _pulse.dispose(); _busca.dispose(); super.dispose();
  }

  // Abre na localização do usuário SE a permissão já estiver concedida
  // (sem pedir na abertura); senão, Uberlândia. A primeira carga é só o
  // bbox visível — nunca o estado inteiro.
  Future<void> _boot() async {
    var alvo = _centro;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.always ||
          perm == LocationPermission.whileInUse) {
        final pos = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
                timeLimit: Duration(seconds: 4)));
        alvo = LatLng(pos.latitude, pos.longitude);
        _eu = alvo;
      }
    } catch (_) {/* sem localização: Uberlândia */}
    if (!mounted) return;
    _bootConcluido = true;
    setState(() => _centroInicial = alvo);
    if (_mapPronto) {
      _map.move(alvo, 12);
      _agendarCarga();
    } else {
      // Mapa ainda não montou: bbox estimado do zoom 12; o onMapReady
      // confirma com os limites reais (cache resolve a diferença).
      s.garantirArea(BBox(alvo.longitude - 0.09, alvo.latitude - 0.07,
          alvo.longitude + 0.09, alvo.latitude + 0.07));
    }
  }

  BBox _bboxDaCamera() {
    final b = _map.camera.visibleBounds;
    return BBox(b.west, b.south, b.east, b.north);
  }

  // Pan/zoom: espera 400ms de quietude, atualiza zoom/bounds p/ o
  // clustering e garante as células da área (com margem de prefetch).
  void _agendarCarga() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || !_mapPronto) return;
      final bbox = _bboxDaCamera();
      setState(() { _zoom = _map.camera.zoom; _bounds = bbox; });
      s.garantirArea(bbox.expandir(0.1));
    });
  }

  Future<void> _buscar() async {
    final q = _busca.text.trim();
    if (q.isEmpty) return;
    final r = await s.buscarRemoto(q);
    if (!mounted) return;
    if (r.tipo == TipoBusca.cidade) _busca.clear();
    if (r.temDestino) _map.move(LatLng(r.lat!, r.lon!), r.zoom ?? 12);
    if (r.mensagem.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(r.mensagem)));
    }
  }

  Future<void> _localizar() async {
    void avisar(String msg) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
      }
    }
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        avisar('Permissão de localização negada');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
              timeLimit: Duration(seconds: 10)));
      if (!mounted) return;
      setState(() => _eu = LatLng(pos.latitude, pos.longitude));
      _map.move(_eu!, 14);
    } catch (_) {
      // GPS desligado, timeout, provedor indisponível etc.
      avisar('Não foi possível obter sua localização');
    }
  }

  int get _filtrosAtivos {
    final f = s.filtros;
    return (4 - f.status.length) + (f.soPreco ? 1 : 0) +
        f.apps.length + (f.bandeira != null ? 1 : 0);
  }

  @override Widget build(BuildContext context) {
    return ListenableBuilder(listenable: s, builder: (context, _) {
      final vis = s.visiveis;
      // Marcadores só da área visível (+ margem), agrupados por zoom.
      final area = _bounds?.expandir(0.25);
      final noMapa = area == null ? vis : vis.where((p) =>
          p.temCoords && area.contem(p.lat!, p.lon!)).toList();
      final clusters = clusterPostos(noMapa, _zoom);
      // Pulso só com marcador grave individual visível; sem ele o
      // controller para e nada reconstrói a cada quadro.
      final temGraveVisivel = clusters.any(
          (c) => c.isSingle && c.unico.status == 'grave');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (temGraveVisivel && !_pulse.isAnimating) {
          _pulse.repeat(reverse: true);
        } else if (!temGraveVisivel && _pulse.isAnimating) {
          _pulse.stop();
          _pulse.value = 0;
        }
        // Altura real do painel superior p/ os controles laterais
        // acompanharem (nota de escopo em 2 linhas, chips etc.).
        final box = _topoKey.currentContext?.findRenderObject()
            as RenderBox?;
        if (box != null && box.hasSize &&
            (box.size.height - _alturaTopo).abs() > 0.5) {
          setState(() => _alturaTopo = box.size.height);
        }
      });
      final size = MediaQuery.sizeOf(context);
      final desktop = size.width >= 900;
      final safeTop = MediaQuery.paddingOf(context).top;
      final safeBottom = MediaQuery.paddingOf(context).bottom;
      final detalheAberto = s.selecionado != null;
      return Scaffold(
        body: Stack(children: [
          FlutterMap(mapController: _map,
            options: MapOptions(initialCenter: _centroInicial, initialZoom: 12,
              onTap: (_, __) => s.selecionar(null),
              onMapReady: () {
                _mapPronto = true;
                _bounds = _bboxDaCamera();
                if (_bootConcluido) _agendarCarga();
              },
              onPositionChanged: (_, __) => _agendarCarga()),
            children: [
              TileLayer(urlTemplate: _camadas[_camada],
                userAgentPackageName: 'br.postos.uberlandia_anp'),
              MarkerLayer(markers: [
                for (final c in clusters)
                  c.isSingle ? _marker(c.unico, vis) : _clusterMarker(c),
                if (_eu != null) Marker(point: _eu!, width: 22, height: 22,
                  child: const Icon(Icons.my_location, color: Colors.blue)),
              ]),
            ]),
          // Topo respeitando a barra de status/notificações
          if (desktop)
            Positioned(left: 12, top: safeTop + 12, bottom: safeBottom + 12,
              width: 380, child: _painel(vis))
          else
            Positioned(left: 10, right: 10, top: safeTop + 8,
              child: KeyedSubtree(key: _topoKey, child: _topo(vis))),
          // Sem lista inferior na abertura: mapa livre; detalhe só ao
          // tocar num posto. A lista fica atrás do botão lateral.
          // Controles laterais: somem com o card de detalhe aberto,
          // para nunca sobrepor o card nem o botão de fechar. No
          // mobile descem conforme a altura medida do painel superior.
          if (!detalheAberto)
            Positioned(right: 12,
              top: safeTop + (desktop ? 16 : 8 + _alturaTopo + 8),
              child: _controles()),
          // Atribuição da camada ativa: canto inferior esquerdo; com o
          // card aberto vai p/ o topo direito (controles somem), p/
          // nunca ficar atrás do card nem dos controles.
          if (detalheAberto && desktop)
            Positioned(right: 10, top: safeTop + 8, child: _atribuicao())
          else if (detalheAberto)
            Positioned(left: 10, top: safeTop + 16 + _alturaTopo,
              child: _atribuicao())
          else
            Positioned(left: desktop ? 404 : 10,
              bottom: safeBottom + 10, child: _atribuicao()),
          // Card de detalhe por cima de tudo, com altura limitada,
          // fechar no X e arrastando para baixo.
          if (detalheAberto)
            Positioned(left: desktop ? 404 : 10, right: 10,
              bottom: safeBottom + 10,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: size.height * 0.62),
                child: GestureDetector(
                  onVerticalDragEnd: (d) {
                    if ((d.primaryVelocity ?? 0) > 350) s.selecionar(null);
                  },
                  child: DetailCard(posto: s.selecionado!, medias: s.medias,
                    onClose: () => s.selecionar(null)),
                ),
              )),
        ]));
    });
  }

  Widget _atribuicao() {
    final cs = Theme.of(context).colorScheme;
    return IgnorePointer(child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: cs.surface.withValues(alpha: .75),
        borderRadius: BorderRadius.circular(6)),
      child: Text(_atribuicoes[_camada] ?? '',
        style: TextStyle(color: cs.onSurfaceVariant, fontSize: 10))));
  }

  Widget _controles() {
    final cs = Theme.of(context).colorScheme;
    Widget btn(IconData i, VoidCallback f, String tip, {int badge = 0}) =>
      Padding(padding: const EdgeInsets.only(bottom: 8),
        child: Tooltip(message: tip, child: Badge(
          isLabelVisible: badge > 0, label: Text('$badge'),
          child: Material(
            color: cs.surface.withValues(alpha: .92),
            elevation: 3, shape: const CircleBorder(),
            child: InkWell(customBorder: const CircleBorder(), onTap: f,
              child: SizedBox(width: 48, height: 48,
                child: Icon(i, color: cs.onSurface, size: 22))),
          ))));
    return Column(children: [
      btn(Icons.tune, _abrirFiltros, 'Filtros', badge: _filtrosAtivos),
      btn(Icons.list, _abrirLista, 'Lista de postos'),
      btn(Icons.add, () => _map.move(_map.camera.center, _map.camera.zoom + 1), 'Aproximar'),
      btn(Icons.remove, () => _map.move(_map.camera.center, _map.camera.zoom - 1), 'Afastar'),
      btn(Icons.center_focus_strong, () => _map.move(_centro, 12), 'Centralizar em Uberlândia'),
      btn(Icons.my_location, _localizar, 'Minha localização'),
      btn(Icons.layers, _trocarCamada, 'Camada do mapa: $_camada'),
      btn(s.temaEscuro ? Icons.light_mode : Icons.dark_mode, () {
        s.alternarTema();
        setState(() => _camada = s.temaEscuro ? 'Escuro' : 'Claro');
      }, s.temaEscuro ? 'Tema claro' : 'Tema escuro'),
      btn(Icons.info_outline, _sobre, 'Sobre os dados'),
    ]);
  }

  void _trocarCamada() {
    final keys = _camadas.keys.toList();
    setState(() => _camada = keys[(keys.indexOf(_camada) + 1) % keys.length]);
  }

  void _sobre() => showDialog(context: context, builder: (_) => AlertDialog(
    title: const Text('Sobre os dados'),
    content: Text(
      'Cadastro e fiscalização: ANP, cruzamento por CNPJ das planilhas semanais de 2026. '
      'Preços: Levantamento de Preços da ANP (amostra, data de coleta no card) e Baratão. '
      'Auto de infração e interdição são medidas em processo administrativo, com direito a defesa — não são condenação definitiva. '
      'Posto sem fiscalização não é posto aprovado. Cobertura: Minas Gerais e Caldas Novas/GO, '
      'carregada por área conforme o mapa (cache offline de 48h por região). '
      'Origem atual dos dados: ${s.origem}.'),
    actions: [TextButton(onPressed: () => Navigator.pop(context),
      child: const Text('Fechar'))]));

  // ---------- Filtros em painel próprio ----------
  void _abrirFiltros() {
    showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => ListenableBuilder(listenable: s, builder: (ctx, _) {
        final f = s.filtros;
        int conta(String st) => s.todos.where((p) => p.status == st).length;
        final cs = Theme.of(ctx).colorScheme;
        Widget secao(String titulo, List<Widget> chips) => Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(titulo, style: TextStyle(fontWeight: FontWeight.w700,
              color: cs.onSurface, fontSize: 15)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: chips),
          ]));
        return SafeArea(child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Expanded(child: Text('Filtros', style: TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w800, color: cs.onSurface))),
                TextButton(onPressed: () => s.atualizarFiltros(
                  f.copyWith(status: const {'grave','formal','limpo','nao'},
                    soPreco: false, apps: const {}, limpaBandeira: true)),
                  child: const Text('Limpar')),
                IconButton(onPressed: () => Navigator.pop(ctx),
                  tooltip: 'Fechar', icon: const Icon(Icons.close)),
              ]),
              const SizedBox(height: 8),
              secao('Fiscalização ANP', [
                for (final st in ['grave', 'formal', 'limpo', 'nao'])
                  FilterChip(
                    avatar: CircleAvatar(backgroundColor: statusColors[st], radius: 6),
                    label: Text('${statusLabels[st]} ${conta(st)}'),
                    selected: f.status.contains(st),
                    onSelected: (on) {
                      final set = {...f.status};
                      if (on) { set.add(st); } else { set.remove(st); }
                      s.atualizarFiltros(f.copyWith(status: set));
                    }),
              ]),
              secao('Preço e aplicativos', [
                FilterChip(label: const Text('Só c/ preço ANP'),
                  selected: f.soPreco,
                  onSelected: (on) => s.atualizarFiltros(f.copyWith(soPreco: on))),
                for (final (app, label) in [('kmv', 'KMV'), ('baratao', 'Baratão'), ('shellbox', 'Shell Box')])
                  FilterChip(label: Text(label), selected: f.apps.contains(app),
                    onSelected: (on) {
                      final set = {...f.apps};
                      if (on) { set.add(app); } else { set.remove(app); }
                      s.atualizarFiltros(f.copyWith(apps: set));
                    }),
              ]),
              Text('Bandeira', style: TextStyle(fontWeight: FontWeight.w700,
                color: cs.onSurface, fontSize: 15)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String?>(
                initialValue: f.bandeira,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(), hintText: 'Todas as bandeiras'),
                items: [const DropdownMenuItem(value: null, child: Text('Todas')),
                  ...s.bandeiras.map((b) => DropdownMenuItem(value: b, child: Text(b)))],
                onChanged: (v) => s.atualizarFiltros(
                  v == null ? f.copyWith(limpaBandeira: true) : f.copyWith(bandeira: v))),
              const SizedBox(height: 20),
              SizedBox(width: double.infinity, height: 50,
                child: FilledButton(onPressed: () => Navigator.pop(ctx),
                  child: Text('Ver ${s.visiveis.length} postos'))),
            ]))));
      }));
  }

  Marker _marker(Posto p, List<Posto> vis) {
    final cor = statusColors[p.status] ?? Colors.grey;
    final comb = s.filtros.combustivel;
    final info = comb == null ? null : p.precos[comb];
    final menor = comb != null && vis.isNotEmpty && vis.first.cnpj == p.cnpj;
    // Anel laranja = tem preço do levantamento ANP (Baratão não conta).
    Widget ponto(double extra) => Container(
      width: 16 + extra, height: 16 + extra,
      decoration: BoxDecoration(shape: BoxShape.circle, color: cor,
        border: Border.all(
          color: p.temPrecoAnp ? const Color(0xFFD97706) : Colors.white,
          width: p.temPrecoAnp ? 2.5 : 1.5),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 3)]));
    return Marker(point: LatLng(p.lat!, p.lon!),
      width: info != null ? 84 : 30, height: info != null ? 54 : 30,
      child: GestureDetector(onTap: () => s.selecionar(p),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // Pill com o preço e a fonte: menor preço em verde, sem
          // passar preço Baratão por preço ANP.
          if (info != null) Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: menor ? const Color(0xFF059669) : Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: menor
                  ? Colors.white
                  : (info.ehAnp
                      ? const Color(0xFFD97706)
                      : const Color(0xFF7C3AED))),
              boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)]),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(brl(info.preco), style: TextStyle(
                color: menor ? Colors.white : const Color(0xFF1E293B),
                fontSize: 11, fontWeight: FontWeight.w800, height: 1.1)),
              Text(info.fonteLabel, style: TextStyle(
                color: menor ? Colors.white70 : const Color(0xFF64748B),
                fontSize: 8, fontWeight: FontWeight.w700, height: 1.1)),
            ])),
          if (p.status == 'grave')
            AnimatedBuilder(animation: _pulse,
              builder: (_, __) => ponto(_pulse.value * 6))
          else
            ponto(0),
        ])));
  }

  Marker _clusterMarker(PostoCluster c) {
    final cs = Theme.of(context).colorScheme;
    final d = c.count >= 100 ? 52.0 : (c.count >= 10 ? 46.0 : 40.0);
    return Marker(point: LatLng(c.lat, c.lon), width: d, height: d,
      child: GestureDetector(
        onTap: () => _map.move(LatLng(c.lat, c.lon),
            (_map.camera.zoom + 2).clamp(3, 17).toDouble()),
        child: Container(
          decoration: BoxDecoration(shape: BoxShape.circle,
            color: cs.primary.withValues(alpha: .88),
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)]),
          alignment: Alignment.center,
          child: Text('${c.count}', style: TextStyle(
            color: cs.onPrimary, fontWeight: FontWeight.w800,
            fontSize: c.count >= 100 ? 13 : 14)))));
  }

  // Nota de escopo: filtros/lista/médias valem p/ o já carregado na área.
  Widget _notaEscopo(List<Posto> vis) {
    final cs = Theme.of(context).colorScheme;
    final cidade = s.cidadeAtual;
    final texto = s.precisaAproximar
        ? 'Aproxime o mapa para carregar os postos desta área'
        : '${vis.length} de ${s.todos.length} postos carregados na área'
            '${cidade != null ? ' · $cidade' : ''}'
            '${s.origem.isNotEmpty ? ' · dados: ${s.origem}' : ''}'
            '${s.buscaTruncada ? ' · resultados truncados, refine a busca' : ''}';
    return Padding(padding: const EdgeInsets.only(top: 2),
      child: Row(children: [
        if (s.carregandoArea || s.buscando) ...[
          const SizedBox(width: 12, height: 12,
            child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 6),
        ],
        Expanded(child: Text(texto, style: TextStyle(
          color: cs.onSurfaceVariant, fontSize: 11.5))),
      ]));
  }

  Widget _topo(List<Posto> vis) {
    final cs = Theme.of(context).colorScheme;
    return Glass(padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('De Olho no Posto',
              style: TextStyle(color: cs.onSurface,
                fontWeight: FontWeight.w800, fontSize: 16))),
          ]),
          _notaEscopo(vis),
          _buscaField(), _chipsMedias(),
        ]));
  }

  Widget _painel(List<Posto> vis) {
    final cs = Theme.of(context).colorScheme;
    return Glass(padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('De Olho no Posto — ${s.cidadeAtual ?? 'MG + Caldas Novas/GO'}'
            ' · Fiscalização & Preços ANP 2026',
          style: TextStyle(color: cs.onSurface,
            fontWeight: FontWeight.w800, fontSize: 18)),
        _notaEscopo(vis),
        _buscaField(), _chipsMedias(),
        const Divider(),
        Expanded(child: _lista(vis)),
      ]));
  }

  Widget _buscaField() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: TextField(controller: _busca,
      textInputAction: TextInputAction.search,
      onSubmitted: (_) => _buscar(),
      decoration: InputDecoration(
        hintText: 'Posto, bairro ou cidade (ex.: Caldas Novas)…',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: IconButton(
          tooltip: 'Buscar na API (cidade ou posto)',
          icon: const Icon(Icons.travel_explore),
          onPressed: _buscar),
        filled: true,
        fillColor: Theme.of(context).colorScheme.surfaceContainerHighest
            .withValues(alpha: .55),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(vertical: 12)),
      onChanged: (v) => s.atualizarFiltros(s.filtros.copyWith(busca: v))));

  Widget _chipsMedias() {
    // Escopo trocou e a média nova não chegou: indisponível, nunca a
    // média da cidade anterior.
    if (s.mediasCarregando) {
      return const Align(alignment: Alignment.centerLeft,
        child: Chip(label: Text('Médias carregando…'),
          visualDensity: VisualDensity.compact));
    }
    final m = s.medias;
    return SingleChildScrollView(scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final k in ['gasolina', 'etanol', 'diesel_s10', 'aditivada'])
          if (m[k] != null) Padding(padding: const EdgeInsets.only(right: 6),
            child: FilterChip(
              label: Text('${fuelLabels[k]} ${brl(m[k]!)} média'),
              selected: s.filtros.combustivel == k,
              onSelected: (on) => s.atualizarFiltros(on
                ? s.filtros.copyWith(combustivel: k)
                : s.filtros.copyWith(limpaCombustivel: true)))),
      ]));
  }

  void _abrirLista() {
    showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => ListenableBuilder(listenable: s, builder: (ctx, _) {
        final cs = Theme.of(ctx).colorScheme;
        return SafeArea(child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.7,
          child: Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('Postos (${s.visiveis.length})',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800,
                    color: cs.onSurface))),
                IconButton(onPressed: () => Navigator.pop(ctx),
                  tooltip: 'Fechar', icon: const Icon(Icons.close)),
              ]),
              Expanded(child: _lista(s.visiveis, fecharAoTocar: true)),
            ]))));
      }));
  }

  Widget _lista(List<Posto> vis, {bool fecharAoTocar = false}) {
    final cs = Theme.of(context).colorScheme;
    if (vis.isEmpty) {
      return Center(child: Text('Nenhum posto com esses filtros',
          style: TextStyle(color: cs.onSurfaceVariant)));
    }
    return ListView.builder(itemCount: vis.length, itemBuilder: (_, i) {
      final p = vis[i];
      final comb = s.filtros.combustivel;
      return ListTile(dense: true,
        leading: CircleAvatar(radius: 8, backgroundColor: statusColors[p.status]),
        title: Text(p.nome, style: TextStyle(color: cs.onSurface, fontSize: 13),
          maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text('${p.bandeira} · ${p.bairro}'
            '${p.cidadeUf != null ? ' · ${p.cidadeUf}' : ''}',
          style: TextStyle(color: cs.onSurfaceVariant, fontSize: 11)),
        trailing: comb != null && p.precos[comb] != null
          ? Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(brl(p.precos[comb]!.preco), style: TextStyle(
                color: i == 0 ? const Color(0xFF059669) : cs.onSurface,
                fontWeight: FontWeight.w800)),
              Text(p.precos[comb]!.fonteLabel, style: TextStyle(
                color: cs.onSurfaceVariant, fontSize: 9,
                fontWeight: FontWeight.w700)),
            ]) : null,
        onTap: () {
          if (fecharAoTocar) Navigator.pop(context);
          s.selecionar(p);
          if (p.temCoords) _map.move(LatLng(p.lat!, p.lon!), 15);
        });
    });
  }
}
