import 'dart:convert';
import 'dart:typed_data';

import '../../livestock/domain/animal_form_config.dart';
import '../../livestock/domain/animal_photos.dart';
import '../../livestock/domain/inventory.dart';
import '../../livestock/domain/event_draft.dart';
import '../../analysis/domain/productive_analysis.dart';
import '../../journeys/domain/journey.dart';
import '../../../core/sync/manual_resolution.dart';
import 'animal_configuration.dart';

const backupLimit = 64 * 1024 * 1024;
const backupCollectionLimit = 10000;

// The web recovery reader also counts deletion markers, even though they
// must never be turned into new deletes when recovering a backup.
void validateBackupCollections(Map<String, dynamic> data) {
  for (final key in [...backupTypes.keys, 'deletedAnimals']) {
    final rows = data[key] ?? const [];
    if (rows is! List) throw const FormatException('Colección inválida.');
    if (rows.length > backupCollectionLimit) {
      throw StateError(
        'La copia supera el límite de 10 000 registros por colección. No se modificaron los datos.',
      );
    }
  }
}

typedef Json = Map<String, dynamic>;
typedef RecoveryStep = ({String action, Json changes});
typedef BackupItem = ({String kind, String id, Json data});

const backupTypes = {
  'animals': 'animal',
  'events': 'event',
  'photos': 'photo',
  'forecasts': 'forecast',
  'journeys': 'journey',
};
const backupNames = {
  'animal': 'Ficha',
  'event': 'Actividad',
  'photo': 'Fotografía',
  'forecast': 'Pronóstico',
  'journey': 'Jornada',
  'config': 'Configuración',
};

/// Keep the parent label with its events, forecasts and photos so a search
/// for an ear tag can recover the complete history without exposing raw IDs.
class BackupIndex {
  BackupIndex(List<BackupItem> items) {
    final names = {
      for (final i in items)
        if (i.kind == 'animal') i.id: _join([i.data['tag'], i.data['name']]),
    };
    for (final item in items) {
      final d = item.data;
      final day = d['date'] ?? d['baselineDate'];
      final title = _join([
        backupNames[item.kind],
        names[d['animalId']],
        d['tag'],
        d['name'],
        if (d['type'] != null) eventTypes[d['type']] ?? d['type'],
        if (d['weight'] is num) '${d['weight']} kg',
        d['label'],
        if (day is String && validDay(day))
          day.split('-').reversed.join('/')
        else
          day,
      ]);
      _titles[item] = title;
      _keys[item] = _fold(
        '$title ${item.id} ${d['animalId'] ?? ''} ${day ?? ''}',
      );
    }
  }

  static String _join(List<dynamic> values) => values
      .whereType<String>()
      .map((v) => v.trim())
      .where((v) => v.isNotEmpty)
      .join(' · ');
  static String _fold(String v) => v
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ü', 'u');

  final _titles = <BackupItem, String>{}, _keys = <BackupItem, String>{};
  String title(BackupItem item) => _titles[item]!;
  List<BackupItem> search(String query) {
    final words = _fold(query).trim().split(RegExp(r'\s+'));
    return [
      for (final e in _keys.entries)
        if (words.every(e.value.contains)) e.key,
    ];
  }
}

void checkBackupOwner(InventorySnapshot s) {
  if (!s.canManage ||
      s.userId.isEmpty ||
      s.userId != s.ownerId ||
      s.role != 'owner') {
    throw StateError(
      'Solo el propietario conectado puede recuperar una copia.',
    );
  }
}

List<BackupItem> parseBackup(
  Uint8List bytes,
  InventorySnapshot s,
  String project,
) {
  checkBackupOwner(s);
  if (bytes.length > backupLimit) {
    throw const FormatException('La copia supera 64 MB.');
  }
  final raw = jsonDecode(utf8.decode(bytes));
  if (raw is! Json ||
      raw['format'] != 'ganadero-backup' ||
      raw['version'] != 1 ||
      ['animals', 'events', 'photos'].any((k) => raw[k] is! List)) {
    throw const FormatException('Copia incompatible.');
  }
  final scope = raw['scope'];
  if (scope != null && scope is! Json) {
    throw const FormatException('Ámbito de copia inválido.');
  }
  for (final metadata in [raw, if (scope is Json) scope]) {
    if ((metadata['ownerId'] != null && metadata['ownerId'] != s.ownerId) ||
        (metadata['projectUrl'] != null && metadata['projectUrl'] != project)) {
      throw StateError('Esta copia corresponde a otro rancho o proyecto.');
    }
  }
  validateBackupCollections(raw);
  final items = <BackupItem>[];
  for (final e in backupTypes.entries) {
    final records = (raw[e.key] as List?) ?? const [];
    final ids = <String>{};
    for (final row in records) {
      if (row is! Json ||
          !validId(row['id']) ||
          !ids.add(row['id'] as String)) {
        throw const FormatException(
          'Hay identificadores inválidos o repetidos.',
        );
      }
      if (e.value == 'event' && row['journeyId'] != null) continue;
      items.add((kind: e.value, id: row['id'] as String, data: row));
    }
  }
  if (raw['animalSettings'] != null) {
    final config = raw['animalSettings'];
    if (config is! Json) {
      throw const FormatException('Configuración no válida.');
    }
    if (config.isNotEmpty) {
      items.add((kind: 'config', id: s.ownerId, data: config));
    }
  }
  return items;
}

