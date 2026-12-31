import 'dart:math';
import '../models/posto.dart';

/// Caixa geográfica (minLon,minLat,maxLon,maxLat — mesma ordem da API).
class BBox {
  final double minLon, minLat, maxLon, maxLat;
  const BBox(this.minLon, this.minLat, this.maxLon, this.maxLat);
  double get spanLon => maxLon - minLon;
  double get spanLat => maxLat - minLat;
  double get centroLat => (minLat + maxLat) / 2;
  double get centroLon => (minLon + maxLon) / 2;
  bool contem(double lat, double lon) =>
      lat >= minLat && lat <= maxLat && lon >= minLon && lon <= maxLon;
  bool intersecta(BBox outra) =>
      minLon <= outra.maxLon && maxLon >= outra.minLon &&
      minLat <= outra.maxLat && maxLat >= outra.minLat;
  BBox expandir(double fracao) {
    final dLon = spanLon * fracao, dLat = spanLat * fracao;
    return BBox(minLon - dLon, minLat - dLat, maxLon + dLon, maxLat + dLat);
  }
  String toApiParam() => [minLon, minLat, maxLon, maxLat]
      .map((v) => v.toStringAsFixed(6)).join(',');
  @override bool operator ==(Object other) => other is BBox &&
      minLon == other.minLon && minLat == other.minLat &&
      maxLon == other.maxLon && maxLat == other.maxLat;
  @override int get hashCode => Object.hash(minLon, minLat, maxLon, maxLat);
  @override String toString() => 'BBox(${toApiParam()})';
}

/// Grade de cache por área: células de 0,25° (~27 km). Uma cidade média
/// cai em 1–4 células; BH em ~9. Viewport típico em zoom 12 toca 1–4.
const double cellSizeDeg = 0.25;

class GridCell {
  final int ix, iy; // índices da célula (floor(lon/0,25), floor(lat/0,25))
  const GridCell(this.ix, this.iy);
  String get key => '${ix}_$iy';
  BBox get bbox => BBox(ix * cellSizeDeg, iy * cellSizeDeg,
      (ix + 1) * cellSizeDeg, (iy + 1) * cellSizeDeg);
  @override bool operator ==(Object other) =>
      other is GridCell && ix == other.ix && iy == other.iy;
  @override int get hashCode => Object.hash(ix, iy);
  @override String toString() => 'GridCell($key)';
}

GridCell cellFor(double lat, double lon) =>
    GridCell((lon / cellSizeDeg).floor(), (lat / cellSizeDeg).floor());

/// Células que intersectam a caixa (bordas inclusivas).
List<GridCell> cellsIntersecting(BBox b) {
  final x0 = (b.minLon / cellSizeDeg).floor();
  final x1 = (b.maxLon / cellSizeDeg).floor();
  final y0 = (b.minLat / cellSizeDeg).floor();
  final y1 = (b.maxLat / cellSizeDeg).floor();
  return [for (var x = x0; x <= x1; x++)
          for (var y = y0; y <= y1; y++) GridCell(x, y)];
}

int cellCountFor(BBox b) {
  final nx = (b.maxLon / cellSizeDeg).floor() - (b.minLon / cellSizeDeg).floor() + 1;
  final ny = (b.maxLat / cellSizeDeg).floor() - (b.minLat / cellSizeDeg).floor() + 1;
  return nx * ny;
}

/// Menor caixa alinhada à grade cobrindo todas as células dadas — é o
/// bbox de uma única requisição p/ buscar as células que faltam.
BBox bboxOfCells(List<GridCell> cells) {
  var minIx = cells.first.ix, maxIx = cells.first.ix;
  var minIy = cells.first.iy, maxIy = cells.first.iy;
  for (final c in cells) {
    minIx = min(minIx, c.ix); maxIx = max(maxIx, c.ix);
    minIy = min(minIy, c.iy); maxIy = max(maxIy, c.iy);
  }
  return BBox(minIx * cellSizeDeg, minIy * cellSizeDeg,
      (maxIx + 1) * cellSizeDeg, (maxIy + 1) * cellSizeDeg);
}

/// Merge por CNPJ: o novo vence (preço/status mais recentes), sem duplicar.
Map<String, Posto> mergePostos(
    Iterable<Posto> base, Iterable<Posto> novos) {
  final out = <String, Posto>{};
  for (final p in base) { if (p.cnpj.isNotEmpty) out[p.cnpj] = p; }
  for (final p in novos) { if (p.cnpj.isNotEmpty) out[p.cnpj] = p; }
  return out;
}

({double lat, double lon})? centroid(Iterable<Posto> postos) {
  var n = 0; var lat = 0.0, lon = 0.0;
  for (final p in postos) {
    if (!p.temCoords) continue;
    lat += p.lat!; lon += p.lon!; n++;
  }
  return n == 0 ? null : (lat: lat / n, lon: lon / n);
}

BBox? boundsOf(Iterable<Posto> postos) {
  double? minLat, maxLat, minLon, maxLon;
  for (final p in postos) {
    if (!p.temCoords) continue;
    minLat = minLat == null ? p.lat : min(minLat, p.lat!);
    maxLat = maxLat == null ? p.lat : max(maxLat, p.lat!);
    minLon = minLon == null ? p.lon : min(minLon, p.lon!);
    maxLon = maxLon == null ? p.lon : max(maxLon, p.lon!);
  }
  if (minLat == null) return null;
  return BBox(minLon!, minLat, maxLon!, maxLat!);
}

/// Zoom aproximado p/ enquadrar a caixa (cidade inteira na tela).
double zoomForBounds(BBox b) {
  final zLon = log(360 / max(b.spanLon, 0.001)) / ln2;
  final zLat = log(180 / max(b.spanLat, 0.001)) / ln2;
  return min(zLon, zLat).clamp(6.0, 14.0).toDouble();
}
