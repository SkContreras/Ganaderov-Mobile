import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/config/supabase_config.dart';
import 'inventory.dart';

const captureOptions = {
  'reuse': 'Repetir raza, lote y potrero al agregar otro',
  'nextTag': 'Sugerir el siguiente arete disponible',
  'today': 'Usar hoy como fecha de ingreso',
  'draft': 'Recuperar borradores de altas',
  'large': 'Controles grandes para captura',
};
const captureDefaults = {
  'breed': 'Raza habitual',
  'lot': 'Lote habitual',
  'paddock': 'Potrero habitual',
  'color': 'Color frecuente',
  'prefix': 'Prefijo de arete',
};

String nextFreeTag(String original, Set<String> used) {
  final match = RegExp(r'\d+(?!.*\d)').firstMatch(original);
  if (match == null) return '';
  final digits = match.group(0)!;
  var n = BigInt.parse(digits);
  for (var i = 0; i <= used.length; i++) {
    n += BigInt.one;
    final tag = original.replaceRange(
      match.start,
      match.end,
      n.toString().padLeft(digits.length, '0'),
    );
    if (!used.contains(tag.toLowerCase())) return tag;
  }
  return '';
}

class LocalRanchSettings {
  const LocalRanchSettings(this.snapshot);
  final InventorySnapshot snapshot;
  static const storage = FlutterSecureStorage();
  String key(String section) =>
      'ganaderov.v1.$section:${SupabaseConfig.url}:${snapshot.userId}:${snapshot.ownerId}';
  Future<Map<String, dynamic>> read(String section) async {
    if (snapshot.userId.isEmpty || snapshot.ownerId.isEmpty) return {};
    final raw = await storage.read(key: key(section));
    return raw == null ? {} : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<void> write(String section, Map<String, dynamic> data) async {
    if (snapshot.userId.isEmpty || snapshot.ownerId.isEmpty) {
      throw StateError('Falta la cuenta o el rancho.');
    }
    if (data.isEmpty) {
      await storage.delete(key: key(section));
      return;
    }
    await storage.write(key: key(section), value: jsonEncode(data));
  }

  Future<Map<String, dynamic>> preferences() async {
    final layout = snapshot.config['layout'];
    final shared = layout is Map && layout['capture'] is Map
        ? layout['capture'] as Map
        : {};
    final local = await read('capture');
    return {
      for (final k in captureOptions.keys)
        k: local[k] ?? shared[k] ?? (k != 'large'),
      'defaults': <String, dynamic>{
        if (shared['defaults'] is Map) ...shared['defaults'] as Map,
        if (local['defaults'] is Map) ...local['defaults'] as Map,
      },
    };
  }
}

Map<String, String> captureSeed(
  InventorySnapshot s,
  Map<String, dynamic> prefs,
  Map<String, String> previous,
) {
  final defaults = prefs['defaults'] as Map? ?? {};
  final prefix = defaults['prefix']?.toString().trim() ?? '';
  final tag = previous['tag'] ?? (prefix.isEmpty ? '' : '${prefix}000');
  final candidate = prefs['nextTag'] == true
      ? nextFreeTag(
          tag,
          s.animals.map((a) => a.value('tag').toLowerCase()).toSet(),
        )
      : prefix;
  return {
    for (final key in ['breed', 'lot', 'paddock', 'color'])
      if (defaults[key] is String) key: defaults[key] as String,
    if (prefs['reuse'] == true)
      for (final key in ['breed', 'lot', 'paddock'])
        if (previous[key] != null) key: previous[key]!,
    if (prefs['today'] == true)
      'entryDate': DateTime.now().toIso8601String().split('T').first,
    if (candidate.isNotEmpty) 'tag': candidate,
  };
}
