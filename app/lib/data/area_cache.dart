import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../logic/filters.dart' show semAcento;
import '../logic/geo.dart';
import '../models/posto.dart';

/// Cache offline por área: uma entrada JSON por célula da grade de 0,25°
/// em shared_preferences, com timestamp. TTL único de 48h (cadastro,
/// fiscalização e preços juntos — preço ANP é semanal, então 48h não
/// esconde coleta nova por muito tempo e evita dois TTLs p/ sincronizar).
/// Célula expirada ainda é lida como fallback offline (mostra o que tem
/// enquanto tenta atualizar). Teto de células guardadas com despejo das
/// mais antigas, p/ o cache não crescer sem limite viajando pelo estado.
///
/// Postos SEM coordenada não cabem em célula: ficam numa entrada à
/// parte por município/UF (mesmo TTL/despejo), p/ continuarem na lista
/// offline — sem marcador, como pede o README da API.
///
/// O payload gravado é o [Posto.paraCache] (motivo truncado em ~300
/// caracteres): no navegador o shared_preferences é localStorage
/// (~5 MB/domínio) e a descrição completa de cada fiscalização era o
/// que mais pesava.
class AreaCache {
  static const ttl = Duration(hours: 48);
  static const maxCells = 160;
  static const maxMunicipiosSemCoord = 60;
  static const _prefix = 'area_cache_v2_';
  static const _indexKey = 'area_cache_v2_index';
  static const _semCoordPrefix = 'sem_coord_v2_';
  static const _semCoordIndexKey = 'sem_coord_v2_index';

  static bool fresco(DateTime ts, DateTime agora) =>
      agora.difference(ts) < ttl;

  static String encodeCell(List<Posto> postos, DateTime ts) => jsonEncode({
        'ts': ts.toUtc().toIso8601String(),
        'postos': postos.map((p) => p.paraCache().toJson()).toList(),
      });

  static ({List<Posto> postos, DateTime ts})? decodeCell(String? raw) {
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final ts = DateTime.parse(j['ts'] as String);
      final postos = ((j['postos'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => Posto.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v))))
          .toList();
      return (postos: postos, ts: ts);
    } catch (_) {
      return null; // cache corrompido = cache ausente
    }
  }

  Future<({List<Posto> postos, DateTime ts})?> ler(GridCell cell) async {
    final prefs = await SharedPreferences.getInstance();
    return decodeCell(prefs.getString('$_prefix${cell.key}'));
  }

  Future<void> gravar(GridCell cell, List<Posto> postos,
      {DateTime? agora}) async {
    final prefs = await SharedPreferences.getInstance();
    final ts = agora ?? DateTime.now();
    await prefs.setString('$_prefix${cell.key}', encodeCell(postos, ts));
    await _registrar(prefs, _indexKey, _prefix, cell.key, ts, maxCells);
  }

  /// Chave dos sem-coordenada de um município (sem acento/caixa, p/
  /// "Uberlândia" e "uberlandia" caírem na mesma entrada).
  static String chaveSemCoord(String municipio, String? uf) {
    final norm = semAcento(municipio.trim())
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return '${norm}_${(uf ?? '').toLowerCase()}';
  }

  Future<({List<Posto> postos, DateTime ts})?> lerSemCoord(
      String municipio, String? uf) async {
    final prefs = await SharedPreferences.getInstance();
    return decodeCell(
        prefs.getString('$_semCoordPrefix${chaveSemCoord(municipio, uf)}'));
  }

  Future<void> gravarSemCoord(String municipio, String? uf,
      List<Posto> postos, {DateTime? agora}) async {
    final prefs = await SharedPreferences.getInstance();
    final ts = agora ?? DateTime.now();
    final chave = chaveSemCoord(municipio, uf);
    await prefs.setString(
        '$_semCoordPrefix$chave', encodeCell(postos, ts));
    await _registrar(prefs, _semCoordIndexKey, _semCoordPrefix, chave,
        ts, maxMunicipiosSemCoord);
  }

  // Índice chave->ts p/ despejo LRU simples.
  Future<void> _registrar(SharedPreferences prefs, String indexKey,
      String prefix, String chave, DateTime ts, int teto) async {
    final index = _lerIndex(prefs, indexKey);
    index[chave] = ts.millisecondsSinceEpoch;
    if (index.length > teto) {
      final ordenadas = index.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final e in ordenadas.take(index.length - teto)) {
        await prefs.remove('$prefix${e.key}');
        index.remove(e.key);
      }
    }
    await prefs.setString(indexKey, jsonEncode(index));
  }

  Map<String, int> _lerIndex(SharedPreferences prefs, String indexKey) {
    try {
      final raw = prefs.getString(indexKey);
      if (raw == null) return {};
      return (jsonDecode(raw) as Map)
          .map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }
}