bool validId(dynamic v) =>
    v is String &&
    v.trim().isNotEmpty &&
    v.length <= 200 &&
    !RegExp(r'[/\\\x00-\x1f]').hasMatch(v);
bool validDay(dynamic v) =>
    v is String &&
    v.length == 10 &&
    DateTime.tryParse(v)?.toIso8601String().split('T').first == v;
bool validKg(dynamic v) => v is num && v.isFinite && v >= 0 && v <= 100000;

Uint8List originalBytes(Json data) {
  final url = data['data'];
  final mime = data['mime'];
  final prefix = 'data:$mime;base64,';
  if (url is! String || !url.startsWith(prefix) || url.length > 14000000) {
    throw StateError('Original inválido o demasiado grande.');
  }
  final bytes = base64Decode(url.substring(prefix.length));
  if (mime == null ||
      imageMime(bytes) != mime ||
      bytes.length > 10 * 1024 * 1024) {
    throw StateError('El original no coincide con la imagen declarada.');
  }
  return bytes;
}

class BackupReview {
  const BackupReview(this.item, this.remote, this.steps);
  final BackupItem item;
  final Json remote;
  final List<RecoveryStep> steps;

  // Creation, lifecycle changes and multi-operation recoveries remain atomic.
  // Only allow a subset of independent changes on an existing record.
  Json get selectable {
    if (steps.length != 1 || remote['data'] == null) return {};
    final step = steps.single;
    if (step.action == 'event.update') {
      return {...step.changes}..remove('animalId');
    }
    if (step.action != 'animal.update') return {};
    return Map<String, dynamic>.from(step.changes['fields'] as Map);
  }

  List<RecoveryStep> selectedSteps(Set<String>? fields) {
    if (fields == null) return steps;
    final all = selectable;
    if (fields.isEmpty || !fields.every(all.containsKey)) {
      throw StateError('Selecciona los campos que quieres recuperar.');
    }
    final changes = {for (final key in fields) key: all[key]};
    final action = steps.single.action;
    if (action == 'animal.update') {
      // Date of birth, estimated age and its reference date cannot contradict each other.
      const related = {
        'birthDate',
        'estimatedAge',
        'birthEstimated',
        'estimatedAgeDate',
      };
      final ageChanges = related.intersection(all.keys.toSet());
      if (ageChanges.intersection(fields).isNotEmpty &&
          !fields.containsAll(ageChanges)) {
        throw StateError(
          'Recupera juntos los cambios de fecha de nacimiento y edad.',
        );
      }
      return [
        (action: action, changes: <String, dynamic>{'fields': changes}),
      ];
    }
    return [
      (
        action: action,
        changes: <String, dynamic>{
          'animalId': steps.single.changes['animalId'],
          ...changes,
        },
      ),
    ];
  }
}

