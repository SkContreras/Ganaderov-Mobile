// Explicit opt-in integration test. Uses only a sibling checkout and in-memory
// PostgreSQL. Auth, PostgREST transport and binary storage are local fixtures.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/core/database/local_cipher.dart';
import 'package:ganaderov/core/database/offline_store.dart';
import 'package:ganaderov/core/sync/universal_sync.dart' show universalActions;
import 'package:ganaderov/features/analysis/domain/productive_analysis.dart';
import 'package:ganaderov/features/livestock/data/supabase_inventory_repository.dart';
import 'package:ganaderov/features/livestock/domain/animal_photos.dart';
import 'package:ganaderov/features/livestock/domain/event_draft.dart';
import 'package:ganaderov/features/livestock/domain/inventory.dart';
import 'package:ganaderov/features/settings/domain/animal_configuration.dart';
import 'package:ganaderov/features/settings/domain/ranch_backup.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

const owner = '11111111-1111-4111-8111-111111111111';
const worker = '11111111-1111-4111-8111-111111111112';
const origin = 'https://fixture.invalid';
const uuid = Uuid();
typedef JsonMap = Map<String, dynamic>;

class _Database {
  late final Process child;
  late final StreamIterator<String> lines;
  Future<void> _queue = Future.value();
  final errors = <String>[];
  final actions = <String>{};
  final receipts = <JsonMap>[];
  final objects = <String, Uint8List>{};

  Future<void> start() async {
    child = await Process.start('node', ['tool/web_contract/bridge.mjs']);
    child.stderr.transform(utf8.decoder).listen(errors.add);
    lines = StreamIterator(
      child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    if (!await lines.moveNext() || jsonDecode(lines.current)['ready'] != true) {
      throw StateError('SQL startup failed ${errors.join()} ${lines.current}');
    }
  }

  Future<void> close() async {
    await child.stdin.close();
    await lines.cancel();
    await child.exitCode;
  }

  Future<dynamic> call(String actor, String action, JsonMap args) async {
    final done = Completer<void>();
    final previous = _queue;
    _queue = done.future;
    await previous;
    try {
      child.stdin.writeln(
        jsonEncode({'actor': actor, 'action': action, 'args': args}),
      );
      if (!await lines.moveNext()) throw StateError('Postgres fixture closed');
      final result = jsonDecode(lines.current) as JsonMap;
      if (result['error'] != null) throw StateError(result['error']);
      if (action == 'sync_apply_operation') {
        final op = args['p_operation'] as JsonMap;
        final receipt = result['value'] as JsonMap;
        actions.add(op['action']);
        receipts.add({...receipt, 'action': op['action']});
      }
      return result['value'];
    } catch (e) {
      errors.add('$action $e');
      rethrow;
    } finally {
      done.complete();
    }
  }
}

class _Device {
  _Device(this.server, this.actor);
  final _Database server;
  final String actor;
  bool online = true;
  bool loseNextReceipt = false;
  final db = OfflineStore(NativeDatabase.memory(), LocalCipher(Uint8List(32)));
  late final client = SupabaseClient(
    origin,
    'sb_publishable_fixture',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient(_http),
  );
  late final repo = SupabaseInventoryRepository(
    client,
    store: db,
    project: origin,
    universalEnabled: true,
    eventRpcEnabled: true,
    journeyRpcEnabled: true,
    incrementalEnabled: true,
  );

  Future<http.Response> _http(http.Request request) async {
    if (request.url.origin != origin) throw StateError('Unexpected target');
    if (!online) throw http.ClientException('Offline test');
    final action = request.url.pathSegments.last;
    final upload = request.url.path.contains('/storage/v1/object/');
    dynamic data;
    if (upload) {
      final path = request.url.path.split('/animal-photos/').last;
      if (request.method == 'GET') {
        return http.Response.bytes(
          server.objects[path]!,
          200,
          request: request,
        );
      }
      final rows = await db.universalPending(actor, owner);
      final row = rows.singleWhere((r) => r['operation']['entityId'] == action);
      final bytes = base64Decode(
        (await db.universalAttachment(actor, owner, row['id']))!,
      );
      data = await server.call(actor, 'upload', {
        'path': path,
        'mime': row['operation']['changes']['mime'],
        'size': bytes.length,
      });
      server.objects[path] = bytes;
    } else {
      final decoded = request.bodyBytes.isEmpty
          ? null
          : jsonDecode(utf8.decode(request.bodyBytes));
      data = await server.call(actor, action, decoded as JsonMap? ?? {});
      if (loseNextReceipt && action == 'sync_apply_operation') {
        loseNextReceipt = false;
        throw http.ClientException('Response interrupted after commit');
      }
    }
    return http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      request: request,
      headers: {'content-type': 'application/json'},
    );
  }

