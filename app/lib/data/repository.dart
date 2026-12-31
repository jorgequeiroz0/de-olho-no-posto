import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../logic/geo.dart';
import '../models/posto.dart';
import 'area_cache.dart';

/// Acesso à API por área/cidade (nunca o estado inteiro) + fallbacks
/// offline (cache por célula fica no AppState; aqui: cache legado v1 e
/// seed embutido de Uberlândia).
class PostosRepository {
  static const apiBase = String.fromEnvironment('API_BASE',
      defaultValue: 'https://postoanp.thermotime.workers.dev');
  static const _cacheLegadoKey = 'postos_cache_v1';

  final http.Client _client;
  final AreaCache cache;
  PostosRepository({http.Client? client, AreaCache? cache})
      : _client = client ?? http.Client(),
        cache = cache ?? AreaCache();

  Future<({List<Posto> postos, bool truncado})> _getPostos(
      Map<String, String> params) async {
    final uri = Uri.parse('$apiBase/api/postos')
        .replace(queryParameters: params);
    final r = await _client.get(uri).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      throw StateError('API ${r.statusCode} em /api/postos?$params');
    }
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    final list = (body['postos'] as List?) ?? [];
    return (
      postos: list
          .whereType<Map>()
          .map((e) =>
              Posto.fromJson(e.map((k, v) => MapEntry(k.toString(), v))))
          .toList(),
      truncado: body['truncado'] == true,
    );
  }

  /// Postos dentro da caixa visível (carga inicial e pan/zoom).
  Future<List<Posto>> fetchBBox(BBox bbox) async =>
      (await _getPostos({'bbox': bbox.toApiParam()})).postos;

  /// Postos de um município (busca por cidade; nome sem acento ok).
  Future<List<Posto>> fetchMunicipio(String cidade, {String? uf}) async =>
      (await _getPostos(
              {'municipio': cidade, if (uf != null) 'uf': uf}))
          .postos;

  /// Busca textual na API (nome/endereço/CNPJ), teto de 200. O flag
  /// `truncado` da API sobe p/ a UI avisar p/ refinar a busca.
  Future<({List<Posto> postos, bool truncado})> fetchBusca(String q) =>
      _getPostos({'q': q, 'limit': '200'});

  /// Médias escopadas à cidade atual (ou à caixa, se a cidade é
  /// desconhecida). Escolhe, por combustível, a coleta ANP mais recente;
  /// sem ANP no escopo, a fonte mais recente que houver.
  Future<Map<String, double>> fetchMedias(
      {String? municipio, String? uf, BBox? bbox}) async {
    final params = <String, String>{
      if (municipio != null) 'municipio': municipio,
      if (uf != null) 'uf': uf,
      if (municipio == null && bbox != null) 'bbox': bbox.toApiParam(),
    };
    final uri = Uri.parse('$apiBase/api/medias')
        .replace(queryParameters: params.isEmpty ? null : params);
    final r = await _client.get(uri).timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw StateError('API ${r.statusCode} em /api/medias');
    final list = ((jsonDecode(r.body)['medias'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
    return pickMedias(list);
  }

  static Map<String, double> pickMedias(List<Map<String, dynamic>> medias) {
    final melhor = <String, Map<String, dynamic>>{};
    int rank(Map<String, dynamic> m) =>
        (m['fonte']?.toString().startsWith('anp_') ?? false) ? 1 : 0;
    for (final m in medias) {
      final comb = m['combustivel']?.toString();
      if (comb == null || m['media'] is! num) continue;
      final atual = melhor[comb];
      if (atual == null ||
          rank(m) > rank(atual) ||
          (rank(m) == rank(atual) &&
              (m['data_coleta']?.toString() ?? '')
                      .compareTo(atual['data_coleta']?.toString() ?? '') >
                  0)) {
        melhor[comb] = m;
      }
    }
    return melhor.map((k, v) => MapEntry(k, (v['media'] as num).toDouble()));
  }

  /// Cache da v1 (lista inteira de Uberlândia) — só fallback offline de
  /// quem atualizou o app; não é mais gravado.
  Future<List<Posto>> carregarCacheLegado() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheLegadoKey);
      if (raw == null) return [];
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => Posto.fromJson(
                  e.map((k, v) => MapEntry(k.toString(), v)))
              .comCidade('Uberlândia', 'MG'))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Seed embutido (Uberlândia) — abertura offline sem nenhum cache.
  Future<List<Posto>> carregarSeed() async {
    final raw = await rootBundle
        .loadString('assets/data/postos_uberlandia_anp_2026.json');
    final data = jsonDecode(raw) as Map<String, dynamic>;
    return ((data['postos'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Posto.fromJson(e.map((k, v) => MapEntry(k.toString(), v)))
            .comCidade('Uberlândia', 'MG'))
        .toList();
  }
}
