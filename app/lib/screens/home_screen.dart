import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../logic/clustering.dart';
import '../logic/filters.dart';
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
const _statusOrdem = ['grave', 'formal', 'limpo', 'nao'];

/// Forma do status (não só cor): grave ▲, formal ◆, limpo ●✓,
/// não fiscalizado ●?. [anelAnp] troca a borda branca pelo anel
/// azul de preço do levantamento ANP (azul p/ não confundir com o
/// laranja do status formal — anel laranja sobre o círculo cinza '?'
/// lia como 'círculo laranja com ?').
class FormaStatus extends StatelessWidget {
  final String status;
  final double size;
  final bool anelAnp;
  const FormaStatus(this.status, {this.size = 30, this.anelAnp = false});
  @override Widget build(BuildContext context) {
    final forma = _forma();
    if (!anelAnp) return forma;
    // Anel azul externo separado da forma por respiro branco.
    return Container(width: size + 6, height: size + 6,
      decoration: BoxDecoration(shape: BoxShape.circle,
        border: Border.all(color: const Color(0xFF0B5FFF), width: 2.5)),
      child: Center(child: forma));
  }
  Widget _forma() {
    final cor = statusColors[status] ?? Colors.grey;
    const borda = Colors.white;
    const largura = 2.0;
    const sombra = [BoxShadow(color: Colors.black26, blurRadius: 3)];
    switch (status) {
      case 'grave':
        return SizedBox(width: size, height: size,
          child: Stack(alignment: Alignment.center, children: [
            CustomPaint(size: Size(size, size),
              painter: _TrianguloPainter(cor, borda, largura)),
            Padding(padding: EdgeInsets.only(top: size * .22),
              child: Icon(Icons.priority_high, color: Colors.white,
                size: size * .5)),
          ]));
      case 'formal':
        final lado = size * .78;
        return SizedBox(width: size, height: size,
          child: Center(child: Transform.rotate(angle: math.pi / 4,
            child: Container(width: lado, height: lado,
              decoration: BoxDecoration(color: cor, boxShadow: sombra,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: borda, width: largura))))));
      case 'limpo':
        return Container(width: size, height: size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: cor,
            boxShadow: sombra,
            border: Border.all(color: borda, width: largura)),
          child: Icon(Icons.check, color: Colors.white, size: size * .62));
      default: // nao
        return Container(width: size, height: size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: cor,
            boxShadow: sombra,
            border: Border.all(color: borda, width: largura)),
          alignment: Alignment.center,
          child: Text('?', style: TextStyle(color: Colors.white,
            fontWeight: FontWeight.w800, fontSize: size * .58, height: 1)));
    }
  }
}

class _TrianguloPainter extends CustomPainter {
  final Color cor, borda;
  final double largura;
  const _TrianguloPainter(this.cor, this.borda, this.largura);
  @override void paint(Canvas canvas, Size size) {
    final path = ui.Path()
      ..moveTo(size.width / 2, 1)
      ..lineTo(size.width - 1, size.height - 1)
      ..lineTo(1, size.height - 1)
      ..close();
    canvas.drawShadow(path, Colors.black38, 3, false);
    canvas.drawPath(path, Paint()..color = cor);
    canvas.drawPath(path, Paint()
      ..color = borda
      ..style = PaintingStyle.stroke
      ..strokeWidth = largura
      ..strokeJoin = StrokeJoin.round);
  }
  @override bool shouldRepaint(_TrianguloPainter old) =>
      cor != old.cor || borda != old.borda || largura != old.largura;
}

