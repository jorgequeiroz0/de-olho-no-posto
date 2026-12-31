import '../models/posto.dart';
import 'filters.dart';
import 'geo.dart';

/// Busca unificada (campo único): digitar filtra os postos já carregados
/// na hora; enviar (Enter/lupa) consulta a API.
/// Regra de decisão no envio:
///  1. Tenta município ("Caldas Novas", "Belo Horizonte/MG", "caldas").
///     Aceita como cidade se o nome casa exato (sem acento) com algum
///     município retornado, OU se não há nenhum resultado local — assim
///     "Santa Maria" (cidade) vence, mas um posto chamado "Caldas"
///     já na tela não é sequestrado pela cidade vizinha.
///  2. Senão, busca por nome/endereço/CNPJ na API (?q=).
/// Cidade aceita limpa o filtro de texto (senão "caldas novas" filtraria
/// os próprios postos da cidade) e move o mapa p/ o centroide.
const ufsBrasil = {
  'AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG','PA',
  'PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO',
};

/// "Caldas Novas/GO" | "Caldas Novas - GO" | "Caldas Novas GO" ->
/// (cidade: 'Caldas Novas', uf: 'GO'). Sem sufixo de UF válido, uf null.
({String cidade, String? uf}) parseCidadeUf(String query) {
  final q = query.trim().replaceAll(RegExp(r'\s+'), ' ');
  final m = RegExp(r'^(.+?)[\s/\-]+([A-Za-z]{2})$').firstMatch(q);
  if (m != null && ufsBrasil.contains(m.group(2)!.toUpperCase())) {
    return (cidade: m.group(1)!.trim(), uf: m.group(2)!.toUpperCase());
  }
  return (cidade: q, uf: null);
}

bool ehCidadeExata(String cidade, Iterable<Posto> resultados) {
  final alvo = semAcento(cidade.trim());
  return resultados.any((p) =>
      p.municipio != null && semAcento(p.municipio!) == alvo);
}

bool aceitarComoCidade({
  required String cidade,
  required List<Posto> resultadosCidade,
  required int resultadosLocais,
}) =>
    resultadosCidade.isNotEmpty &&
    (ehCidadeExata(cidade, resultadosCidade) || resultadosLocais == 0);

/// Município com mais postos no conjunto (escopo das médias/nota da área).
({String municipio, String? uf, int total})? municipioDominante(
    Iterable<Posto> postos) {
  final contagem = <String, ({String municipio, String? uf, int total})>{};
  for (final p in postos) {
    if (p.municipio == null) continue;
    final k = '${p.municipio}/${p.uf ?? ''}';
    final atual = contagem[k];
    contagem[k] = (municipio: p.municipio!, uf: p.uf,
        total: (atual?.total ?? 0) + 1);
  }
  if (contagem.isEmpty) return null;
  return contagem.values.reduce((a, b) => b.total > a.total ? b : a);
}

enum TipoBusca { cidade, postos, nenhum }

class ResultadoBusca {
  final TipoBusca tipo;
  final double? lat, lon, zoom;
  final String? municipio, uf;
  final int total;
  final bool truncado; // API cortou no teto: refinar a busca
  final String mensagem;
  const ResultadoBusca(this.tipo, {this.lat, this.lon, this.zoom,
    this.municipio, this.uf, this.total = 0, this.truncado = false,
    required this.mensagem});
  bool get temDestino => lat != null && lon != null;
}

/// Destino no mapa p/ um conjunto de resultados (centroide + zoom que
/// enquadra a caixa; posto único aproxima mais).
({double lat, double lon, double zoom})? destinoPara(List<Posto> postos) {
  final c = centroid(postos);
  if (c == null) return null;
  final b = boundsOf(postos);
  final zoom = postos.where((p) => p.temCoords).length <= 1
      ? 15.0
      : (b == null ? 12.0 : zoomForBounds(b.expandir(0.15)));
  return (lat: c.lat, lon: c.lon, zoom: zoom);
}
