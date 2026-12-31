class Fiscalizacao {
  final String? periodo;
  final String status, motivo;
  final bool interdicao;
  const Fiscalizacao({this.periodo, required this.status,
    required this.motivo, this.interdicao = false});
  factory Fiscalizacao.fromJson(Map<String, dynamic> j) => Fiscalizacao(
    periodo: j['periodo']?.toString(),
    status: j['status']?.toString() ?? 'nao',
    motivo: (j['motivo'] ?? j['descricao'])?.toString() ?? '',
    interdicao: j['interdicao_cautelar'] == true || j['interdicao_cautelar'] == 1);
  // Seed antigo: "2 a 6/2/2026: motivo..." em detalhes.
  factory Fiscalizacao.fromDetalhe(String d, String statusPosto) {
    final i = d.indexOf(': ');
    final periodo = i > 0 ? d.substring(0, i) : null;
    final motivo = i > 0 ? d.substring(i + 2) : d;
    return Fiscalizacao(periodo: periodo, status: statusPosto, motivo: motivo,
      interdicao: _temInterdicao(motivo));
  }
  // Mesma regra da API (api/functions/api/import.js hasInterdicao):
  // "sem auto/interdição/apreensão" NÃO é interdição.
  static bool _temInterdicao(String descricao) {
    final text = _semAcento(descricao.toLowerCase());
    if (text.contains('interdicao cautelar')) return true;
    if (!text.contains('interdi')) return false;
    return !RegExp(r'\bsem\b[^.]*interdi').hasMatch(text);
  }
  static String _semAcento(String s) {
    const from = 'áàâãäéèêëíìîïóòôõöúùûüçñ';
    const to = 'aaaaaeeeeiiiiooooouuuucn';
    final b = StringBuffer();
    for (final ch in s.split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    return b.toString();
  }
  Map<String, dynamic> toJson() => {'periodo': periodo, 'status': status,
    'motivo': motivo, 'interdicao_cautelar': interdicao};
}

/// Preço de um combustível com a fonte e a data da coleta.
/// `fonte` segue o vocabulário da API: `anp_AAAA_MM_DD` (Levantamento
/// de Preços ANP), `baratao_...` (app Baratão) ou `anp_legado` (seed e
/// cache antigos, que só guardavam o valor + `coleta` — eram preços do
/// levantamento ANP). Sem fonte conhecida, `fonte` é null e o preço
/// não é rotulado como ANP nem Baratão.
class PrecoInfo {
  final double preco;
  final String? fonte;
  final String? dataColeta; // ISO (AAAA-MM-DD) da API ou DD/MM/AAAA do seed
  const PrecoInfo(this.preco, {this.fonte, this.dataColeta});
  bool get ehAnp => fonte?.startsWith('anp_') ?? false;
  bool get ehBaratao => fonte?.startsWith('baratao') ?? false;
  String get fonteLabel => ehAnp ? 'ANP' : (ehBaratao ? 'Baratão' : 'outra fonte');
  Map<String, dynamic> toJson() => {'preco': preco,
    if (fonte != null) 'fonte': fonte,
    if (dataColeta != null) 'data_coleta': dataColeta};
  @override bool operator ==(Object other) => other is PrecoInfo &&
      preco == other.preco && fonte == other.fonte &&
      dataColeta == other.dataColeta;
  @override int get hashCode => Object.hash(preco, fonte, dataColeta);
  @override String toString() =>
      'PrecoInfo($preco, fonte: $fonte, dataColeta: $dataColeta)';
}

/// Data de coleta p/ exibição: ISO da API vira DD/MM/AAAA; o formato
/// do seed (DD/MM/AAAA) passa como está.
String? fmtDataColeta(String? data) {
  if (data == null || data.isEmpty) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(data);
  return m == null ? data : '${m.group(3)}/${m.group(2)}/${m.group(1)}';
}

class Posto {
  final String nome, cnpj, bandeira, endereco, bairro, status;
  final double? lat, lon;
  final List<String> detalhes, apps;
  final List<Fiscalizacao> fiscalizacoes;
  final Map<String, PrecoInfo> precos;
  final String? anpAut, bandeiraVinc, municipio, uf;
  const Posto({required this.nome, required this.cnpj, required this.bandeira,
    required this.endereco, required this.bairro, required this.status,
    this.lat, this.lon, this.detalhes = const [], this.apps = const [],
    this.fiscalizacoes = const [],
    this.precos = const {}, this.anpAut, this.bandeiraVinc,
    this.municipio, this.uf});
  // Só preço do levantamento ANP conta — Baratão não é preço ANP.
  bool get temPrecoAnp => precos.values.any((p) => p.ehAnp);
  bool get temPrecoBaratao => precos.values.any((p) => p.ehBaratao);
  Map<String, PrecoInfo> get precosAnp =>
      Map.fromEntries(precos.entries.where((e) => e.value.ehAnp));
  Map<String, PrecoInfo> get precosBaratao =>
      Map.fromEntries(precos.entries.where((e) => e.value.ehBaratao));
  Map<String, PrecoInfo> get precosOutros => Map.fromEntries(
      precos.entries.where((e) => !e.value.ehAnp && !e.value.ehBaratao));
  double? precoDe(String combustivel) => precos[combustivel]?.preco;
  // Compat: data de coleta ANP mais recente, formatada p/ exibição.
  String? get coleta {
    final datas = precosAnp.values
        .map((p) => p.dataColeta).whereType<String>().toList()..sort();
    return datas.isEmpty ? null : fmtDataColeta(datas.last);
  }
  bool get temCoords => lat != null && lon != null;
  // Motivos estruturados; cai para os detalhes do seed quando a API/cache
  // ainda não traz fiscalizacoes.
  List<Fiscalizacao> get motivos => fiscalizacoes.isNotEmpty
      ? fiscalizacoes
      : detalhes.map((d) => Fiscalizacao.fromDetalhe(d, status)).toList();
  factory Posto.fromJson(Map<String, dynamic> j) {
    final precos = <String, PrecoInfo>{};
    final raw = j['precos'];
    if (raw is Map) {
      // API/cache novo: {combustivel: {preco, data_coleta, fonte}}.
      // Seed/cache legado: {combustivel: valor, coleta: 'DD/MM/AAAA'}.
      final coletaLegado = raw['coleta']?.toString();
      raw.forEach((k, v) {
        final comb = k.toString();
        if (comb == 'coleta') return;
        if (v is num) {
          precos[comb] = PrecoInfo(v.toDouble(),
              fonte: 'anp_legado', dataColeta: coletaLegado);
        } else if (v is Map && v['preco'] is num) {
          precos[comb] = PrecoInfo((v['preco'] as num).toDouble(),
              fonte: v['fonte']?.toString(),
              dataColeta: (v['data_coleta'] ?? v['dataColeta'])?.toString());
        }
      });
    } else if (raw is List) {
      // Formato lista [{combustivel, preco, data_coleta, fonte}].
      for (final e in raw.whereType<Map>()) {
        final comb = e['combustivel']?.toString();
        if (comb == null || e['preco'] is! num) continue;
        precos[comb] = PrecoInfo((e['preco'] as num).toDouble(),
            fonte: e['fonte']?.toString(),
            dataColeta: (e['data_coleta'] ?? e['dataColeta'])?.toString());
      }
    }
    return Posto(
      nome: j['nome']?.toString() ?? '', cnpj: j['cnpj']?.toString() ?? '',
      bandeira: j['bandeira']?.toString() ?? '',
      endereco: j['endereco']?.toString() ?? '',
      bairro: j['bairro']?.toString() ?? '',
      status: j['status']?.toString() ?? 'nao',
      lat: (j['lat'] as num?)?.toDouble(), lon: (j['lon'] as num?)?.toDouble(),
      detalhes: ((j['detalhes'] as List?) ?? []).map((e) => e.toString()).toList(),
      fiscalizacoes: ((j['fiscalizacoes'] as List?) ?? [])
          .whereType<Map>().map((e) => Fiscalizacao.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)))).toList(),
      apps: ((j['apps'] as List?) ?? []).map((e) => e.toString()).toList(),
      precos: precos,
      anpAut: j['anp_aut']?.toString(), bandeiraVinc: j['bandeira_vinc']?.toString(),
      municipio: j['municipio']?.toString(), uf: j['uf']?.toString());
  }
  Map<String, dynamic> toJson() => {'nome': nome, 'cnpj': cnpj, 'bandeira': bandeira,
    'endereco': endereco, 'bairro': bairro, 'status': status, 'lat': lat, 'lon': lon,
    'detalhes': detalhes, 'apps': apps,
    'fiscalizacoes': fiscalizacoes.map((f) => f.toJson()).toList(),
    'precos': precos.map((k, v) => MapEntry(k, v.toJson())),
    'anp_aut': anpAut, 'bandeira_vinc': bandeiraVinc,
    'municipio': municipio, 'uf': uf};

  /// Cópia enxuta p/ o cache offline: motivo/detalhe truncado em ~300
  /// caracteres (status/período/interdição intactos) p/ o JSON por
  /// célula não estourar a quota do shared_preferences/localStorage.
  /// O card offline mostra o começo do motivo, que é onde está a
  /// infração principal; o texto completo volta com a rede.
  Posto paraCache({int maxMotivo = 300}) {
    String trunc(String s) =>
        s.length <= maxMotivo ? s : '${s.substring(0, maxMotivo)}…';
    return Posto(
      nome: nome, cnpj: cnpj, bandeira: bandeira, endereco: endereco,
      bairro: bairro, status: status, lat: lat, lon: lon,
      detalhes: detalhes.map(trunc).toList(), apps: apps,
      fiscalizacoes: fiscalizacoes.map((f) => Fiscalizacao(
          periodo: f.periodo, status: f.status,
          motivo: trunc(f.motivo), interdicao: f.interdicao)).toList(),
      precos: precos, anpAut: anpAut, bandeiraVinc: bandeiraVinc,
      municipio: municipio, uf: uf);
  }
}
String fmtCnpj(String c) {
  final d = c.replaceAll(RegExp(r'\D'), '');
  if (d.length != 14) return c;
  return '${d.substring(0,2)}.${d.substring(2,5)}.${d.substring(5,8)}/${d.substring(8,12)}-${d.substring(12)}';
}

extension PostoCidade on Posto {
  String? get cidadeUf => municipio == null ? null
      : (uf == null ? municipio : '$municipio/$uf');
  Posto comCidade(String municipio, String uf) => Posto(
    nome: nome, cnpj: cnpj, bandeira: bandeira, endereco: endereco,
    bairro: bairro, status: status, lat: lat, lon: lon, detalhes: detalhes,
    apps: apps, fiscalizacoes: fiscalizacoes, precos: precos,
    anpAut: anpAut, bandeiraVinc: bandeiraVinc,
    municipio: this.municipio ?? municipio, uf: this.uf ?? uf);
}
