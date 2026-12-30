import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/posto.dart';
class PostosRepository {
  static const apiBase = String.fromEnvironment('API_BASE',
      defaultValue: 'https://postoanp.thermotime.workers.dev');
  static const _cacheKey = 'postos_cache_v1';
  Future<({List<Posto> postos, String origem})> carregar() async {
    if (apiBase.isNotEmpty) {
      try {
        final r = await http.get(Uri.parse('$apiBase/api/postos'))
            .timeout(const Duration(seconds: 8));
        if (r.statusCode == 200) {
          final list = (jsonDecode(r.body)['postos'] as List)
              .map((e) => Posto.fromJson(e as Map<String, dynamic>)).toList();
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_cacheKey, jsonEncode(list.map((p) => p.toJson()).toList()));
          return (postos: list, origem: 'api');
        }
      } catch (_) {}
    }
    final prefs = await SharedPreferences.getInstance();
    final cache = prefs.getString(_cacheKey);
    if (cache != null) {
      final list = (jsonDecode(cache) as List)
          .map((e) => Posto.fromJson(e as Map<String, dynamic>)).toList();
      if (list.isNotEmpty) return (postos: list, origem: 'cache');
    }
    final raw = await rootBundle.loadString('assets/data/postos_uberlandia_anp_2026.json');
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final list = (data['postos'] as List)
        .map((e) => Posto.fromJson(e as Map<String, dynamic>)).toList();
    return (postos: list, origem: 'seed');
  }
}
