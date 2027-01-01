import 'dart:convert';

import '../../journeys/domain/journey.dart';
import 'inventory.dart';

String pendingLabel(String? state) => switch (state) {
  'waiting' => 'Guardado. Espera una operación anterior',
  'blocked' => 'Dependencia bloqueada. Revisa Sincronización',
  'conflict' => 'Conflicto. Revisa Sincronización',
  'rejected' => 'Rechazado. Revisa Sincronización',
  'confirmed' => 'Confirmado. Actualizando datos',
  'pending' => 'Guardado en el dispositivo · Pendiente de envío',
  _ => '',
};

bool projectsLocally(String state) =>
    ['waiting', 'pending', 'confirmed'].contains(state);

/// Projects only the inputs and linear estimate. The server owns evaluation.
Map<String, dynamic> pendingForecast(String id, Map input, String createdAt) {
  final base = DateTime.parse("${input['baselineDate']}T00:00:00Z");
  final days = input['days'] as int;
  return {
    'id': id,
    ...Map<String, dynamic>.from(input),
    'createdAt': createdAt,
    'status': 'pending',
    'method': 'linear-gmd',
    'source': 'manual-gmd',
    'sourceWeightEventIds': <String>[],
    'targetDate': base
        .add(Duration(days: days))
        .toIso8601String()
        .substring(0, 10),
    'predictedWeight':
        (input['baselineWeight'] as num) +
        (input['gainKgPerDay'] as num) * days,
  };
}

InventorySnapshot projectInventoryChanges(
  InventorySnapshot snapshot,
  List<Map<String, dynamic>> changes, {
  required bool offlineWritesEnabled,
}) {
  final records = (jsonDecode(jsonEncode(snapshot.records)) as List)
      .cast<Map<String, dynamic>>();
  final byId = {
    for (final row in records)
      if (row['deleted_at'] == null) row['animal_id']: row,
  };
  var config = Map<String, dynamic>.from(snapshot.config);
  final states = <String, String>{};
  for (final entry in changes) {
    final op = entry['operation'] as Map,
        action = op['action'] as String,
        id = op['entityId'] as String,
        c = op['changes'] as Map,
        state = entry['state'] as String;
    if (op['ownerId'] != snapshot.ownerId) continue;
    final key = '${action.split('.').first}:$id';
    if (!['blocked', 'conflict', 'rejected'].contains(states[key])) {
      states[key] = state;
    }
    if (action.startsWith('event.') && c['animalId'] is String) {
      final history = 'history:${c['animalId']}';
      if (!['blocked', 'conflict', 'rejected'].contains(states[history])) {
        states[history] = state;
      }
    }
    if (!projectsLocally(state)) continue;
    if (action == 'config.update') {
      config = Map<String, dynamic>.from(c['config'] as Map);
      continue;
    }
    final animalId = action.startsWith('animal.') ? id : c['animalId'];
    var row = byId[animalId];
    if (action == 'animal.create' && row == null) {
      row = {
        'animal_id': id,
        'deleted_at': null,
        'payload': {
          'animal': {
            'id': id,
            'status': 'Activo',
            ...(c['fields'] as Map),
            'createdAt': op['capturedAt'],
            'internalId': 'Por asignar',
          },
          'events': [],
          'photos': [],
          'forecasts': [],
        },
      };
      records.add(row);
      byId[id] = row;
    } else if (row != null) {
      final payload = row['payload'] as Map;
      if (action.startsWith('animal.')) {
        final animal = payload['animal'] as Map;
        if (action == 'animal.update') animal.addAll(c['fields'] as Map);
        if (action == 'animal.target.update') {
          if (c['minimum'] == null) {
            animal.remove('targetWeightMin');
            animal.remove('targetWeightMax');
          } else {
            animal['targetWeightMin'] = c['minimum'];
            animal['targetWeightMax'] = c['maximum'];
          }
        }
        if (action == 'animal.archive' || action == 'animal.restore') {
          animal.addAll(c);
          if (action == 'animal.restore') {
            animal.remove('exitReason');
            animal.remove('exitNotes');
          }
        }
      } else if (action.startsWith('forecast.')) {
        final entries = (payload['forecasts'] ??= <dynamic>[]) as List;
        if (action == 'forecast.delete') {
          entries.removeWhere((f) => f is Map && f['id'] == id);
        } else if (action == 'forecast.create' &&
            !entries.whereType<Map>().any((f) => f['id'] == id)) {
          entries.add(pendingForecast(id, c, op['capturedAt'] as String));
        }
      } else if (action.startsWith('event.')) {
        final events = (payload['events'] ??= <dynamic>[]) as List;
        final event = events
            .whereType<Map>()
            .where((e) => e['id'] == id)
            .firstOrNull;
        if (action == 'event.create' && event == null) {
          events.add({
            'id': id,
            'animalId': animalId,
            'type': c['type'],
            'date': c['date'],
            'createdAt': op['capturedAt'],
            if (c.containsKey('weight')) 'weight': c['weight'],
            if (c.containsKey('product')) 'label': c['product'],
            if (c.containsKey('notes')) 'notes': c['notes'],
          });
        }
        if (action == 'event.update' && event != null) {
          for (final field in ['date', 'weight', 'notes']) {
            if (c.containsKey(field)) event[field] = c[field];
          }
          if (c.containsKey('product')) event['label'] = c['product'];
        }
        if (action == 'event.delete') {
          events.removeWhere((e) => e is Map && e['id'] == id);
        }
      }
    }
  }
  final statuses = config['lists'] is Map
      ? (config['lists'] as Map)['status']
      : null;
  final options = Map<String, bool>.from(snapshot.statusOptions),
      labels = Map<String, String>.from(snapshot.statusLabels);
  if (statuses is List) {
    for (final status in statuses.whereType<Map>()) {
      if (status['value'] is String) {
        options[status['value'] as String] = status['active'] != false;
        labels[status['value'] as String] =
            status['label']?.toString() ?? status['value'] as String;
      }
    }
  }
  return InventorySnapshot(
    status: snapshot.status,
    ranchName: snapshot.ranchName,
    role: snapshot.role,
    records: records,
    statusOptions: options,
    statusLabels: labels,
    config: config,
    ownerId: snapshot.ownerId,
    userId: snapshot.userId,
    configRevision: snapshot.configRevision,
    offline: snapshot.offline,
    cachedAt: snapshot.cachedAt,
    photoSyncStates: snapshot.photoSyncStates,
    operationStates: states,
    offlineWritesEnabled: offlineWritesEnabled,
  );
}

