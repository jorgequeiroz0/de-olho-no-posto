import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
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

class HomeScreen extends StatefulWidget {
  final AppState state;
  const HomeScreen({super.key, required this.state});
  @override State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  final _map = MapController();
  final _busca = TextEditingController();
  late final AnimationController _pulse;
  String _camada = 'Claro'; // acompanha o tema claro padrão
  LatLng? _eu;
  AppState get s => widget.state;

  @override void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))
      ..repeat(reverse: true);
    s.carregar();
  }
  @override void dispose() { _pulse.dispose(); _busca.dispose(); super.dispose(); }

  Future<void> _localizar() async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
    final pos = await Geolocator.getCurrentPosition();
    setState(() => _eu = LatLng(pos.latitude, pos.longitude));
    _map.move(_eu!, 14);
  }

  int get _filtrosAtivos {
    final f = s.filtros;
    return (4 - f.status.length) + (f.soPreco ? 1 : 0) +
        f.apps.length + (f.bandeira != null ? 1 : 0);
  }

  @override Widget build(BuildContext context) {
    return ListenableBuilder(listenable: s, builder: (context, _) {
      final cs = Theme.of(context).colorScheme;
      if (s.loadState == LoadState.loading) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (s.loadState == LoadState.error) {
        return Scaffold(body: SafeArea(child: Center(child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            Text('Erro ao carregar dados', style: TextStyle(color: cs.onSurface)),
            Text(s.erro ?? '', style: TextStyle(color: cs.onSurfaceVariant)),
            const SizedBox(height: 12),
            FilledButton(onPressed: s.carregar, child: const Text('Tentar de novo')),
          ]))));
      }
      final vis = s.visiveis;
      final size = MediaQuery.sizeOf(context);
      final desktop = size.width >= 900;
      final safeTop = MediaQuery.paddingOf(context).top;
      final safeBottom = MediaQuery.paddingOf(context).bottom;
      final detalheAberto = s.selecionado != null;
      return Scaffold(
        body: Stack(children: [
          FlutterMap(mapController: _map,
            options: MapOptions(initialCenter: _centro, initialZoom: 12,
              onTap: (_, __) => s.selecionar(null)),
            children: [
              TileLayer(urlTemplate: _camadas[_camada],
                userAgentPackageName: 'br.postos.uberlandia_anp'),
              MarkerLayer(markers: [
                for (final p in vis.where((p) => p.temCoords)) _marker(p, vis),
                if (_eu != null) Marker(point: _eu!, width: 22, height: 22,
                  child: const Icon(Icons.my_location, color: Colors.blue)),
              ]),
            ]),
          // Topo respeitando a barra de status/notificações
          if (desktop)
            Positioned(left: 12, top: safeTop + 12, bottom: safeBottom + 12,
              width: 380, child: _painel(vis))
          else
            Positioned(left: 10, right: 10, top: safeTop + 8, child: _topo(vis)),
          // Sem lista inferior na abertura: mapa livre; detalhe só ao
          // tocar num posto. A lista fica atrás do botão lateral.
          // Controles laterais: somem com o card de detalhe aberto,
          // para nunca sobrepor o card nem o botão de fechar.
          if (!detalheAberto)
            Positioned(right: 12, top: safeTop + (desktop ? 16 : 196),
              child: _controles()),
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
      'Posto sem fiscalização não é posto aprovado. Origem atual dos dados: ${s.origem}.'),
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
    final preco = comb == null ? null : p.precos[comb];
    final menor = comb != null && vis.isNotEmpty && vis.first.cnpj == p.cnpj;
    return Marker(point: LatLng(p.lat!, p.lon!),
      width: preco != null ? 76 : 30, height: preco != null ? 44 : 30,
      child: GestureDetector(onTap: () => s.selecionar(p),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (preco != null) Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: menor ? const Color(0xFF059669) : Colors.white,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: menor ? Colors.white : const Color(0xFFD97706)),
              boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)]),
            child: Text(brl(preco), style: TextStyle(
              color: menor ? Colors.white : const Color(0xFF1E293B),
              fontSize: 11, fontWeight: FontWeight.w800))),
          AnimatedBuilder(animation: _pulse, builder: (_, __) {
            final extra = p.status == 'grave' ? _pulse.value * 6 : 0.0;
            return Container(width: 16 + extra, height: 16 + extra,
              decoration: BoxDecoration(shape: BoxShape.circle, color: cor,
                border: Border.all(
                  color: p.temPrecoAnp ? const Color(0xFFD97706) : Colors.white,
                  width: p.temPrecoAnp ? 2.5 : 1.5),
                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 3)]));
          }),
        ])));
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
            Text('${vis.length}/${s.todos.length}',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12,
                fontWeight: FontWeight.w600)),
          ]),
          _buscaField(), _chipsMedias(),
        ]));
  }

  Widget _painel(List<Posto> vis) {
    final cs = Theme.of(context).colorScheme;
    return Glass(padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('De Olho no Posto — Uberlândia · Fiscalização & Preços ANP 2026',
          style: TextStyle(color: cs.onSurface,
            fontWeight: FontWeight.w800, fontSize: 18)),
        Text('${vis.length} de ${s.todos.length} postos · dados: ${s.origem}',
          style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
        _buscaField(), _chipsMedias(),
        const Divider(),
        Expanded(child: _lista(vis)),
      ]));
  }

  Widget _buscaField() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: TextField(controller: _busca,
      decoration: InputDecoration(
        hintText: 'Buscar nome, bairro, bandeira, CNPJ…',
        prefixIcon: const Icon(Icons.search),
        filled: true,
        fillColor: Theme.of(context).colorScheme.surfaceContainerHighest
            .withValues(alpha: .55),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        contentPadding: const EdgeInsets.symmetric(vertical: 12)),
      onChanged: (v) => s.atualizarFiltros(s.filtros.copyWith(busca: v))));

  Widget _chipsMedias() {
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
    if (vis.isEmpty) return Center(child: Text(
      'Nenhum posto com esses filtros', style: TextStyle(color: cs.onSurfaceVariant)));
    return ListView.builder(itemCount: vis.length, itemBuilder: (_, i) {
      final p = vis[i];
      final comb = s.filtros.combustivel;
      return ListTile(dense: true,
        leading: CircleAvatar(radius: 8, backgroundColor: statusColors[p.status]),
        title: Text(p.nome, style: TextStyle(color: cs.onSurface, fontSize: 13),
          maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text('${p.bandeira} · ${p.bairro}',
          style: TextStyle(color: cs.onSurfaceVariant, fontSize: 11)),
        trailing: comb != null && p.precos[comb] != null
          ? Text(brl(p.precos[comb]!), style: TextStyle(
              color: i == 0 ? const Color(0xFF059669) : cs.onSurface,
              fontWeight: FontWeight.w800)) : null,
        onTap: () {
          if (fecharAoTocar) Navigator.pop(context);
          s.selecionar(p);
          if (p.temCoords) _map.move(LatLng(p.lat!, p.lon!), 15);
        });
    });
  }
}
