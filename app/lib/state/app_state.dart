import 'package:flutter/foundation.dart';
import '../data/repository.dart';
import '../logic/filters.dart';
import '../models/posto.dart';
enum LoadState { loading, ready, empty, error }
class AppState extends ChangeNotifier {
  final PostosRepository _repo;
  AppState([PostosRepository? repo]) : _repo = repo ?? PostosRepository();
  LoadState loadState = LoadState.loading;
  List<Posto> todos = [];
  Filtros filtros = const Filtros();
  Posto? selecionado;
  bool temaEscuro = false; // tema claro é o padrão
  String origem = '';
  String? erro;
  List<Posto> get visiveis => aplicarFiltros(todos, filtros);
  Map<String, double> get medias => mediasAnp(todos);
  List<String> get bandeiras => (todos.map((p) => p.bandeira).toSet().toList()..sort());
  Future<void> carregar() async {
    loadState = LoadState.loading; notifyListeners();
    try {
      final r = await _repo.carregar();
      todos = r.postos; origem = r.origem;
      loadState = todos.isEmpty ? LoadState.empty : LoadState.ready;
    } catch (e) { erro = e.toString(); loadState = LoadState.error; }
    notifyListeners();
  }
  void atualizarFiltros(Filtros f) { filtros = f; notifyListeners(); }
  void selecionar(Posto? p) { selecionado = p; notifyListeners(); }
  void alternarTema() { temaEscuro = !temaEscuro; notifyListeners(); }
}