List<Journey> projectJourneyChanges(
  List<Journey> confirmed,
  InventorySnapshot snapshot,
  List<Map<String, dynamic>> changes,
) {
  late final byId = {for (final a in snapshot.animals) a.id: a};
  final history = {for (final j in confirmed) j.id: j};
  final rows = {
    for (final j in confirmed)
      j.id: Map<String, dynamic>.from(jsonDecode(jsonEncode(j.payload)) as Map),
  };
  final states = <String, String>{};
  for (final entry in changes) {
    final op = entry['operation'] as Map,
        action = op['action'] as String,
        id = op['entityId'] as String,
        c = op['changes'] as Map,
        state = entry['state'] as String;
    if (op['ownerId'] != snapshot.ownerId || !action.startsWith('journey.')) {
      continue;
    }
    if (!['blocked', 'conflict', 'rejected'].contains(states[id])) {
      states[id] = state;
    }
    if (!projectsLocally(state)) continue;
    List<Map<String, dynamic>> roster(List ids) => [
      for (final id in ids)
        Journey.rosterEntry(
          byId[id] ??
              InventoryAnimal(
                id: id as String,
                fields: const {},
                active: true,
                statusLabel: '',
                events: const [],
              ),
        ),
    ];
    if (action == 'journey.create') {
      rows.putIfAbsent(
        id,
        () => {
          'id': id,
          ...c,
          'roster': roster(c['animalIds'] as List),
          'status': 'in_progress',
          'createdAt': op['capturedAt'],
          'updatedAt': op['capturedAt'],
          'completedAt': null,
        },
      );
    }
    final row = rows[id];
    if (row == null) continue;
    final animals = row['roster'] as List;
    if (action == 'journey.add_animals') {
      final present = animals.map((a) => (a as Map)['id']).toSet();
      for (final animal in roster(c['animalIds'] as List)) {
        if (present.add(animal['id'])) {
          animals.add(animal);
        }
      }
    }
    if (action == 'journey.attend') {
      final animal = animals
          .whereType<Map>()
          .where((a) => a['id'] == c['animalId'])
          .firstOrNull;
      if (animal != null) {
        animal['attended'] = true;
        if (c.containsKey('weight')) animal['weight'] = c['weight'];
      }
    }
    if (action == 'journey.finish') {
      row['status'] = animals.every((a) => (a as Map)['attended'] == true)
          ? 'completed'
          : 'incomplete';
    }
    if (action == 'journey.resume') row['status'] = 'in_progress';
  }
  final result = [
    for (final row in rows.entries)
      Journey(
        row.key,
        history[row.key]?.version ?? '',
        row.value,
        revision: history[row.key]?.revision,
        syncState: states[row.key],
      ),
  ];
  result.sort((a, b) => b.date.compareTo(a.date));
  return result;
}
