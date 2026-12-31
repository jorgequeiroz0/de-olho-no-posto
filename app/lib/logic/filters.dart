import '../models/posto.dart';
String semAcento(String s) {
  const from = 'áàâãäéèêëíìîïóòôõöúùûüçñÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑ';
  const to = 'aaaaaeeeeiiiiooooouuuucnAAAAAEEEEIIIIOOOOOUUUUCN';
  final b = StringBuffer();
  for (final ch in s.split('')) { final i = from.indexOf(ch); b.write(i >= 0 ? to[i] : ch); }
  return b.toString().toLowerCase();
}
class Filtros {
  final String busca; final Set<String> status; final bool soPreco;
  final Set<String> apps; final String? bandeira; final String? combustivel;
  const Filtros({this.busca = '', this.status = const {'grave','formal','limpo','nao'},
    this.soPreco = false, this.apps = const {}, this.bandeira, this.combustivel});
  Filtros copyWith({String? busca, Set<String>? status, bool? soPreco,
    Set<String>? apps, String? bandeira, bool limpaBandeira = false,
    String? combustivel, bool limpaCombustivel = false}) => Filtros(
    busca: busca ?? this.busca, status: status ?? this.status,
    soPreco: soPreco ?? this.soPreco, apps: apps ?? this.apps,
    bandeira: limpaBandeira ? null : (bandeira ?? this.bandeira),
    combustivel: limpaCombustivel ? null : (combustivel ?? this.combustivel));
}
List<Posto> aplicarFiltros(List<Posto> postos, Filtros f) {
  final q = semAcento(f.busca.trim());
  var out = postos.where((p) {
    if (!f.status.contains(p.status)) return false;
    if (f.soPreco && !p.temPrecoAnp) return false;
    if (f.apps.isNotEmpty && !f.apps.every(p.apps.contains)) return false;
    if (f.bandeira != null && p.bandeira != f.bandeira) return false;
    if (q.isNotEmpty) {
      final hay = semAcento('${p.nome} ${p.bairro} ${p.endereco} ${p.bandeira} ${p.cnpj} ${p.municipio ?? ''} ${p.uf ?? ''}');
      if (!hay.contains(q)) return false;
    }
    return true;
  }).toList();
  final c = f.combustivel;
  if (c != null) {
    // Menor preço primeiro, qualquer que seja a fonte (o rótulo da
    // fonte vai junto no marcador/lista p/ não passar Baratão por ANP).
    out = out.where((p) => p.precos.containsKey(c)).toList()
      ..sort((a, b) => a.precoDe(c)!.compareTo(b.precoDe(c)!));
  }
  return out;
}
/// Média local de fallback: SÓ preços do levantamento ANP — misturar
/// Baratão na mesma média distorcia a comparação do card.
Map<String, double> mediasAnp(Iterable<Posto> postos) {
  final soma = <String, double>{}, n = <String, int>{};
  for (final p in postos) {
    p.precos.forEach((k, v) {
      if (!v.ehAnp) return;
      soma[k] = (soma[k] ?? 0) + v.preco;
      n[k] = (n[k] ?? 0) + 1;
    });
  }
  return soma.map((k, v) => MapEntry(k, v / n[k]!));
}
/// Regra dos 70% com etanol e gasolina da MESMA fonte (ANP de
/// preferência; senão Baratão). Misturar fontes compara coletas e
/// metodologias diferentes.
({double ratio, String fonteLabel})? regra70Info(Posto p) {
  for (final anp in [true, false]) {
    final e = p.precos['etanol'], g = p.precos['gasolina'];
    if (e == null || g == null || g.preco == 0) return null;
    final ok = anp ? (e.ehAnp && g.ehAnp) : (e.ehBaratao && g.ehBaratao);
    if (ok) {
      return (ratio: e.preco / g.preco,
          fonteLabel: anp ? 'ANP' : 'Baratão');
    }
  }
  return null;
}
double? regra70(Posto p) => regra70Info(p)?.ratio;
