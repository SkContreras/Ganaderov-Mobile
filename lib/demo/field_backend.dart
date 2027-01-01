import '../features/livestock/domain/local_changes.dart' show pendingForecast;

// Compiled only by the dedicated demo entry point. Requests never leave Dart.
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../core/database/offline_store.dart';
import '../features/settings/domain/animal_configuration.dart';

typedef Row = Map<String, dynamic>;
const demoOwner = '11111111-1111-4111-8111-111111111111';
const demoProject = 'https://demo.invalid';
const _uuid = Uuid();
String _date(int offset) => DateTime.now()
    .add(Duration(days: offset))
    .toIso8601String()
    .split('T')
    .first;
String get _stamp => DateTime.now().toUtc().toIso8601String();
Row _sample() {
  final animals = <String, dynamic>{};
  final config = editableAnimalConfiguration({});
  for (final entry in {
    'breed': ['Brahman', 'Suizo', 'Angus'],
    'lot': ['Norte', 'Sur'],
    'paddock': ['Encinos', 'Arroyo'],
  }.entries) {
    config['lists'][entry.key] = [
      for (final v in entry.value) {'value': v, 'label': v, 'enabled': true},
    ];
  }
  for (var i = 0; i < 9; i++) {
    final id = _uuid.v4();
    final animal = {
      'id': id,
      'internalId': 'ANM-0000${i + 1}',
      'tag': 'R-10${i + 1}',
      'name': [
        'Canela',
        'Lucero',
        'Luna',
        'Trueno',
        'Mora',
        'Bruno',
        'Nube',
        'Pinto',
        'Estrella',
      ][i],
      'sex': i.isEven ? 'Hembra' : 'Macho',
      'breed': ['Brahman', 'Suizo', 'Angus'][i % 3],
      'color': ['Colorado', 'Negro', 'Blanco'][i % 3],
      'status': i == 8 ? 'Vendido' : 'Activo',
      'lot': i < 5 ? 'Norte' : 'Sur',
      'paddock': i < 5 ? 'Encinos' : 'Arroyo',
      'birthDate': _date(-420 - i * 12),
      'entryDate': _date(-120),
      'createdAt': _stamp,
      'createdBy': 'Demo',
      'responsible': 'Andrea',
    };
    animals[id] = {
      'animal': animal,
      'photos': [],
      'forecasts': [],
      'events': [
        for (final days in [28, 14, 0])
          {
            'id': _uuid.v4(),
            'animalId': id,
            'type': 'weight',
            'date': _date(-days),
            'weight': 264 + i * 6 - days * .75,
            'createdAt': _stamp,
          },
        {
          'id': _uuid.v4(),
          'animalId': id,
          'type': 'note',
          'date': _date(-7),
          'notes': 'Control semanal de ejemplo',
          'createdAt': _stamp,
        },
      ],
    };
  }
  final journey = _uuid.v4();
  return {
    'epoch': _uuid.v4(),
    'animals': animals,
    'config': config,
    'revisions': {},
    'receipts': {},
    'journeys': {
      journey: {
        'id': journey,
        'date': _date(0),
        'type': 'weight',
        'status': 'in_progress',
        'updatedAt': _stamp,
        'notes': 'Pesaje de control · Norte',
        'roster': [
          for (final row in animals.values.take(5)) _member(row['animal']),
        ],
      },
    },
    'members': [
      {'user_id': demoOwner, 'display_name': 'Andrea', 'role': 'owner'},
      {'user_id': _uuid.v4(), 'display_name': 'Luis', 'role': 'worker'},
    ],
    'requests': [
      {'id': _uuid.v4(), 'display_name': 'María', 'requested_at': _stamp},
    ],
  };
}

Row _member(Row a) => {
  for (final key in ['id', 'name', 'tag', 'sex', 'color', 'status'])
    key: a[key],
  'attended': false,
};