BackupReview reviewBackup(InventorySnapshot s, BackupItem item, Json remote) {
  checkBackupOwner(s);
  final source = item.data, current = remote['data'] as Json?;
  final plan = <RecoveryStep>[];
  void add(String action, Json changes) =>
      plan.add((action: action, changes: changes));
  void require(
    bool ok, [
    String message = 'Datos incompletos o inválidos en la copia.',
  ]) {
    if (!ok) throw StateError(message);
  }

  final parent = source['animalId'];
  if (['event', 'photo', 'forecast'].contains(item.kind)) {
    require(
      validId(parent) &&
          (current == null ||
              (remote['parentId'] ?? current['animalId']) == parent),
      'La referencia al animal es inválida.',
    );
    require(
      s.animals.any((a) => a.id == parent && a.active),
      'Recupera o reactiva primero la ficha del animal.',
    );
  }
  if (current == null &&
      item.kind != 'config' &&
      !RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        caseSensitive: false,
      ).hasMatch(item.id)) {
    throw StateError(
      'Identificador antiguo incompatible con el alta. Conserva la copia y registra el dato desde su formulario.',
    );
  }
  if (current == null && remote['revision'] != 0) {
    throw StateError(
      'El registro se eliminó anteriormente. No se reemplazará.',
    );
  }
  switch (item.kind) {
    case 'animal':
      final config = AnimalFormConfig(s.config);
      final fields = <String, dynamic>{};
      for (final field in animalFields) {
        final key = field.id;
        if (!source.containsKey(key)) continue;
        final value = source[key];
        if (field.kind == 'age') {
          require(value == null || value is Map || value is num);
        } else if (field.kind == 'boolean') {
          require(value is bool);
        } else {
          require(value == null || value is String && value.length <= 4000);
          if (field.kind == 'date' && value != null && value != '') {
            require(validDay(value));
          }
        }
        if (current == null || !sameConflictValue(current[key], value)) {
          fields[key] = value;
        }
      }
      final tag = (source['tag'] as String? ?? '').trim().toLowerCase();
      require(
        tag.isNotEmpty &&
            !s.animals.any(
              (a) => a.id != item.id && a.value('tag').toLowerCase() == tag,
            ),
        'Falta el arete o pertenece a otra ficha.',
      );
      final active = config.active(
        source['status'] ?? current?['status'] ?? 'Activo',
      );
      final wasActive = config.active(current?['status'] ?? 'Activo');
      if (current == null) {
        add('animal.create', {'fields': fields});
      } else {
        if (active != wasActive) {
          fields.remove('status');
          fields.remove('exitReason');
          fields.remove('exitNotes');
          if (active) add('animal.restore', {'status': source['status']});
        }
        if (fields.isNotEmpty) {
          require(
            active || wasActive,
            'Reactiva la ficha antes de modificarla.',
          );
          add('animal.update', {'fields': fields});
        }
      }
      if (source.containsKey('targetWeightMin') ||
          source.containsKey('targetWeightMax')) {
        final min = source['targetWeightMin'], max = source['targetWeightMax'];
        require(
          min == null && max == null ||
              validKg(min) && validKg(max) && min <= max,
        );
        if (min != current?['targetWeightMin'] ||
            max != current?['targetWeightMax']) {
          add('animal.target.update', {'minimum': min, 'maximum': max});
        }
      }
      if (current != null && wasActive && !active) {
        add('animal.archive', {
          'status': source['status'],
          'exitReason': source['exitReason'] ?? '',
          'exitNotes': source['exitNotes'] ?? '',
        });
      }
    case 'event':
      require(
        source['journeyId'] == null &&
            current?['journeyId'] == null &&
            (current == null || source['type'] == current['type']),
      );
      final draft = EventDraft(
        id: item.id,
        type: source['type'],
        date: source['date'],
        weight: (source['weight'] as num?)?.toDouble(),
        product: source['label'] ?? source['product'] ?? '',
        notes: source['notes'] ?? '',
      );
      draft.validate();
      final changes = <String, dynamic>{
        'date': draft.date,
        if (draft.type == 'weight') 'weight': draft.weight,
        if (source.containsKey('label') || source.containsKey('product'))
          'product': draft.product,
        if (source.containsKey('notes')) 'notes': draft.notes,
      };
      if (current == null) {
        add('event.create', {
          'animalId': parent,
          'type': draft.type,
          ...changes,
        });
      } else {
        changes.removeWhere(
          (key, value) => value == current[key == 'product' ? 'label' : key],
        );
        if (changes.isNotEmpty) {
          add('event.update', {'animalId': parent, ...changes});
        }
      }
    case 'forecast':
      require(validDay(source['baselineDate']));
      final forecast = ForecastDraft(
        baselineWeight: (source['baselineWeight'] as num).toDouble(),
        baselineDate: DateTime.parse(source['baselineDate']),
        gain: (source['gainKgPerDay'] as num).toDouble(),
        days: source['days'],
      );
      require(forecast.valid);
      final fields = forecast.changes(parent);
      if (current == null) {
        add('forecast.create', fields);
      } else {
        require(
          fields.entries.every((e) => current[e.key] == e.value),
          'No se puede reemplazar un pronóstico existente.',
        );
      }
    case 'photo':
      require(source['name'] is String && source['name'].length <= 120);
      if (current == null) {
        originalBytes(source);
        add('photo.create', {
          'animalId': parent,
          'name': source['name'],
          'mime': source['mime'],
          'primary': source['primary'] == true,
        });
      } else if (source['primary'] == true && current['primary'] != true) {
        final previous = AnimalPhoto.fromSnapshot(
          s,
          parent,
        ).where((p) => p.primary).firstOrNull;
        add('photo.primary', {
          'animalId': parent,
          'previousPrimaryId': previous?.id,
        });
      }
      final crop = PhotoCrop(
        x: ((source['cropX'] ?? 50) as num).toDouble(),
        y: ((source['cropY'] ?? 50) as num).toDouble(),
        zoom: ((source['cropZoom'] ?? 1) as num).toDouble(),
      );
      require(crop.valid);
      if (!sameConflictValue(
        crop.changes(parent),
        PhotoCrop.fromJson(current ?? {}).changes(parent),
      )) {
        add('photo.crop', crop.changes(parent));
      }
    case 'journey':
      Json header(Json v) => {
        'date': v['date'],
        'type': v['type'],
        for (final k in ['name', 'product', 'dose', 'notes']) k: v[k] ?? '',
      };
      final fields = header(source), type = source['type'];
      require(
        validDay(source['date']) &&
            [...standardJourneyTypes, 'other'].contains(type) &&
            [
              'completed',
              'incomplete',
              'in_progress',
            ].contains(source['status']),
      );
      require(
        ['name', 'dose', 'product', 'notes'].every(
              (k) =>
                  fields[k] is String &&
                  fields[k].length <= (k == 'notes' ? 2000 : 120),
            ) &&
            (type != 'other' || fields['name'].trim().isNotEmpty),
      );
      require(
        current == null || sameConflictValue(fields, header(current)),
        'Cambió la cabecera de la jornada.',
      );
      final roster = (source['roster'] as List).cast<Json>();
      final old = {
        for (final a in (current?['roster'] as List? ?? []).cast<Json>())
          a['id']: a,
      };
      final ids = roster.map((a) => a['id']).toSet();
      require(
        ids.isNotEmpty && ids.length == roster.length && ids.every(validId),
      );
      final activeAnimals = s.animals
          .where((a) => a.active)
          .map((a) => a.id)
          .toSet();
      require(
        ids.every((id) => old.containsKey(id) || activeAnimals.contains(id)),
        'Recupera primero los animales de la jornada.',
      );
      final extra = ids.where((id) => !old.containsKey(id)).toList();
      final attend = roster.where(
        (a) => a['attended'] == true && old[a['id']]?['attended'] != true,
      );
      require(
        !roster.any(
          (a) =>
              old[a['id']]?['attended'] == true &&
              (a['attended'] != true ||
                  type == 'weight' && a['weight'] != old[a['id']]?['weight']),
        ),
        'Corrige la asistencia desde Jornadas.',
      );
      if (current == null) {
        add('journey.create', {...fields, 'animalIds': extra});
      } else {
        if (current['status'] == 'incomplete' &&
            (source['status'] == 'in_progress' ||
                extra.isNotEmpty ||
                attend.isNotEmpty)) {
          add('journey.resume', {});
        }
        require(
          current['status'] != 'completed' || extra.isEmpty && attend.isEmpty,
          'No se puede modificar una jornada cerrada.',
        );
        if (extra.isNotEmpty) add('journey.add_animals', {'animalIds': extra});
      }
      for (final a in attend) {
        require(type != 'weight' || validKg(a['weight']));
        add('journey.attend', {
          'animalId': a['id'],
          if (type == 'weight') 'weight': a['weight'],
        });
      }
      if (source['status'] != 'in_progress' &&
          (current == null ||
              current['status'] == 'in_progress' ||
              plan.any((e) => e.action == 'journey.resume'))) {
        require(
          source['status'] != 'completed' ||
              roster.every((a) => a['attended'] == true),
        );
        add('journey.finish', {
          'allowIncomplete': source['status'] == 'incomplete',
        });
      }
    case 'config':
      require(
        [1, 2, 3, 4].contains(source['schemaVersion']) &&
            source['fields'] is Map,
      );
      final config = editableAnimalConfiguration(source);
      for (final field in (config['fields'] as Map).values.whereType<Map>()) {
        field['detail'] = field['detailVisibility'] != 'hidden';
      }
      validateAnimalConfiguration(config, s);
      if (!sameConflictValue(config, current)) {
        add('config.update', {'config': config});
      }
    default:
      throw StateError('Registro no compatible.');
  }
  return BackupReview(item, remote, plan);
}
