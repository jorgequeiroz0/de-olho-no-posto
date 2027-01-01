import '../models/posto.dart';
String semAcento(String s) {
  const from = 'áàâãäéèêëíìîïóòôõöúùûüçñÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇÑ';
  const to = 'aaaaaeeeeiiiiooooouuuucnAAAAAEEEEIIIIOOOOOUUUUCN';
  final b = StringBuffer();
  for (final ch in s.split('')) { final i = from.indexOf(ch); b.write(i >= 0 ? to[i] : ch); }
  return b.toString().toLowerCase();
}

/// Todos os status de fiscalização, na ordem de exibição dos filtros.
const statusTodos = {'grave', 'formal', 'limpo', 'nao'};

/// Contagem por status, sempre com as 4 chaves (zero quando não há
/// nenhum) p/ o painel de filtros não precisar tratar chave ausente.
/// Status desconhecido é ignorado.
Map<String, int> contagensStatus(List<Posto> postos) {
  final out = {for (final st in statusTodos) st: 0};
  for (final p in postos) {
    if (out.containsKey(p.status)) out[p.status] = out[p.status]! + 1;
  }
  return out;
}

class Filtros {
  final String busca; final Set<String> status; final bool soPreco;
  final Set<String> apps; final String? bandeira; final String? combustivel;
  const Filtros({this.busca = '', this.status = statusTodos,
    this.soPreco = false, this.apps = const {}, this.bandeira, this.combustivel});

  /// Filtros no padrão, preservando busca e combustível (a ordenação
  /// por preço é um chip separado do painel de filtros).
  factory Filtros.limpo({String busca = '', String? combustivel}) =>
      Filtros(busca: busca, combustivel: combustivel);

  /// Volta ao padrão (todos os status, sem preço/apps/bandeira)
  /// mantendo a busca digitada e o combustível de ordenação — mesmo
  /// comportamento do botão "Limpar" do painel.
  Filtros limpar() => Filtros.limpo(busca: busca, combustivel: combustivel);

  /// Algum filtro do painel fora do padrão? Busca e combustível não
  /// contam: busca tem campo próprio e combustível é ordenação.
  bool get temFiltroAtivo =>
      status.length != statusTodos.length ||
      !status.containsAll(statusTodos) ||
      soPreco || apps.isNotEmpty || bandeira != null;

  /// Persistência: status/soPreco/apps/bandeira/combustivel. A busca
  /// NÃO persiste (texto transitório, não preferência).
  Map<String, dynamic> toJson() => {
    'status': [for (final st in statusTodos) if (status.contains(st)) st],
    'soPreco': soPreco,
    'apps': apps.toList()..sort(),
    'bandeira': bandeira,
    'combustivel': combustivel,
  };

  factory Filtros.fromJson(Map<String, dynamic> j) {
    Set<String> conjunto(Object? v, {Set<String>? validos}) {
      if (v is! List) return validos ?? const {};
      final out = v.map((e) => e.toString()).toSet();
      return validos == null ? out : out.intersection(validos);
    }
    String? texto(Object? v) =>
        (v is String && v.isNotEmpty) ? v : null;
    return Filtros(
      // Sem a chave = nunca salvou = padrão; lista vazia salva é
      // escolha do usuário (desmarcou todos) e é respeitada.
      status: j.containsKey('status')
          ? conjunto(j['status'], validos: statusTodos)
          : statusTodos,
      soPreco: j['soPreco'] == true,
      apps: conjunto(j['apps']),
      bandeira: texto(j['bandeira']),
      combustivel: texto(j['combustivel']),
    );
  }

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

/// Veredito da regra dos 70% p/ a razão etanol/gasolina: até 70%
/// (inclusive) o etanol compensa.
String regra70Veredito(double ratio) =>
    ratio <= 0.70 ? 'Etanol compensa' : 'Gasolina compensa';
