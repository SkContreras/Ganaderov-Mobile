import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/core/database/local_cipher.dart';
import 'package:ganaderov/core/database/offline_store.dart';
import 'package:ganaderov/core/sync/universal_sync.dart';
import 'package:ganaderov/features/livestock/data/supabase_inventory_repository.dart';
import 'package:ganaderov/features/livestock/domain/event_draft.dart';
import 'package:ganaderov/features/settings/domain/animal_configuration.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'completion_test_fixtures.dart';

import 'package:ganaderov/features/livestock/domain/animal_photos.dart';

void main() {
  Directory? temporary;
  late OfflineStore db;
  late SupabaseClient client;
  late SupabaseInventoryRepository repository;
  late List<http.Request> network;
  late Future<http.Response> Function(http.Request) response;
  setUp(() async {
    db = OfflineStore(NativeDatabase.memory(), LocalCipher(Uint8List(32)));
    network = [];
    response = (_) async =>
        throw http.ClientException('Offline test must not request HTTP');
    client = SupabaseClient(
      completionProject,
      'sb_publishable_fixture',
      httpClient: MockClient((request) async {
        network.add(request);
        final result = await response(request);
        return http.Response.bytes(
          result.bodyBytes,
          result.statusCode,
          headers: result.headers,
          request: request,
        );
      }),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    await completionSession(client);
    repository = SupabaseInventoryRepository(
      client,
      store: db,
      universalEnabled: true,
      project: completionProject,
    );
    await seedCompletion(db);
  });
  tearDown(() async {
    await client.dispose();
    await db.close();
    await temporary?.delete(recursive: true);
    temporary = null;
  });

  test(
    'idle polling preserves open screens, new revisions trigger a refresh',
    () async {
      var refreshes = 0, head = 7;
      await db.commitMirror(
        completionUser,
        completionOwner,
        completionProject,
        null,
        {
          'ownerId': completionOwner,
          'cursor': 7,
          'epoch': 'first',
          'records': [],
        },
      );
      repository = SupabaseInventoryRepository(
        client,
        store: db,
        universalEnabled: true,
        incrementalEnabled: true,
        project: completionProject,
        onSynced: () => refreshes++,
      );
      response = (request) async {
        final membership = request.url.path.endsWith('/get_my_ranch_context');
        if (!membership) {
          expect(request.url.path, endsWith('/sync_pull_changes'));
        }
        return http.Response(
          jsonEncode(
            membership
                ? {
                    'status': 'active',
                    'role': 'owner',
                    'owner_id': completionOwner,
                  }
                : {'epoch': 'first', 'status': 'ok', 'head': head},
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      };
      await repository.syncEvents();
      expect(refreshes, 1);
      await repository.syncEvents();
      expect(refreshes, 1);
      head++;
      await repository.syncEvents();
      expect(refreshes, 2);
      expect(
        (await db.readMirror(
          completionUser,
          completionOwner,
          completionProject,
        ))!['cursor'],
        7,
      );
    },
  );

  test(
    'parallel screens share a request and the next refresh rechecks membership',
    () async {
      response = (_) async => http.Response(
        '{"status":"unassigned"}',
        200,
        headers: {'content-type': 'application/json'},
      );
      final results = await Future.wait([
        repository.load(),
        repository.load(),
        repository.load(),
      ]);
      expect(results.map((s) => s.status), everyElement('unassigned'));
      expect(network, hasLength(1));
      await repository.load();
      expect(network, hasLength(2));
    },
  );

  test('multi-photo capture rolls back invalid batches, survives refresh and preserves the first primary offline', () async {
    final s = completionSnapshot(offline: true);
    final bytes = Uint8List.fromList([255, 216, 255, 10]);
    final first = (
      id: '99999999-9999-4999-8999-999999999999',
      name: 'uno.jpg',
      bytes: bytes,
    );
    final second = (
      id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      name: 'dos.jpg',
      bytes: bytes,
    );
    await expectLater(
      repository.addPhotos(s, 'a', [
        first,
        (id: second.id, name: second.name, bytes: Uint8List(1)),
      ]),
      throwsStateError,
    );
    expect(await db.universalPending(completionUser, completionOwner), isEmpty);
    await repository.addPhotos(s, 'a', [first, second]);
    final result = await repository.refreshLocalInventory(s);
    final photos = AnimalPhoto.fromSnapshot(result, 'a');
    expect(photos, hasLength(2));
    expect(photos.singleWhere((p) => p.primary).id, first.id);
    for (final p in photos) {
      expect(await repository.readPhoto(result, 'a', p), bytes);
    }
    await expectLater(repository.addPhotos(s, 'a', [first]), throwsStateError);
    expect(network, isEmpty);
  });

  test(
    'registration keeps offline photos and waits for durable parent receipts',
    () async {
      final snapshot = completionSnapshot(offline: true);
      final bytes = Uint8List.fromList([255, 216, 255, 10]);
      final photos = [
        for (final id in [
          '99999999-9999-4999-8999-999999999999',
          'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        ])
          (id: id, name: 'rancho.jpg', bytes: bytes),
      ];
      await repository.registerAnimal(
        snapshot,
        newAnimal,
        '88888888-8888-4888-8888-888888888888',
        {'tag': '002', 'sex': 'Macho'},
        [
          const EventDraft(
            id: newEvent,
            type: 'weight',
            date: '2026-01-01',
            weight: 234.5,
          ),
        ],
        photos,
      );
      final projected = await repository.refreshLocalInventory(snapshot);
      expect(
        projected.animals
            .singleWhere((a) => a.id == newAnimal)
            .latestWeight!
            .weight,
        234.5,
      );
      final local = AnimalPhoto.fromSnapshot(projected, newAnimal);
      expect(local, hasLength(2));
      expect(local.first.primary, isTrue);
      expect(
        await repository.readPhoto(projected, newAnimal, local.first),
        bytes,
      );
      expect(
        await db.universalPending(completionUser, completionOwner),
        hasLength(1),
      );
      expect(network, isEmpty);
      final actions = <String>[];
      response = (request) async {
        if (request.url.path.contains('/storage/')) {
          expect(request.bodyBytes, containsAllInOrder(bytes));
          return http.Response(
            '{"Key":"image"}',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        final operation = jsonDecode(request.body)['p_operation'] as Map;
        actions.add(operation['action'] as String);
        return http.Response(
          jsonEncode({
            'protocolVersion': 1,
            'operationId': operation['operationId'],
            'status': 'applied',
            'revision': 1,
            'serverReceivedAt': DateTime.now().toUtc().toIso8601String(),
            'code': 'OK',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      };
      await UniversalSync(
        client,
        db,
        completionProject,
      ).flush(completionUser, completionOwner, 'fixture', manual: true);
      expect(actions, [
        'animal.create',
        'event.create',
        'photo.create',
        'photo.create',
      ]);
      expect(
        await db.universalPending(completionUser, completionOwner),
        isEmpty,
      );
    },
  );

  test('new animal, event, journey attendance, finish and resume persist offline then seal from receipts', () async {
    final directory = await Directory.systemTemp.createTemp('ganaderov-chain-');
    temporary = directory;
    await db.close();
    final file = File('${directory.path}/chain.sqlite'),
        cipher = LocalCipher(Uint8List(32));
    db = OfflineStore(NativeDatabase(file), cipher);
    await seedCompletion(db);
    repository = SupabaseInventoryRepository(
      client,
      store: db,
      universalEnabled: true,
      project: completionProject,
    );
    var snapshot = completionSnapshot(offline: true);
    await repository.saveAnimal(
      snapshot,
      null,
      {'tag': '002', 'sex': 'Macho', 'name': 'Nuevo'},
      createId: newAnimal,
      operationId: '88888888-8888-4888-8888-888888888888',
    );
    snapshot = await repository.refreshLocalInventory(snapshot);
    expect(
      snapshot.animals
          .singleWhere((a) => a.id == newAnimal)
          .value('internalId'),
      'Por asignar',
    );
    await repository.addEvent(
      snapshot,
      newAnimal,
      const EventDraft(
        id: newEvent,
        type: 'weight',
        date: '2026-01-01',
        weight: 220,
      ),
    );
    await repository.createJourney(
      snapshot,
      newJourney,
      'weight',
      '2026-01-01',
      '',
      '',
      '',
      {newAnimal, 'a'},
    );
    var journey = (await repository.refreshLocalJourneys(snapshot)).single;
    await repository.attendJourney(snapshot, journey, newAnimal, 221);
    journey = (await repository.refreshLocalJourneys(snapshot)).single;
    expect(journey.attended, 1);
    await repository.finishJourney(snapshot, journey);
    journey = (await repository.refreshLocalJourneys(snapshot)).single;
    expect(journey.status, 'incomplete');
    await repository.resumeJourney(snapshot, journey);
    expect(network, isEmpty);
    final captured = await db.localUniversalChanges(
      completionUser,
      completionOwner,
      completionProject,
    );
    expect(captured, hasLength(6));
    expect(
      await db.universalPending(completionUser, completionOwner),
      hasLength(1),
    );
    expect(
      (await db.read(completionUser, project: completionProject))!.animals,
      hasLength(1),
    );
    await db.close();
    db = OfflineStore(NativeDatabase(file), cipher);
    repository = SupabaseInventoryRepository(
      client,
      store: db,
      universalEnabled: true,
      project: completionProject,
    );
    snapshot = await repository.refreshLocalInventory(snapshot);
    expect(snapshot.animals, hasLength(2));
    expect(
      (await repository.refreshLocalJourneys(snapshot)).single.status,
      'in_progress',
    );
    final delivered = <Map<String, dynamic>>[], revisions = <String, int>{};
    response = (request) async {
      expect(request.url.path, '/rest/v1/rpc/sync_apply_operation');
      final operation = Map<String, dynamic>.from(
        (jsonDecode(request.body) as Map)['p_operation'] as Map,
      );
      final id = operation['entityId'] as String,
          key = '${(operation['action'] as String).split('.').first}:$id';
      if (!(operation['action'] as String).endsWith('.create')) {
        expect(operation['baseRevision'], revisions[key]);
      }
      revisions[key] = (revisions[key] ?? 16) + 1;
      delivered.add(operation);
      return http.Response(
        jsonEncode({
          'protocolVersion': 1,
          'operationId': operation['operationId'],
          'status': 'applied',
          'revision': revisions[key],
          'serverReceivedAt': DateTime.now().toUtc().toIso8601String(),
          'code': 'OK',
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    };
    await UniversalSync(
      client,
      db,
      completionProject,
    ).flush(completionUser, completionOwner, 'fixture', manual: true);
    expect(delivered.map((op) => op['action']), [
      'animal.create',
      'event.create',
      'journey.create',
      'journey.attend',
      'journey.finish',
      'journey.resume',
    ]);
    expect(delivered[3]['baseRevision'], 17);
    expect(delivered[4]['baseRevision'], 18);
    expect(delivered[5]['baseRevision'], 19);
    expect(
      (await db.localUniversalChanges(
        completionUser,
        completionOwner,
        completionProject,
      )).every((r) => r['state'] == 'confirmed'),
      isTrue,
    );
    expect(await db.universalPending(completionUser, completionOwner), isEmpty);
  });

  test('editing a ficha together with archive and restore queues both steps in RPC order', () async {
    var snapshot = completionSnapshot(offline: true);
    final first = '6131a48f-a1a4-45cc-8703-c6561faf3332';
    final fields = {
      'status': 'Vendido',
      'name': 'Sol mayor',
      'exitReason': 'Venta',
    };
    await repository.saveAnimal(snapshot, 'a', fields, operationId: first);
    await repository.saveAnimal(snapshot, 'a', fields, operationId: first);
    snapshot = await repository.refreshLocalInventory(snapshot);
    expect(snapshot.animals.single.value('name'), 'Sol mayor');
    expect(snapshot.animals.single.active, isFalse);
    await repository.saveAnimal(snapshot, 'a', {
      'status': 'Activo',
      'color': 'Negro',
    });
    snapshot = await repository.refreshLocalInventory(snapshot);
    expect(snapshot.animals.single.active, isTrue);
    expect(snapshot.animals.single.value('color'), 'Negro');
    final entries = await db.localUniversalChanges(
      completionUser,
      completionOwner,
      completionProject,
    );
    expect(entries.map((e) => (e['operation'] as Map)['action']), [
      'animal.update',
      'animal.archive',
      'animal.restore',
      'animal.update',
    ]);
    for (var i = 1; i < entries.length; i++) {
      expect(entries[i]['revisionFrom'], entries[i - 1]['id']);
    }
    expect(network, isEmpty);
  });

  test('offline edit, archive and restore preserve confirmed cache and chain exact revisions', () async {
    var snapshot = completionSnapshot(offline: true);
    await repository.saveAnimal(snapshot, 'a', {'name': 'Corregida'});
    snapshot = await repository.refreshLocalInventory(snapshot);
    await repository.setAnimalStatus(snapshot, 'a', 'Vendido');
    snapshot = await repository.refreshLocalInventory(snapshot);
    expect(snapshot.animals.single.active, isFalse);
    await repository.setAnimalStatus(snapshot, 'a', 'Activo');
    snapshot = await repository.refreshLocalInventory(snapshot);
    expect(snapshot.animals.single.active, isTrue);
    expect(snapshot.animals.single.value('name'), 'Corregida');
    expect(
      (await db.read(
        completionUser,
        project: completionProject,
      ))!.animals.single.value('name'),
      'Primera',
    );
    final entries = await db.localUniversalChanges(
      completionUser,
      completionOwner,
      completionProject,
    );
    expect(entries.map((e) => (e['operation'] as Map)['action']), [
      'animal.update',
      'animal.archive',
      'animal.restore',
    ]);
    expect((entries.first['operation'] as Map)['baseRevision'], 7);
    expect(entries.skip(1).every((e) => e['state'] == 'waiting'), isTrue);
    expect(network, isEmpty);
  });

  test(
    'concurrent edits cannot both seal against the same cached revision',
    () async {
      final snapshot = completionSnapshot(offline: true);
      final outcomes = await Future.wait([
        for (final name in ['Primera edición', 'Segunda edición'])
          repository
              .saveAnimal(snapshot, 'a', {'name': name})
              .then<Object?>((_) => null, onError: (Object error) => error),
      ]);
      expect(outcomes.where((result) => result == null), hasLength(1));
      expect(outcomes.whereType<StateError>(), hasLength(1));
      final entries = await db.localUniversalChanges(
        completionUser,
        completionOwner,
        completionProject,
      );
      expect(entries, hasLength(1));
      expect((entries.single['operation'] as Map)['baseRevision'], 7);
      expect(network, isEmpty);
    },
  );

  test('historical corrections require reason, fixed type, correct parent, role and real cached revision', () async {
    final snapshot = completionSnapshot(offline: true),
        event = completionSnapshot().animals.single.events.single;
    await expectLater(
      repository.updateHistoricalEvent(snapshot, 'a', event, {
        'weight': 120,
      }, ''),
      throwsStateError,
    );
    await expectLater(
      repository.updateHistoricalEvent(snapshot, 'a', event, {
        'type': 'note',
      }, 'Corrección'),
      throwsStateError,
    );
    await expectLater(
      repository.updateHistoricalEvent(
        completionSnapshot(offline: true, role: 'worker'),
        'a',
        event,
        {'weight': 120},
        'Corrección',
      ),
      throwsStateError,
    );
    await repository.updateHistoricalEvent(snapshot, 'a', event, {
      'weight': 120,
      'notes': 'Corregido',
    }, 'Báscula revisada');
    final op =
        (await db.universalPending(
              completionUser,
              completionOwner,
            )).single['operation']
            as Map;
    expect(op['baseRevision'], 9);
    expect((op['changes'] as Map)['reason'], 'Báscula revisada');
    final preview = await repository.refreshLocalInventory(snapshot);
    expect(preview.animals.single.events.single.weight, 120);
    expect(
      (await db.read(
        completionUser,
        project: completionProject,
      ))!.animals.single.events.single.weight,
      100,
    );
    await repository.deleteHistoricalEvent(
      preview,
      'a',
      preview.animals.single.events.single,
      'Duplicado',
    );
    expect(
      (await repository.refreshLocalInventory(snapshot)).animals.single.events,
      isEmpty,
    );
    expect(
      (await db.localUniversalChanges(
        completionUser,
        completionOwner,
        completionProject,
      )).last['state'],
      'waiting',
    );
    expect(network, isEmpty);
  });

  test(
    'expired context and missing canonical revision fail closed offline',
    () async {
      await expectLater(
        repository.saveAnimal(
          completionSnapshot(
            offline: true,
            cachedAt: DateTime.now().subtract(const Duration(hours: 25)),
          ),
          'a',
          {'name': 'Tarde'},
        ),
        throwsStateError,
      );
      await db.customStatement('DELETE FROM entity_revisions');
      await expectLater(
        repository.saveAnimal(completionSnapshot(offline: true), 'a', {
          'name': 'Sin revisión',
        }),
        throwsStateError,
      );
      expect(
        await db.universalPending(completionUser, completionOwner),
        isEmpty,
      );
      expect(network, isEmpty);
    },
  );

  test(
    'worker cannot create manager-only note or other events offline',
    () async {
      final worker = completionSnapshot(offline: true, role: 'worker');
      for (final type in ['note', 'other']) {
        await expectLater(
          repository.addEvent(
            worker,
            'a',
            EventDraft(
              id: newEvent,
              type: type,
              date: '2026-01-02',
              notes: 'Observación',
            ),
          ),
          throwsStateError,
        );
      }
      expect(
        await db.universalPending(completionUser, completionOwner),
        isEmpty,
      );
      expect(network, isEmpty);
    },
  );

  test('offline configuration uses canonical config revision and stays a local projection', () async {
    final snapshot = completionSnapshot(offline: true),
        config = editableAnimalConfiguration(completionSnapshot().config);
    (config['fields'] as Map)['tag']['label'] = 'Identificador local';
    await repository.saveConfiguration(snapshot, config);
    final op =
        (await db.universalPending(
              completionUser,
              completionOwner,
            )).single['operation']
            as Map;
    expect(op['action'], 'config.update');
    expect(op['baseRevision'], 4);
    final preview = await repository.refreshLocalInventory(snapshot);
    expect(
      (preview.config['fields'] as Map)['tag']['label'],
      'Identificador local',
    );
    expect(
      ((await db.read(
            completionUser,
            project: completionProject,
          ))!.config['fields']
          as Map)['tag']['label'],
      'Número de arete',
    );
    expect(network, isEmpty);
  });

  test(
    'batch preparation only caches revisions whose data matches the inventory',
    () async {
      await db.customStatement('DELETE FROM entity_revisions');
      final snapshot = completionSnapshot();
      response = (request) async {
        expect(request.url.path, '/rest/v1/rpc/sync_read_entities');
        final entities =
            (jsonDecode(request.body) as Map)['p_entities'] as List;
        expect(entities, hasLength(3));
        final payload = snapshot.records.single['payload'] as Map;
        return http.Response(
          jsonEncode([
            {
              'kind': 'animal',
              'id': 'a',
              'revision': 45,
              'data': payload['animal'],
              'parentId': null,
            },
            {
              'kind': 'event',
              'id': existingEvent,
              'revision': 57,
              'data': {
                ...(payload['events'] as List).single as Map,
                'weight': 999,
              },
              'parentId': 'a',
            },
            {
              'kind': 'config',
              'id': completionOwner,
              'revision': 12,
              'data': snapshot.config,
              'parentId': null,
            },
          ]),
          200,
          headers: {'content-type': 'application/json'},
        );
      };
      await expectLater(
        repository.cacheInventoryRevisions(snapshot),
        throwsStateError,
      );
      expect(
        (await db.readEntityRevision(
          completionUser,
          completionOwner,
          completionProject,
          'animal',
          'a',
        ))!['revision'],
        45,
      );
      expect(
        await db.readEntityRevision(
          completionUser,
          completionOwner,
          completionProject,
          'event',
          existingEvent,
        ),
        isNull,
      );
    },
  );
}
