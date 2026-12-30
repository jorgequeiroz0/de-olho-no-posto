import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../logic/geo.dart';
import '../models/posto.dart';

/// Cache offline por área: uma entrada JSON por célula da grade de 0,25°
/// em shared_preferences, com timestamp. TTL único de 48h (cadastro,
/// fiscalização e preços juntos — preço ANP é semanal, então 48h não
/// esconde coleta nova por muito tempo e evita dois TTLs p/ sincronizar).
/// Célula expirada ainda é lida como fallback offline (mostra o que tem
/// enquanto tenta atualizar). Teto de células guardadas com despejo das
/// mais antigas, p/ o cache não crescer sem limite viajando pelo estado.
class AreaCache {
  static const ttl = Duration(hours: 48);
  static const maxCells = 160;
  static const _prefix = 'area_cache_v2_';
  static const _indexKey = 'area_cache_v2_index';

  static bool fresco(DateTime ts, DateTime agora) =>
      agora.difference(ts) < ttl;

  static String encodeCell(List<Posto> postos, DateTime ts) => jsonEncode({
        'ts': ts.toUtc().toIso8601String(),
        'postos': postos.map((p) => p.toJson()).toList(),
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
    // Índice chave->ts p/ despejo LRU simples.
    final index = _lerIndex(prefs);
    index[cell.key] = ts.millisecondsSinceEpoch;
    if (index.length > maxCells) {
      final ordenadas = index.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final e in ordenadas.take(index.length - maxCells)) {
        await prefs.remove('$_prefix${e.key}');
        index.remove(e.key);
      }
    }
    await prefs.setString(_indexKey, jsonEncode(index));
  }

  Map<String, int> _lerIndex(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_indexKey);
      if (raw == null) return {};
      return (jsonDecode(raw) as Map)
          .map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }
}