/// Máscara progressiva de CNPJ (XX.XXX.XXX/XXXX-XX) só quando a
/// entrada é quase só dígitos; texto com letras passa intacto.
class _CnpjFormatter extends TextInputFormatter {
  static bool ehCnpj(String texto) {
    final digitos = texto.replaceAll(RegExp(r'\D'), '').length;
    final letras = texto.replaceAll(RegExp(r'[^A-Za-zÀ-ÿ]'), '').length;
    return digitos >= 3 && letras == 0;
  }
  @override TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    if (!ehCnpj(newValue.text)) return newValue;
    var d = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (d.length > 14) d = d.substring(0, 14);
    final b = StringBuffer();
    for (var i = 0; i < d.length; i++) {
      if (i == 2 || i == 5) b.write('.');
      if (i == 8) b.write('/');
      if (i == 12) b.write('-');
      b.write(d[i]);
    }
    final texto = b.toString();
    return TextEditingValue(text: texto,
        selection: TextSelection.collapsed(offset: texto.length));
  }
}


/// Fileira horizontal com fade na borda direita: o corte do último
/// chip lê como "tem mais para o lado", não como truncamento.
class ScrollFade extends StatelessWidget {
  final Widget child;
  const ScrollFade({super.key, required this.child});
  @override Widget build(BuildContext context) {
    final fundo = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF0B1220) : Colors.white;
    return Stack(children: [
      SingleChildScrollView(scrollDirection: Axis.horizontal, child: child),
      Positioned(right: 0, top: 0, bottom: 0, width: 28,
        child: IgnorePointer(child: DecoratedBox(
          decoration: BoxDecoration(gradient: LinearGradient(
            begin: Alignment.centerLeft, end: Alignment.centerRight,
            colors: [fundo.withValues(alpha: 0), fundo.withValues(alpha: .85)]))))),
    ]);
  }
}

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
  bool _mapPronto = false, _bootConcluido = false, _buscaTemTexto = false;
  Timer? _debounce, _debounceBusca;
  AppState get s => widget.state;

  @override void initState() {
    super.initState();
    // Pulso só roda com marcador grave visível (ver build).
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
    _busca.addListener(() {
      final tem = _busca.text.isNotEmpty;
      if (tem != _buscaTemTexto && mounted) {
        setState(() => _buscaTemTexto = tem);
      }
    });
    _boot();
    WidgetsBinding.instance.addPostFrameCallback((_) => _talvezOnboarding());
  }
  @override void dispose() {
    _debounce?.cancel();
    _debounceBusca?.cancel();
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

  // CNPJ vai p/ filtro/API só com dígitos (é assim que está no dado);
  // a máscara é só exibição no campo.
  String _normalizarBusca(String texto) => _CnpjFormatter.ehCnpj(texto)
      ? texto.replaceAll(RegExp(r'\D'), '')
      : texto.trim();

  Future<void> _buscar() async {
    _debounceBusca?.cancel();
    final q = _normalizarBusca(_busca.text);
    if (q.isEmpty) return;
    s.atualizarFiltros(s.filtros.copyWith(busca: q));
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

  // Limpar padrão preserva busca/combustível (ver Filtros.limpar);
  // no estado vazio limpa tudo, senão o vazio pode persistir.
  void _limparFiltros({bool tudo = false}) {
    if (!tudo) {
      s.atualizarFiltros(s.filtros.limpar());
      return;
    }
    _debounceBusca?.cancel();
    _busca.clear();
    s.atualizarFiltros(
        s.filtros.limpar().copyWith(busca: '', limpaCombustivel: true));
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
      final semResultados = vis.isEmpty && s.todos.isNotEmpty &&
          !s.carregandoArea && !detalheAberto;
      final erroSemDados = s.erro != null && s.todos.isEmpty &&
          !s.carregandoArea && !detalheAberto;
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
              child: KeyedSubtree(key: _topoKey,
                child: _topo(vis, colapsado: detalheAberto))),
          // Controles laterais enxutos: localização + camadas (zoom
          // só no desktop, onde não há pinça). Somem com o detalhe.
          if (!detalheAberto)
            Positioned(right: 12,
              top: safeTop + (desktop ? 16 : 8 + _alturaTopo + 8),
              child: _controles(desktop)),
          // Atribuição discreta no canto inferior esquerdo; some com
          // o detalhe no mobile (no desktop vai p/ o topo direito).
          if (detalheAberto && desktop)
            Positioned(right: 10, top: safeTop + 8, child: _atribuicao())
          else if (!detalheAberto)
            Positioned(left: desktop ? 404 : 10,
              bottom: safeBottom + 10, child: _atribuicao()),
          // Vazio/erro: cartão acima da atribuição, sem detalhe aberto.
          if (semResultados || erroSemDados)
            Positioned(left: desktop ? 404 : 10, right: 10,
              bottom: safeBottom + 36,
              child: erroSemDados ? _cartaoErro() : _cartaoVazio()),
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

  Widget _cartaoVazio() {
    final cs = Theme.of(context).colorScheme;
    return Glass(padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: Row(children: [
        Icon(Icons.search_off, color: cs.onSurfaceVariant),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min, children: [
            Text('Nenhum posto encontrado', style: TextStyle(
              color: cs.onSurface, fontWeight: FontWeight.w700)),
            Text('Ajuste a busca ou limpe os filtros.', style: TextStyle(
              color: cs.onSurfaceVariant, fontSize: 12)),
          ])),
        TextButton(onPressed: () => _limparFiltros(tudo: true),
          child: const Text('Limpar filtros')),
      ]));
  }

  Widget _cartaoErro() {
    final cs = Theme.of(context).colorScheme;
    return Glass(padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: Row(children: [
        Icon(Icons.cloud_off, color: cs.error),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min, children: [
            Text('Não foi possível atualizar', style: TextStyle(
              color: cs.onSurface, fontWeight: FontWeight.w700)),
            Text('Verifique a conexão e tente de novo.', style: TextStyle(
              color: cs.onSurfaceVariant, fontSize: 12)),
          ])),
        TextButton(onPressed: () => s.garantirArea(s.ultimoBBox ??
            (_mapPronto
                ? _bboxDaCamera().expandir(0.1)
                : BBox(_centroInicial.longitude - 0.09,
                    _centroInicial.latitude - 0.07,
                    _centroInicial.longitude + 0.09,
                    _centroInicial.latitude + 0.07))),
          child: const Text('Tentar novamente')),
      ]));
  }

  Widget _controles(bool desktop) {
    final cs = Theme.of(context).colorScheme;
    Widget btn(IconData i, VoidCallback f, String tip) =>
      Padding(padding: const EdgeInsets.only(bottom: 8),
        child: Tooltip(message: tip, child: Material(
          color: cs.surface.withValues(alpha: .92),
          elevation: 3, shape: const CircleBorder(),
          child: InkWell(customBorder: const CircleBorder(), onTap: f,
            child: SizedBox(width: 48, height: 48,
              child: Icon(i, color: cs.onSurface, size: 22))),
        )));
    return Column(children: [
      if (desktop) ...[
        btn(Icons.add, () => _map.move(_map.camera.center, _map.camera.zoom + 1), 'Aproximar'),
        btn(Icons.remove, () => _map.move(_map.camera.center, _map.camera.zoom - 1), 'Afastar'),
      ],
      btn(Icons.my_location, _localizar, 'Minha localização'),
      btn(Icons.layers, _trocarCamada, 'Camadas: $_camada'),
    ]);
  }

  void _trocarCamada() {
    final keys = _camadas.keys.toList();
    setState(() => _camada = keys[(keys.indexOf(_camada) + 1) % keys.length]);
  }

  // ---------- Menu ⋮, sobre, onboarding ----------
  Widget _menu() {
    final cs = Theme.of(context).colorScheme;
    PopupMenuItem<String> item(String valor, IconData icone, String rotulo) =>
      PopupMenuItem(value: valor, child: Row(children: [
        Icon(icone, size: 20, color: cs.onSurfaceVariant),
        const SizedBox(width: 12), Text(rotulo),
      ]));
    return PopupMenuButton<String>(
      tooltip: 'Mais opções',
      icon: Icon(Icons.more_vert, color: cs.onSurface),
      onSelected: (v) {
        switch (v) {
          case 'tema':
            s.alternarTema();
            setState(() => _camada = s.temaEscuro ? 'Escuro' : 'Claro');
          case 'sobre':
            _sobre();
          case 'como':
            _mostrarOnboarding();
        }
      },
      itemBuilder: (_) => [
        item('tema', s.temaEscuro ? Icons.light_mode : Icons.dark_mode,
            s.temaEscuro ? 'Tema claro' : 'Tema escuro'),
        item('sobre', Icons.info_outline, 'Sobre os dados'),
        item('como', Icons.help_outline, 'Como funciona'),
      ]);
  }

  Widget _legendaStatus() {
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final st in _statusOrdem)
        Padding(padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            FormaStatus(st, size: 22),
            const SizedBox(width: 10),
            Text(statusLabels[st] ?? st,
              style: TextStyle(color: cs.onSurface)),
          ])),
    ]);
  }

  String get _origemAmigavel => switch (s.origem) {
        'api' => 'atualizados agora',
        'cache' => 'salvos offline (cache de 48h)',
        _ when s.origem.startsWith('seed') => 'dados iniciais offline',
        _ when s.origem.startsWith('cache') => 'salvos offline (sem rede)',
        _ => 'ainda carregando',
      };

  void _sobre() => showDialog(context: context, builder: (_) => AlertDialog(
    title: const Text('Sobre os dados'),
    content: SingleChildScrollView(child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Cadastro e fiscalização: ANP, cruzamento por CNPJ das planilhas semanais de 2026. '
          'Preços: Levantamento de Preços da ANP (amostra, data de coleta no card) e Baratão. '
          'Auto de infração e interdição são medidas em processo administrativo, com direito a defesa — não são condenação definitiva. '
          'Posto sem fiscalização não é posto aprovado. Cobertura: Minas Gerais e Caldas Novas/GO, '
          'carregada por área conforme o mapa (cache offline de 48h por região).'),
        const SizedBox(height: 12),
        _legendaStatus(),
        const SizedBox(height: 6),
        Text('Dados atuais: $_origemAmigavel.'),
      ])),
    actions: [TextButton(onPressed: () => Navigator.pop(context),
      child: const Text('Fechar'))]));

  Future<void> _talvezOnboarding() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('onboarding_visto') ?? false) return;
    } catch (_) {
      return; // sem prefs (ex.: teste): não bloqueia a abertura
    }
    if (mounted) await _mostrarOnboarding();
  }

  Future<void> _mostrarOnboarding() async {
    var naoMostrar = true;
    await showDialog<void>(context: context, builder: (ctx) =>
      StatefulBuilder(builder: (ctx, setLocal) => AlertDialog(
        title: const Text('Como funciona'),
        content: SingleChildScrollView(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min, children: [
            const Text(
              'O De Olho no Posto mostra a fiscalização da ANP e os preços '
              'dos postos de MG e Caldas Novas/GO no mapa. Toque num '
              'marcador para ver detalhes, preços e a data da coleta. '
              'Auto de infração não é condenação definitiva, e posto sem '
              'fiscalização não é posto aprovado.'),
            const SizedBox(height: 12),
            _legendaStatus(),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Não mostrar novamente'),
              value: naoMostrar,
              onChanged: (v) => setLocal(() => naoMostrar = v ?? true)),
          ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx),
            child: const Text('Pular')),
          FilledButton(onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendi')),
        ])));
    if (naoMostrar) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('onboarding_visto', true);
      } catch (_) {/* best-effort */}
    }
  }

  // ---------- Filtros em painel próprio ----------
  void _abrirFiltros() {
    showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => ListenableBuilder(listenable: s, builder: (ctx, _) {
        final f = s.filtros;
        final contagens = contagensStatus(s.todos);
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
                TextButton(onPressed: () => _limparFiltros(),
                  child: const Text('Limpar')),
                IconButton(onPressed: () => Navigator.pop(ctx),
                  tooltip: 'Fechar', icon: const Icon(Icons.close)),
              ]),
              const SizedBox(height: 8),
              secao('Fiscalização ANP', [
                for (final st in _statusOrdem)
                  FilterChip(
                    avatar: FormaStatus(st, size: 18),
                    label: Text('${statusLabels[st]} (${contagens[st] ?? 0})'),
                    selected: f.status.contains(st),
                    onSelected: (on) => _alternarStatus(st, on)),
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

  void _alternarStatus(String st, bool on) {
    final set = {...s.filtros.status};
    if (on) { set.add(st); } else { set.remove(st); }
    s.atualizarFiltros(s.filtros.copyWith(status: set));
  }

  Marker _marker(Posto p, List<Posto> vis) {
    final comb = s.filtros.combustivel;
    final info = comb == null ? null : p.precos[comb];
    final menor = comb != null && vis.isNotEmpty && vis.first.cnpj == p.cnpj;
    // Forma do status em caixa de toque de 48dp; grave pulsa.
    Widget forma = FormaStatus(p.status, size: 30, anelAnp: p.temPrecoAnp);
    if (p.status == 'grave') {
      forma = AnimatedBuilder(animation: _pulse,
        builder: (_, child) => Transform.scale(
            scale: 1 + _pulse.value * .22, child: child),
        child: forma);
    }
    return Marker(point: LatLng(p.lat!, p.lon!),
      width: info != null ? 84 : 48, height: info != null ? 86 : 48,
      child: Semantics(button: true,
        label: '${p.nome}, ${statusLabels[p.status] ?? p.status}',
        onTap: () => s.selecionar(p),
        child: ExcludeSemantics(child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => s.selecionar(p),
          child: Column(mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center, children: [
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
              SizedBox(width: 48, height: 48, child: Center(child: forma)),
            ])))));
  }

  Marker _clusterMarker(PostoCluster c) {
    final cs = Theme.of(context).colorScheme;
    final d = c.count >= 100 ? 56.0 : (c.count >= 10 ? 52.0 : 48.0);
    final graves = c.postos.where((p) => p.status == 'grave').length;
    final formais = c.postos.where((p) => p.status == 'formal').length;
    // Anel denuncia a severidade escondida no agrupamento.
    final anel = c.temGrave
        ? statusColors['grave']!
        : (c.temFormal ? statusColors['formal']! : Colors.white);
    void aproximar() => _map.move(LatLng(c.lat, c.lon),
        (_map.camera.zoom + 2).clamp(3, 17).toDouble());
    return Marker(point: LatLng(c.lat, c.lon), width: d + 14, height: d + 10,
      child: Semantics(button: true,
        label: '${c.count} postos agrupados'
            '${graves > 0 ? ', $graves grave(s)' : ''}'
            '${formais > 0 ? ', $formais com auto formal' : ''}. '
            'Toque para aproximar',
        onTap: aproximar,
        child: ExcludeSemantics(child: GestureDetector(
          behavior: HitTestBehavior.opaque, onTap: aproximar,
          child: Stack(clipBehavior: Clip.none, alignment: Alignment.center,
            children: [
              Container(width: d, height: d,
                decoration: BoxDecoration(shape: BoxShape.circle,
                  color: cs.primary.withValues(alpha: .88),
                  border: Border.all(color: anel,
                    width: c.temGrave || c.temFormal ? 3.5 : 2),
                  boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)]),
                alignment: Alignment.center,
                child: Text('${c.count}', style: TextStyle(
                  color: cs.onPrimary, fontWeight: FontWeight.w800,
                  fontSize: c.count >= 100 ? 13 : 14))),
              if (c.temGrave) Positioned(top: -2, right: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(
                    color: statusColors['grave'],
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white, width: 1.5)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.warning_amber, color: Colors.white, size: 11),
                    const SizedBox(width: 2),
                    Text('$graves', style: const TextStyle(
                      color: Colors.white, fontSize: 10,
                      fontWeight: FontWeight.w800, height: 1)),
                  ]))),
            ])))));
  }

  // Nota de escopo: filtros/lista/médias valem p/ o já carregado.
  Widget _notaEscopo(List<Posto> vis) {
    final cs = Theme.of(context).colorScheme;
    final cidade = s.cidadeAtual;
    final String texto;
    if (s.precisaAproximar) {
      texto = 'Aproxime o mapa para carregar os postos desta área';
    } else {
      final onde = cidade != null ? 'em $cidade' : 'na área';
      final quantos = vis.length == s.todos.length
          ? '${s.todos.length} postos $onde'
          : '${vis.length} de ${s.todos.length} postos $onde';
      final frescor = s.origem == 'api'
          ? 'atualizado agora'
          : (s.origem.isNotEmpty ? 'salvo offline' : null);
      texto = quantos +
          (frescor != null ? ' · $frescor' : '') +
          (s.buscaTruncada ? ' · resultados truncados, refine a busca' : '');
    }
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

  Widget _badgeOffline() {
    final cs = Theme.of(context).colorScheme;
    final em = s.cacheEm;
    String dois(int v) => v.toString().padLeft(2, '0');
    final data = em == null ? ''
        : ' · ${dois(em.day)}/${dois(em.month)} ${dois(em.hour)}:${dois(em.minute)}';
    return Padding(padding: const EdgeInsets.only(top: 6),
      child: Align(alignment: Alignment.centerLeft,
        child: Chip(
          avatar: Icon(Icons.wifi_off, size: 16, color: cs.onErrorContainer),
          label: Text('Offline — dados em cache$data'),
          backgroundColor: cs.errorContainer,
          labelStyle: TextStyle(color: cs.onErrorContainer, fontSize: 12),
          visualDensity: VisualDensity.compact,
          side: BorderSide.none)));
  }

  Widget _linhaTitulo(String titulo, double tamanho) {
    final cs = Theme.of(context).colorScheme;
    return Row(children: [
      Expanded(child: Text(titulo, style: TextStyle(color: cs.onSurface,
        fontWeight: FontWeight.w800, fontSize: tamanho))),
      _menu(),
    ]);
  }

  // Busca + ações + chips (some no mobile com o detalhe aberto).
  Widget _corpoTopo({required bool comLista}) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (s.offline) _badgeOffline(),
      _buscaField(),
      _linhaAcoes(comLista: comLista),
      _chipsStatus(),
      _chipsMedias(),
    ]);

  Widget _topo(List<Posto> vis, {required bool colapsado}) {
    return Glass(padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
      child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          _linhaTitulo('De Olho no Posto', 16),
          _notaEscopo(vis),
          AnimatedSize(duration: const Duration(milliseconds: 250),
            alignment: Alignment.topCenter,
            child: colapsado
                ? const SizedBox.shrink()
                : Padding(padding: const EdgeInsets.only(right: 6),
                    child: _corpoTopo(comLista: true))),
        ]));
  }

  Widget _painel(List<Posto> vis) {
    return Glass(padding: const EdgeInsets.fromLTRB(14, 10, 8, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _linhaTitulo(
          'De Olho no Posto — ${s.cidadeAtual ?? 'MG + Caldas Novas/GO'}'
          ' · Fiscalização & Preços ANP 2026', 18),
        _notaEscopo(vis),
        Padding(padding: const EdgeInsets.only(right: 6),
          child: _corpoTopo(comLista: false)),
        const Divider(),
        Expanded(child: Padding(padding: const EdgeInsets.only(right: 6),
          child: _lista(vis))),
      ]));
  }

  Widget _linhaAcoes({required bool comLista}) {
    return Padding(padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Expanded(child: Badge(
          isLabelVisible: _filtrosAtivos > 0,
          label: Text('$_filtrosAtivos'),
          child: OutlinedButton.icon(onPressed: _abrirFiltros,
            icon: const Icon(Icons.tune, size: 18),
            label: const Text('Filtros')))),
        if (comLista) ...[
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton.icon(onPressed: _abrirLista,
            icon: const Icon(Icons.list, size: 18),
            label: const Text('Lista'))),
        ],
      ]));
  }

  // Legenda-filtro: forma + nome curto + contagem; toque alterna.
  Widget _chipsStatus() {
    final contagens = contagensStatus(s.todos);
    return Padding(padding: const EdgeInsets.only(bottom: 8),
      child: ScrollFade(
        child: Row(children: [
          for (final st in _statusOrdem)
            Padding(padding: const EdgeInsets.only(right: 6),
              child: FilterChip(
                avatar: FormaStatus(st, size: 18),
                label: Text('${statusLabelsCurtos[st] ?? st} (${contagens[st] ?? 0})'),
                selected: s.filtros.status.contains(st),
                visualDensity: VisualDensity.compact,
                labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                onSelected: (on) => _alternarStatus(st, on))),
          if (s.filtros.temFiltroAtivo)
            ActionChip(
              avatar: const Icon(Icons.filter_alt_off, size: 16),
              label: const Text('Limpar filtros'),
              visualDensity: VisualDensity.compact,
              onPressed: () => _limparFiltros()),
        ])));
  }

  Widget _buscaField() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: TextField(controller: _busca,
      textInputAction: TextInputAction.search,
      inputFormatters: [_CnpjFormatter()],
      onSubmitted: (_) => _buscar(),
      decoration: InputDecoration(
        hintText: 'Buscar posto, bairro ou cidade',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _buscaTemTexto
            ? IconButton(tooltip: 'Limpar busca',
                icon: const Icon(Icons.close),
                onPressed: () {
                  _debounceBusca?.cancel();
                  _busca.clear();
                  s.atualizarFiltros(s.filtros.copyWith(busca: ''));
                })
            : null,
        filled: true,
        fillColor: Theme.of(context).colorScheme.surfaceContainerHighest
            .withValues(alpha: .55),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(vertical: 12)),
      // Filtro local com debounce; enviar dispara a busca remota.
      onChanged: (v) {
        _debounceBusca?.cancel();
        _debounceBusca = Timer(const Duration(milliseconds: 350), () {
          if (mounted) {
            s.atualizarFiltros(
                s.filtros.copyWith(busca: _normalizarBusca(v)));
          }
        });
      }));

  Widget _chipsMedias() {
    // Primeira carga: esqueleto no lugar das médias.
    if (s.carregandoArea && s.todos.isEmpty) {
      final cs = Theme.of(context).colorScheme;
      return Semantics(label: 'Carregando postos',
        child: ExcludeSemantics(child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (var i = 0; i < 3; i++)
              Padding(padding: const EdgeInsets.only(right: 6),
                child: Container(width: 110, height: 32,
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16)))),
          ]))));
    }
    // Escopo trocou e a média nova não chegou: indisponível, nunca a
    // média da cidade anterior.
    if (s.mediasCarregando) {
      return const Align(alignment: Alignment.centerLeft,
        child: Chip(label: Text('Médias carregando…'),
          visualDensity: VisualDensity.compact));
    }
    final m = s.medias;
    return ScrollFade(
      child: Row(children: [
        for (final k in ['gasolina', 'etanol', 'diesel_s10', 'aditivada'])
          if (m[k] != null) Padding(padding: const EdgeInsets.only(right: 6),
            child: FilterChip(
              label: Text('${fuelLabels[k]} · ${brl(m[k]!)}'),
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
        leading: FormaStatus(p.status, size: 22),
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