  Future<void> open() async {
    String encode(Object body) =>
        base64Url.encode(utf8.encode(jsonEncode(body))).replaceAll('=', '');
    final token =
        "${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({'sub': actor, 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600})}.local";
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': token,
        'token_type': 'bearer',
        'expires_in': 3600,
        'refresh_token': 'local',
        'user': {
          'id': actor,
          'aud': 'authenticated',
          'email': 'test@example.invalid',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
      }),
    );
    await repo.syncEvents();
  }

  Future<InventorySnapshot> flush() async {
    await repo.syncEvents(manual: true);
    expect(server.errors, isEmpty);
    var s = await repo.load();
    // Journey receipts are acknowledged only by the associated roster download.
    if (s.operationStates.keys.any((k) => k.startsWith('journey:'))) {
      await repo.journeys(s);
      s = await repo.load();
    }
    expect(
      server.receipts.where(
        (r) => !['applied', 'duplicate'].contains(r['status']),
      ),
      isEmpty,
    );
    expect(s.operationStates, isEmpty);
    expect(await db.universalPending(actor, owner), isEmpty);
    return s;
  }

  Future<void> close() async {
    await client.dispose();
    await db.close();
  }
}

void main() {
  test('Flutter outbox interoperates with the web schema and SQL using two fixture identities', () async {
    // Separate in-memory executors emulate two distinct phones.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(
      () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false,
    );
    final server = _Database();
    await server.start();
    addTearDown(server.close);
    final manager = _Device(server, owner);
    await manager.open();
    addTearDown(manager.close);
    final repo = manager.repo;
    final employee = _Device(server, worker);
    await employee.open();
    addTearDown(employee.close);
    final day = DateTime.now()
        .subtract(const Duration(days: 1))
        .toIso8601String()
        .substring(0, 10);
    var s = await manager.flush();
    expect(s.canManage, isTrue);
    final cfg = editableAnimalConfiguration(s.config);
    await repo.saveConfiguration(s, cfg);
    s = await manager.flush();
    expect(s.config, isNotEmpty);
    manager.online = false;
    s = await repo.load();
    expect(s.offline, isTrue);
    final id = uuid.v4(), id2 = uuid.v4(), eid = uuid.v4(), photo = uuid.v4();
    final jpg = Uint8List.fromList([255, 216, 255, 225, 2, 255, 217]);
    await repo.registerAnimal(
      s,
      id,
      uuid.v4(),
      {'tag': 'M-01', 'sex': 'Hembra', 'name': 'Canela', 'status': 'Activo'},
      [
        EventDraft(id: eid, type: 'weight', date: day, weight: 242),
        EventDraft(
          id: uuid.v4(),
          type: 'vaccine',
          date: day,
          product: 'Demostración',
        ),
      ],
      [(id: photo, name: 'canela.jpg', bytes: jpg)],
    );
    await repo.registerAnimal(
      s,
      id2,
      uuid.v4(),
      {'tag': 'M-02', 'sex': 'Macho', 'name': 'Rayo', 'status': 'Activo'},
      [],
      [],
    );
    s = await repo.load();
    expect(s.animals, hasLength(2));
    await repo.saveAnimal(s, id, {'name': 'Canela 1'});
    await repo.setWeightTarget(s, id, 300, 350);
    final fid = uuid.v4();
    await repo.createForecast(
      s,
      id,
      fid,
      ForecastDraft(
        baselineWeight: 242,
        baselineDate: DateTime.parse(day),
        gain: 1,
        days: 2,
      ),
    );
    manager.online = true;
    s = await manager.flush();
    expect(s.animals, hasLength(2));
    final animal = s.animals.singleWhere((a) => a.id == id);
    expect(animal.title, 'Canela 1');
    expect(animal.events, hasLength(2));
    expect(animal.value('targetWeightMin'), matches(r'^300(\.0)?$'));
    expect(savedForecasts(s, id).single.predicted, 244);
    expect(AnimalPhoto.fromSnapshot(s, id).single.id, photo);
    await repo.savePhotoCrop(
      s,
      id,
      photo,
      const PhotoCrop(x: 27, y: 61, zoom: 1.5),
    );
    s = await manager.flush();
    expect(AnimalPhoto.fromSnapshot(s, id).single.crop.zoom, 1.5);
    final nextPhoto = uuid.v4(), thirdPhoto = uuid.v4();
    await repo.addPhotos(s, id, [
      (id: nextPhoto, name: 'frente.jpg', bytes: jpg),
      (id: thirdPhoto, name: 'lado.jpg', bytes: jpg),
    ]);
    s = await manager.flush();
    expect(AnimalPhoto.fromSnapshot(s, id), hasLength(3));
    await repo.primaryPhoto(s, id, nextPhoto);
    s = await manager.flush();
    expect(
      AnimalPhoto.fromSnapshot(s, id).singleWhere((p) => p.primary).id,
      nextPhoto,
    );
    await repo.removePhoto(s, id, thirdPhoto);
    s = await manager.flush();
    expect(AnimalPhoto.fromSnapshot(s, id), hasLength(2));
    final original = animal.events.firstWhere((e) => e.id == eid);
    await repo.updateHistoricalEvent(s, id, original, {
      'weight': 243,
    }, 'Lectura corregida');
    s = await manager.flush();
    final updated = s.animals
        .singleWhere((a) => a.id == id)
        .events
        .firstWhere((e) => e.id == eid);
    expect(updated.weight, 243);
    await repo.deleteHistoricalEvent(s, id, updated, 'Registro de práctica');
    await repo.deleteForecast(s, id, fid);
    s = await manager.flush();
    expect(savedForecasts(s, id), isEmpty);
    expect(s.animals.singleWhere((a) => a.id == id).events, hasLength(1));
    var other = await employee.flush();
    expect(other.canManage, isFalse);
    expect(other.animals, hasLength(2));
    await expectLater(
      employee.repo.saveAnimal(other, id, {'name': 'Cambio no permitido'}),
      throwsStateError,
    );
    await employee.repo.addEvent(
      other,
      id,
      EventDraft(id: uuid.v4(), type: 'weight', date: day, weight: 246),
    );
    other = await employee.flush();
    s = await manager.flush();
    expect(s.animals.singleWhere((a) => a.id == id).latestWeight?.weight, 246);
    final jid = uuid.v4();
    await repo.createJourney(s, jid, 'weight', day, '', '', 'Control de lote', {
      id,
    });
    s = await manager.flush();
    s = await repo.prepareOfflineInventory(s);
    final downloaded = await repo.refreshLocalJourneys(s);
    expect(downloaded.single.id, jid);
    expect(downloaded.single.revision, isNotNull);
    var journey = (await repo.journeys(s)).single;
    await repo.addJourneyAnimals(s, journey, {id2});
    s = await manager.flush();
    journey = (await repo.journeys(s)).single;
    expect(journey.roster, hasLength(2));
    other = await employee.flush();
    final work = (await employee.repo.journeys(other)).single;
    await employee.repo.attendJourney(other, work, id, 248);
    other = await employee.flush();
    s = await manager.flush();
    journey = (await repo.journeys(s)).single;
    expect(journey.attended, 1);
    await repo.finishJourney(s, journey);
    s = await manager.flush();
    journey = (await repo.journeys(s)).single;
    expect(journey.status, 'incomplete');
    await repo.resumeJourney(s, journey);
    s = await manager.flush();
    journey = (await repo.journeys(s)).single;
    await repo.attendJourney(s, journey, id2, 238);
    s = await manager.flush();
    journey = (await repo.journeys(s)).single;
    await repo.finishJourney(s, journey);
    s = await manager.flush();
    journey = (await repo.journeys(s)).single;
    expect(journey.status, 'completed');
    expect(
      s.animals.expand((a) => a.events).where((e) => e.fromJourney),
      hasLength(2),
    );
    await repo.saveAnimal(s, id2, {
      'status': 'Vendido',
      'color': 'Negro',
      'exitReason': 'Venta',
    }, operationId: uuid.v4());
    s = await manager.flush();
    expect(s.animals.singleWhere((a) => a.id == id2).active, isFalse);
    expect(s.animals.singleWhere((a) => a.id == id2).value('color'), 'Negro');
    await repo.saveAnimal(s, id2, {
      'status': 'Activo',
      'color': 'Café',
    }, operationId: uuid.v4());
    s = await manager.flush();
    expect(s.animals.singleWhere((a) => a.id == id2).active, isTrue);
    expect(s.animals.singleWhere((a) => a.id == id2).value('color'), 'Café');
    final backup = await repo.exportBackup(s);
    expect(
      parseBackup(backup, s, origin).where((e) => e.kind == 'animal'),
      hasLength(2),
    );
    expect(server.errors, isEmpty);
    expect(server.actions, universalActions);
    final scanned = (await server.call(
      owner,
      'web_backup_scan',
      jsonDecode(utf8.decode(backup)),
    )) as List;
    expect(scanned.where((row) => row['kind'] == 'animal'), hasLength(2));
    expect(scanned.where((row) => row['kind'] == 'journey'), hasLength(1));
    final photos = scanned.where((row) => row['kind'] == 'photo');
    expect(photos, hasLength(2));
    for (final p in photos) {
      expect(p['originalError'], isEmpty);
      expect(p['originalBytes'], jpg.length);
    }
    // Restore the file through a second, completely empty installation of
    // the same PostgreSQL schema. Replaying it must produce no new writes.
    final fresh = _Database();
    await fresh.start();
    addTearDown(fresh.close);
    final recovery = _Device(fresh, owner);
    await recovery.open();
    addTearDown(recovery.close);
    var restored = await recovery.flush();
    expect(restored.animals, isEmpty);
    final candidates = parseBackup(backup, restored, origin);
    for (final kind in [
      'config',
      'animal',
      'event',
      'forecast',
      'photo',
      'journey',
    ]) {
      for (final item in candidates.where((e) => e.kind == kind)) {
        final plan = await recovery.repo.inspectBackup(restored, item);
        if (plan.steps.isEmpty) continue;
        await recovery.repo.restoreItem(
          restored,
          plan,
          'Prueba local de recuperación',
        );
        restored = await recovery.flush();
      }
    }
    expect(restored.animals.map((a) => a.id).toSet(), {id, id2});
    expect(
      restored.animals.expand((a) => a.events).length,
      s.animals.expand((a) => a.events).length,
    );
    expect(
      restored.animals.expand((a) => a.events).where((e) => e.fromJourney),
      hasLength(2),
    );
    expect((await recovery.repo.journeys(restored)).single.status, 'completed');
    expect(fresh.objects, hasLength(2));
    for (final original in fresh.objects.values) {
      expect(original, orderedEquals(jpg));
    }
    for (final item in candidates) {
      final plan = await recovery.repo.inspectBackup(restored, item);
      expect(
        plan.steps,
        isEmpty,
        reason: 'Unchanged ${item.kind} ${item.id} should not require recovery',
      );
    }

    // Re-evaluate a recovery against live SQL after changing one field.
    final imported = parseBackup(
      backup,
      s,
      origin,
    ).firstWhere((i) => i.kind == 'animal' && i.id == id);
    await repo.saveAnimal(s, id, {'name': 'Nombre nuevo', 'color': 'Marrón'});
    s = await manager.flush();
    final review = await repo.inspectBackup(s, imported);
    await repo.restoreItem(s, review, '', fields: {'name'});
    s = await manager.flush();
    final recovered = s.animals.singleWhere((a) => a.id == id);
    expect(recovered.title, 'Canela 1');
    expect(recovered.value('color'), 'Marrón');
    await expectLater(
      repo.restoreItem(s, review, '', fields: {'name'}),
      throwsStateError,
    );
    expect(server.errors, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
  test('a missing receipt and a stale edit neither duplicate nor silently replace a record', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(
      () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false,
    );
    final server = _Database();
    await server.start();
    addTearDown(server.close);
    final phone = _Device(server, owner), second = _Device(server, owner);
    await phone.open();
    addTearDown(phone.close);
    await second.open();
    addTearDown(second.close);
    final id = uuid.v4(), operation = uuid.v4();
    await phone.flush();
    phone.online = false;
    var s = await phone.repo.load();
    await phone.repo.registerAnimal(
      s,
      id,
      operation,
      {'tag': 'D-010', 'name': 'Luna', 'sex': 'Hembra', 'status': 'Activo'},
      [],
      [],
    );
    phone.online = true;
    phone.loseNextReceipt = true;
    await phone.repo.syncEvents(manual: true);
    expect(server.receipts.single['status'], 'applied');
    expect(
      (await phone.db.universalPending(owner, owner)).single['id'],
      operation,
    );
    s = await phone.flush();
    expect(s.animals.single.id, id);
    expect(server.receipts.last['status'], 'duplicate');
    expect(server.receipts.last['operationId'], operation);
    var other = await second.flush();
    phone.online = false;
    s = await phone.repo.load();
    await phone.repo.saveAnimal(s, id, {
      'name': 'Luna del campo',
      'color': 'Claro',
    });
    await second.repo.saveAnimal(other, id, {
      'name': 'Luna del norte',
      'color': 'Canela',
    });
    other = await second.flush();
    phone.online = true;
    await phone.repo.syncEvents(manual: true);
    expect(server.receipts.last['status'], 'conflict');
    final conflict = (await phone.repo.reviewOperations()).singleWhere(
      (row) => row['state'] == 'conflict',
    );
    final first = await phone.repo.currentConflictEntity(conflict);
    expect(first['data']['name'], 'Luna del norte');
    // A second edit between opening the review and approving it must stop replacement.
    await second.repo.saveAnimal(other, id, {'color': 'Negro'});
    await second.repo.syncEvents(manual: true);
    await expectLater(
      phone.repo.resolveOperation(conflict, first, ['name']),
      throwsStateError,
    );
    final current = await phone.repo.currentConflictEntity(conflict);
    await phone.repo.resolveOperation(conflict, current, ['name']);
    await phone.repo.syncEvents(manual: true);
    final result = await second.repo.load();
    expect(result.animals.single.title, 'Luna del campo');
    expect(result.animals.single.value('color'), 'Negro');
    expect(server.errors, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
  test('Web IndexedDB outbox and Android SQLite exchange edits and weights in both directions', () async {
    final server = _Database();
    await server.start();
    addTearDown(server.close);
    final phone = _Device(server, owner);
    await phone.open();
    addTearDown(phone.close);
    final animalId = uuid.v4();
    final day = DateTime.now()
        .subtract(const Duration(days: 1))
        .toIso8601String()
        .split('T')
        .first;
    Future<JsonMap> webRead() async {
      final mirror = await server.call(owner, 'web_pull', {}) as JsonMap;
      final entry = (mirror['records'] as List).singleWhere(
        (v) => v['kind'] == 'animal' && v['entity_id'] == animalId,
      );
      return entry['record']['payload'] as JsonMap;
    }

    Future<void> fromWeb(String action, String id, JsonMap changes) async {
      expect(
        await server.call(owner, 'web_write', {
          'action': action,
          'entityId': id,
          'changes': changes,
        }),
        'applied',
      );
    }

    await fromWeb('animal.create', animalId, {
      'fields': {'tag': 'W-101', 'name': 'Estrella', 'sex': 'Hembra'},
    });
    final initial = await webRead();
    expect(initial['animal']['tag'], 'W-101');
    var snapshot = await phone.flush();
    expect(snapshot.animals.single.title, 'Estrella');
    phone.online = false;
    snapshot = await phone.repo.load();
    expect(snapshot.offline, isTrue);
    await phone.repo.saveAnimal(snapshot, animalId, {'color': 'Pinto'});
    await phone.repo.addEvent(
      snapshot,
      animalId,
      EventDraft(id: uuid.v4(), type: 'weight', date: day, weight: 287.5),
    );
    expect((await webRead())['events'], isEmpty);
    phone.online = true;
    snapshot = await phone.flush();
    final onWeb = await webRead();
    expect(onWeb['animal']['color'], 'Pinto');
    expect((onWeb['events'] as List).single['weight'], 287.5);
    await fromWeb('animal.update', animalId, {
      'fields': {'name': 'Estrella del sur'},
    });
    await fromWeb('event.create', uuid.v4(), {
      'animalId': animalId,
      'type': 'vaccine',
      'date': day,
      'product': 'Prueba',
    });
    snapshot = await phone.flush();
    final animal = snapshot.animals.single;
    expect(animal.title, 'Estrella del sur');
    expect(animal.value('color'), 'Pinto');
    expect(animal.events, hasLength(2));
    expect(animal.latestWeight?.weight, 287.5);
    expect(
      animal.events.singleWhere((e) => e.type == 'vaccine').product,
      'Prueba',
    );
    expect((await webRead())['events'], hasLength(2));
    expect(server.errors, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