class FieldBackend {
  FieldBackend(this.store);
  final OfflineStore store;
  late Row state;
  bool offline = false;
  late final SupabaseClient client = SupabaseClient(
    demoProject,
    'sb_publishable_demo',
    httpClient: MockClient(_handle),
    authOptions: const AuthClientOptions(autoRefreshToken: false),
  );
  Future<void> open() async {
    await store.customStatement(
      'CREATE TABLE IF NOT EXISTS demo (name TEXT PRIMARY KEY, payload TEXT NOT NULL)',
    );
    final saved = await _read('ranch');
    state = jsonDecode(saved ?? jsonEncode(_sample())) as Row;
    if (saved == null) await _persist();
    String encode(Object body) =>
        base64Url.encode(utf8.encode(jsonEncode(body))).replaceAll('=', '');
    final token =
        '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({'sub': demoOwner, 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 2592000})}.demo';
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': token,
        'token_type': 'bearer',
        'expires_in': 2592000,
        'refresh_token': 'demo-local',
        'user': {
          'id': demoOwner,
          'aud': 'authenticated',
          'email': 'andrea@example.invalid',
          'created_at': _stamp,
        },
      }),
    );
  }

  Future<String?> _read(String name) async {
    final row = await store
        .customSelect(
          'SELECT payload FROM demo WHERE name=?',
          variables: [Variable.withString(name)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return store.cipher!.openAsync(row.read<String>('payload'), 'demo:$name');
  }

  Future<void> _save(String name, String value) async => store.customStatement(
    'INSERT OR REPLACE INTO demo(name,payload) VALUES(?,?)',
    [name, await store.cipher!.sealAsync(value, 'demo:$name')],
  );
  Future<void> _persist() => _save('ranch', jsonEncode(state));
  Row get animals => state['animals'] as Row;
  Row get journeys => state['journeys'] as Row;
  Row entity(String kind, String id) {
    dynamic data;
    String? parent;
    if (kind == 'config') {
      data = state['config'];
    } else if (kind == 'journey') {
      data = journeys[id];
    } else if (kind == 'animal') {
      data = animals[id]?['animal'];
    } else {
      for (final e in animals.entries) {
        final found = (e.value['${kind}s'] as List)
            .where((v) => v['id'] == id)
            .firstOrNull;
        if (found != null) {
          parent = e.key;
          data = found;
          break;
        }
      }
    }
    return {
      'kind': kind,
      'id': id,
      'data': data,
      'parentId': parent,
      'revision': state['revisions']['$kind:$id'] ?? (data == null ? 0 : 1),
    };
  }

  Row _pull(Row args) {
    if (args['p_epoch'] != null && args['p_epoch'] != state['epoch']) {
      return {'status': 'reset_required'};
    }
    final rows = <Row>[];
    void add(String kind, String id, Row fields) {
      rows.add({
        'kind': kind,
        'entity_id': id,
        'revision': rows.length + 1,
        'deleted': false,
        'record': {'owner_id': demoOwner, ...fields},
      });
    }

    add('config', demoOwner, {
      'config': state['config'],
      'revision': entity('config', demoOwner)['revision'],
    });
    for (final e in animals.entries) {
      add('animal', e.key, {
        'animal_id': e.key,
        'deleted_at': null,
        'payload': e.value,
      });
    }
    for (final e in journeys.entries) {
      add('journey', e.key, {
        'journey_id': e.key,
        'updated_at': e.value['updatedAt'],
        'payload': e.value,
      });
    }
    final after = args['p_after'] as int;
    final changes = rows.skip(after).take(args['p_limit'] as int).toList();
    return {
      'protocolVersion': 1,
      'status': 'ok',
      'epoch': state['epoch'],
      'head': rows.length,
      'changes': changes,
      'nextCursor': after + changes.length,
      'hasMore': after + changes.length < rows.length,
    };
  }

  Row _apply(Row op) {
    final action = op['action'] as String,
        id = op['entityId'] as String,
        operation = op['operationId'] as String;
    final old = state['receipts'][operation];
    if (old != null) return {...old as Row, 'status': 'duplicate'};
    final kind = action.split('.').first,
        c = op['changes'] as Row,
        prior = entity(kind, id);
    final revision = prior['revision'] as int;
    final receipt = <String, dynamic>{
      'protocolVersion': 1,
      'operationId': operation,
      'serverReceivedAt': _stamp,
    };
    if (op['ownerId'] != demoOwner ||
        (action.endsWith('.create')
            ? revision != 0
            : op['baseRevision'] != revision)) {
      return {...receipt, 'status': 'conflict', 'code': 'REVISION_CONFLICT'};
    }
    final stamp = _stamp;
    final parent = c['animalId'];
    final item = prior['data'] as Row?;
    switch (action) {
      case 'animal.create':
        animals[id] = {
          'animal': {
            'id': id,
            'status': 'Activo',
            ...c['fields'] as Row,
            'internalId':
                'ANM-${(animals.length + 1).toString().padLeft(5, '0')}',
            'createdAt': stamp,
            'createdBy': 'Andrea',
          },
          'events': [],
          'photos': [],
          'forecasts': [],
        };
      case 'animal.update':
        item!.addAll(c['fields'] as Row);
      case 'animal.archive':
      case 'animal.restore':
        item!.addAll(c);
        if (action == 'animal.restore') {
          item.remove('exitReason');
          item.remove('exitNotes');
        }
      case 'animal.target.update':
        if (c['minimum'] == null) {
          item!.remove('targetWeightMin');
          item.remove('targetWeightMax');
        } else {
          item!['targetWeightMin'] = c['minimum'];
          item['targetWeightMax'] = c['maximum'];
        }
      case 'config.update':
        state['config'] = c['config'];
      case 'event.create':
        animals[parent]['events'].add({
          'id': id,
          ...c,
          'createdAt': stamp,
          'performedBy': {'label': 'Andrea'},
          if (c['product'] != null) 'label': c['product'],
        });
      case 'event.update':
        for (final key in ['weight', 'date', 'notes', 'product']) {
          if (c.containsKey(key)) {
            item![key == 'product' ? 'label' : key] = c[key];
          }
        }
      case 'event.delete':
      case 'forecast.delete':
      case 'photo.delete':
        final list = animals[parent]['${kind}s'] as List;
        list.removeWhere((e) => e['id'] == id);
        if (kind == 'photo' && list.isNotEmpty && item?['primary'] == true) {
          list.first['primary'] = true;
        }
      case 'forecast.create':
        animals[parent]['forecasts'].add(pendingForecast(id, c, stamp));
      case 'photo.create':
        final list = animals[parent]['photos'] as List;
        if (c['primary'] == true) {
          for (final p in list) {
            p['primary'] = false;
          }
        }
        list.add({
          'id': id,
          ...c,
          'storagePath': '$demoOwner/$parent/$id',
          'createdAt': stamp,
          'cropX': 50,
          'cropY': 50,
          'cropZoom': 1,
        });
      case 'photo.crop':
        item!.addAll(c);
      case 'photo.primary':
        for (final p in animals[parent]['photos'] as List) {
          p['primary'] = p['id'] == id;
        }
      case 'journey.create':
        journeys[id] = {
          'id': id,
          ...c,
          'status': 'in_progress',
          'roster': [
            for (final aid in c['animalIds']) _member(animals[aid]['animal']),
          ],
        };
      case 'journey.add_animals':
        for (final aid in c['animalIds']) {
          item!['roster'].add(_member(animals[aid]['animal']));
        }
      case 'journey.attend':
        final target = (item!['roster'] as List).singleWhere(
          (a) => a['id'] == parent,
        );
        target['attended'] = true;
        target['attendedAt'] = stamp;
        if (c['weight'] != null) target['weight'] = c['weight'];
      case 'journey.resume':
        item!['status'] = 'in_progress';
      case 'journey.finish':
        final roster = item!['roster'] as List;
        item['status'] = roster.every((r) => r['attended'] == true)
            ? 'completed'
            : 'incomplete';
        for (final r in roster.where((r) => r['attended'] == true)) {
          final events = animals[r['id']]['events'] as List;
          events.removeWhere((e) => e['journeyId'] == id);
          events.add({
            'id': '$id-${r['id']}',
            'animalId': r['id'],
            'journeyId': id,
            'type': item['type'],
            'date': item['date'],
            'weight': r['weight'],
            'label': item['product'],
            'notes': item['notes'],
            'createdAt': stamp,
          });
        }
      default:
        return {...receipt, 'status': 'rejected', 'code': 'UNSUPPORTED_ACTION'};
    }
    if (action == 'journey.finish') {
      for (final a in (item!['roster'] as List).where(
        (e) => e['attended'] == true,
      )) {
        _evaluate(a['id'] as String, stamp);
      }
    }
    if (kind == 'event' || kind == 'forecast') {
      _evaluate(parent as String, stamp);
    }
    if (kind == 'journey') journeys[id]['updatedAt'] = stamp;
    if (kind == 'animal') animals[id]['animal']['updatedAt'] = stamp;
    state['epoch'] = _uuid.v4();
    state['revisions']['$kind:$id'] = revision + 1;
    return state['receipts'][operation] = {
      ...receipt,
      'status': 'applied',
      'code': 'OK',
      'revision': revision + 1,
    };
  }

  // Same first eligible weigh-in rule as backend/forecast_operations_v1.sql.
  void _evaluate(String id, String now) {
    final payload = animals[id] as Row;
    for (final f in (payload['forecasts'] as List).whereType<Map>()) {
      if (f['status'] != 'pending' || f['animalId'] != id) continue;
      final candidates =
          (payload['events'] as List)
              .whereType<Map>()
              .where(
                (e) =>
                    e['type'] == 'weight' &&
                    e['animalId'] == id &&
                    e['weight'] is num &&
                    (e['date'] as String).compareTo(f['targetDate']) >= 0 &&
                    !DateTime.parse(e['createdAt'])
                        .isBefore(DateTime.parse(f['createdAt'])),
              )
              .toList()
            ..sort((l, r) {
              for (final key in ['date', 'createdAt', 'id']) {
                final cmp = l[key].toString().compareTo(r[key].toString());
                if (cmp != 0) return cmp;
              }
              return 0;
            });
      if (candidates.isEmpty) continue;
      final e = candidates.first, predicted = f['predictedWeight'] as num;
      final error = (e['weight'] as num) - predicted;
      f.addAll(<String, dynamic>{
        'status': 'evaluated',
        'actualDate': e['date'],
        'actualWeight': e['weight'],
        'actualEventId': e['id'],
        'errorKg': error,
        'absoluteErrorKg': error.abs(),
        'absoluteErrorPercent': predicted == 0
            ? null
            : error.abs() / predicted * 100,
        'evaluatedAt': now,
      });
      final key = 'forecast:${f['id']}';
      state['revisions'][key] = (state['revisions'][key] ?? 1) + 1;
    }
  }

  Future<http.Response> _handle(http.Request request) async {
    http.Response result(Object data) => http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      request: request,
      headers: {'content-type': 'application/json'},
    );
    if (request.url.host != 'demo.invalid') {
      throw StateError('Origen no permitido en la demo.');
    }
    if (offline) {
      throw http.ClientException('Sin conexión simulada', request.url);
    }
    final path = request.url.path;
    if (path.contains('/storage/v1/object/')) {
      final id = request.url.pathSegments.last;
      if (request.method == 'GET') {
        final bytes = await _read('photo:$id');
        if (bytes == null) return http.Response('missing', 404);
        return http.Response.bytes(base64Decode(bytes), 200, request: request);
      }
      final entry = (await store.universalPending(
        demoOwner,
        demoOwner,
      )).singleWhere((e) => (e['operation'] as Map)['entityId'] == id);
      final data = await store.universalAttachment(
        demoOwner,
        demoOwner,
        entry['id'] as String,
      );
      await _save('photo:$id', data!);
      return result({'Key': path});
    }
    if (path.endsWith('/animal_sync_records')) return result([]);
    final args = request.bodyBytes.isEmpty
        ? <String, dynamic>{}
        : (jsonDecode(utf8.decode(request.bodyBytes)) as Row? ?? {});
    switch (request.url.pathSegments.last) {
      case 'get_my_ranch_context':
        return result({
          'status': 'active',
          'owner_id': demoOwner,
          'display_name': 'Andrea',
          'role': 'owner',
          'ranch_name': 'El Encino · Ejemplo',
          'join_code': 'DEMO1234',
          'members': state['members'],
          'requests': state['requests'],
        });
      case 'sync_pull_changes':
        return result(_pull(args));
      case 'sync_read_entities':
        return result([
          for (final e in args['p_entities']) entity(e['kind'], e['id']),
        ]);
      case 'sync_read_entity':
        return result(entity(args['p_kind'], args['p_id']));
      case 'review_ranch_access_request':
        final requests = state['requests'] as List;
        final target = requests.singleWhere(
          (e) => e['id'] == args['p_request_id'],
        );
        if (args['p_approve'] == true) {
          state['members'].add({
            'user_id': target['id'],
            'role': 'worker',
            'display_name': target['display_name'],
          });
        }
        requests.remove(target);
        await _persist();
        return result({});
      case 'revoke_ranch_worker':
        (state['members'] as List).removeWhere(
          (e) => e['role'] == 'worker' && e['user_id'] == args['p_user_id'],
        );
        await _persist();
        return result({});
      case 'sync_apply_operation':
        final before = jsonEncode(state);
        try {
          final receipt = _apply(args['p_operation'] as Row);
          await _persist();
          return result(receipt);
        } catch (_) {
          state = jsonDecode(before) as Row;
          rethrow;
        }
      default:
        throw StateError('Ruta no disponible en la demo: $path');
    }
  }
}
