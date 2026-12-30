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
      interdicao: motivo.toLowerCase().contains('interdi'));
  }
  Map<String, dynamic> toJson() => {'periodo': periodo, 'status': status,
    'motivo': motivo, 'interdicao_cautelar': interdicao};
}

class Posto {
  final String nome, cnpj, bandeira, endereco, bairro, status;
  final double? lat, lon;
  final List<String> detalhes, apps;
  final List<Fiscalizacao> fiscalizacoes;
  final Map<String, double> precos;
  final String? coleta, anpAut, bandeiraVinc, municipio, uf;
  const Posto({required this.nome, required this.cnpj, required this.bandeira,
    required this.endereco, required this.bairro, required this.status,
    this.lat, this.lon, this.detalhes = const [], this.apps = const [],
    this.fiscalizacoes = const [],
    this.precos = const {}, this.coleta, this.anpAut, this.bandeiraVinc,
    this.municipio, this.uf});
  bool get temPrecoAnp => precos.isNotEmpty;
  bool get temCoords => lat != null && lon != null;
  // Motivos estruturados; cai para os detalhes do seed quando a API/cache
  // ainda não traz fiscalizacoes.
  List<Fiscalizacao> get motivos => fiscalizacoes.isNotEmpty
      ? fiscalizacoes
      : detalhes.map((d) => Fiscalizacao.fromDetalhe(d, status)).toList();
  factory Posto.fromJson(Map<String, dynamic> j) {
    final p = (j['precos'] as Map?) ?? {};
    final precos = <String, double>{};
    p.forEach((k, v) { if (v is num) precos[k.toString()] = v.toDouble();
      else if (v is Map && v['preco'] is num) precos[k.toString()] = (v['preco'] as num).toDouble(); });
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
      precos: precos, coleta: p['coleta']?.toString(),
      anpAut: j['anp_aut']?.toString(), bandeiraVinc: j['bandeira_vinc']?.toString(),
      municipio: j['municipio']?.toString(), uf: j['uf']?.toString());
  }
  Map<String, dynamic> toJson() => {'nome': nome, 'cnpj': cnpj, 'bandeira': bandeira,
    'endereco': endereco, 'bairro': bairro, 'status': status, 'lat': lat, 'lon': lon,
    'detalhes': detalhes, 'apps': apps,
    'fiscalizacoes': fiscalizacoes.map((f) => f.toJson()).toList(),
    'precos': {...precos, if (coleta != null) 'coleta': coleta},
    'anp_aut': anpAut, 'bandeira_vinc': bandeiraVinc,
    'municipio': municipio, 'uf': uf};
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
    apps: apps, fiscalizacoes: fiscalizacoes, precos: precos, coleta: coleta,
    anpAut: anpAut, bandeiraVinc: bandeiraVinc,
    municipio: this.municipio ?? municipio, uf: this.uf ?? uf);
}
