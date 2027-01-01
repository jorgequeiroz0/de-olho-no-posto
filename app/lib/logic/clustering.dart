import 'dart:math';
import '../models/posto.dart';

/// Cluster manual em grade (sem dependência nova): agrupa postos que
/// cairiam a menos de ~72px um do outro no zoom atual. Teto de
/// marcadores renderizados: se passar, a célula dobra até caber.
class PostoCluster {
  final double lat, lon; // centroide dos postos do grupo
  final List<Posto> postos;
  const PostoCluster(this.lat, this.lon, this.postos);
  int get count => postos.length;
  bool get isSingle => postos.length == 1;
  Posto get unico => postos.first;
  int contagemStatus(String status) =>
      postos.where((p) => p.status == status).length;
  bool get temGrave => postos.any((p) => p.status == 'grave');
  bool get temFormal => postos.any((p) => p.status == 'formal');
  /// Pior status do grupo p/ colorir/sinalizar a bolha: grave vence
  /// formal; sem nenhum dos dois, null (sem alerta).
  String? get severidade =>
      temGrave ? 'grave' : (temFormal ? 'formal' : null);
}

/// Graus por célula de cluster no zoom dado: o mundo tem 256·2^z px e
/// 360°, então 72px ≈ 101,25/2^z graus.
double clusterCellDeg(double zoom) => 101.25 / pow(2, zoom);

List<PostoCluster> clusterPostos(List<Posto> postos, double zoom,
    {int maxMarkers = 400}) {
  final comCoords = postos.where((p) => p.temCoords).toList();
  if (comCoords.isEmpty) return const [];
  var cell = clusterCellDeg(zoom);
  var clusters = _agrupar(comCoords, cell);
  // BH inteira em zoom baixo ainda pode passar do teto: dobra a célula.
  for (var i = 0; clusters.length > maxMarkers && i < 12; i++) {
    cell *= 2;
    clusters = _agrupar(comCoords, cell);
  }
  // Maiores primeiro (bolhas grandes por baixo dos marcadores únicos).
  clusters.sort((a, b) => b.count.compareTo(a.count));
  return clusters;
}

List<PostoCluster> _agrupar(List<Posto> postos, double cellDeg) {
  final grupos = <String, List<Posto>>{};
  for (final p in postos) {
    final k = '${(p.lon! / cellDeg).floor()}_${(p.lat! / cellDeg).floor()}';
    (grupos[k] ??= []).add(p);
  }
  return grupos.values.map((ps) {
    var lat = 0.0, lon = 0.0;
    for (final p in ps) { lat += p.lat!; lon += p.lon!; }
    return PostoCluster(lat / ps.length, lon / ps.length, ps);
  }).toList();
}
