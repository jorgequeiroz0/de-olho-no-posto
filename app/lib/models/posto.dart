class Posto {
  final String nome, cnpj, bandeira, endereco, bairro, status;
  final double? lat, lon;
  final List<String> detalhes, apps;
  final Map<String, double> precos;
  final String? coleta, anpAut, bandeiraVinc;
  const Posto({required this.nome, required this.cnpj, required this.bandeira,
    required this.endereco, required this.bairro, required this.status,
    this.lat, this.lon, this.detalhes = const [], this.apps = const [],
    this.precos = const {}, this.coleta, this.anpAut, this.bandeiraVinc});
  bool get temPrecoAnp => precos.isNotEmpty;
  bool get temCoords => lat != null && lon != null;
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
      apps: ((j['apps'] as List?) ?? []).map((e) => e.toString()).toList(),
      precos: precos, coleta: p['coleta']?.toString(),
      anpAut: j['anp_aut']?.toString(), bandeiraVinc: j['bandeira_vinc']?.toString());
  }
  Map<String, dynamic> toJson() => {'nome': nome, 'cnpj': cnpj, 'bandeira': bandeira,
    'endereco': endereco, 'bairro': bairro, 'status': status, 'lat': lat, 'lon': lon,
    'detalhes': detalhes, 'apps': apps,
    'precos': {...precos, if (coleta != null) 'coleta': coleta},
    'anp_aut': anpAut, 'bandeira_vinc': bandeiraVinc};
}
String fmtCnpj(String c) {
  final d = c.replaceAll(RegExp(r'\D'), '');
  if (d.length != 14) return c;
  return '${d.substring(0,2)}.${d.substring(2,5)}.${d.substring(5,8)}/${d.substring(8,12)}-${d.substring(12)}';
}
