import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/core/database/local_cipher.dart';
import 'package:ganaderov/core/database/offline_store.dart';
import 'package:ganaderov/demo/field_backend.dart';
import 'package:ganaderov/features/livestock/data/supabase_inventory_repository.dart';
import 'package:ganaderov/features/livestock/domain/animal_photos.dart';
import 'package:ganaderov/features/livestock/domain/event_draft.dart';
import 'package:ganaderov/features/settings/domain/ranch_backup.dart';
import 'package:ganaderov/features/settings/data/supabase_ranch_repository.dart';
import 'package:ganaderov/features/analysis/domain/productive_analysis.dart';
import 'package:uuid/uuid.dart';

class _FieldFixture extends FieldBackend {
  _FieldFixture(super.store);
  bool mismatch = false;
  @override
  Row entity(String kind, String id) {
    final row = super.entity(kind, id);
    if (mismatch && kind == 'journey') return {...row, 'data': null};
    return row;
  }
}

void main() {
  late OfflineStore db;
  late _FieldFixture backend;
  late SupabaseInventoryRepository repo;
  const uuid = Uuid();
  Future<void> open() async {
    backend = _FieldFixture(db);
    await backend.open();
    repo = SupabaseInventoryRepository(
      backend.client,
      store: db,
      universalEnabled: true,
      eventRpcEnabled: true,
      journeyRpcEnabled: true,
      incrementalEnabled: true,
      project: demoProject,
    );
    await repo.syncEvents();
  }

  setUp(() async {
    db = OfflineStore(NativeDatabase.memory(), LocalCipher(Uint8List(32)));
    await open();
  });
  tearDown(() async {
    await backend.client.dispose();
    await db.close();
  });
  test('one download prepares the roster and its revisions before visiting Journeys', () async {
    final original = await repo.load();
    expect(
      await db.readJourneyCache(demoOwner, demoOwner, demoProject),
      isEmpty,
    );
    final id = original.animals.first.id;
    backend.animals[id]['animal']['name'] = 'Recién actualizado';
    backend.state['epoch'] = uuid.v4();
    final fresh = await repo.prepareOfflineInventory(original);
    expect(
      fresh.animals.firstWhere((a) => a.id == id).title,
      'Recién actualizado',
    );
    backend.offline = true;
    final local = await repo.load();
    expect(local.offline, isTrue);
    expect(
      local.animals.firstWhere((a) => a.id == id).title,
      'Recién actualizado',
    );
    final j = (await repo.journeys(local)).single;
    expect(j.revision, isNotNull);
    await repo.attendJourney(local, j, j.roster.first['id'] as String, 261.5);
    expect((await repo.journeys(local)).single.attended, 1);
    expect(await db.universalPending(demoOwner, demoOwner), hasLength(1));
  });
  test(
    'a stale roster or a disconnected cache cannot confirm a full download',
    () async {
      final s = await repo.load();
      backend.mismatch = true;
      await expectLater(repo.prepareOfflineInventory(s), throwsStateError);
      expect(
        await db.readJourneyCache(demoOwner, demoOwner, demoProject),
        isEmpty,
      );
      backend.mismatch = false;
      await repo.prepareOfflineInventory(s);
      backend.offline = true;
      await expectLater(repo.prepareOfflineInventory(s), throwsA(anything));
      final offline = await repo.load();
      expect(offline.offline, isTrue);
      expect((await repo.journeys(offline)).single.revision, isNotNull);
      await expectLater(
        repo.prepareOfflineInventory(offline),
        throwsStateError,
      );
    },
  );

  test('demo launches, manages a fictional ranch and persists a registration, gallery, JSON and forecasts', () async {
    final ranch = SupabaseRanchRepository(backend.client);
    final ctx = await ranch.load();
    expect(ctx.canManage, isTrue);
    await ranch.review(ctx, ctx.requests.single.id, true);
    expect((await ranch.load()).members, hasLength(3));
    var s = await repo.load();
    expect(s.animals, hasLength(9));
    expect(s.animals.where((a) => a.active), hasLength(8));
    final id = uuid.v4();
    final bytes = Uint8List.fromList([255, 216, 255, 0]);
    await repo.registerAnimal(
      s,
      id,
      uuid.v4(),
      {'tag': 'C-99', 'name': 'Sol', 'sex': 'Hembra'},
      [
        EventDraft(
          id: uuid.v4(),
          type: 'weight',
          weight: 200,
          date: '2026-01-01',
        ),
      ],
      [(id: uuid.v4(), name: 'foto.jpg', bytes: bytes)],
    );
    await repo.syncEvents(manual: true);
    expect(await db.universalPending(demoOwner, demoOwner), isEmpty);
    s = await repo.load();
    expect(s.animals.singleWhere((a) => a.id == id).latestWeight?.weight, 200);
    expect(s.operationStates, isEmpty);
    final photo = AnimalPhoto.fromSnapshot(s, id).single;
    expect(await repo.readPhoto(s, id, photo), bytes);
    await repo.savePhotoCrop(
      s,
      id,
      photo.id,
      const PhotoCrop(x: 21, y: 45, zoom: 1.8),
    );
    await repo.syncEvents(manual: true);
    s = await repo.load();
    expect(AnimalPhoto.fromSnapshot(s, id).single.crop.zoom, 1.8);
    await repo.createForecast(
      s,
      id,
      uuid.v4(),
      ForecastDraft(
        baselineWeight: 200,
        baselineDate: DateTime(2026),
        gain: .5,
        days: 30,
      ),
    );
    await repo.syncEvents(manual: true);
    s = await repo.load();
    expect(savedForecasts(s, id).single.predicted, 215);
    final json = await repo.exportBackup(s);
    final entries = parseBackup(json, s, demoProject);
    expect(entries.where((e) => e.kind == 'animal'), hasLength(10));
    expect(
      originalBytes(entries.singleWhere((e) => e.kind == 'photo').data),
      bytes,
    );
    final data = jsonDecode(utf8.decode(json)) as Map;
    (data['animals'] as List).singleWhere((v) => v['id'] == id)['name'] =
        'Sol recuperada';
    final item = parseBackup(
      utf8.encode(jsonEncode(data)),
      s,
      demoProject,
    ).singleWhere((e) => e.id == id && e.kind == 'animal');
    final review = await repo.inspectBackup(s, item);
    expect(review.steps.single.action, 'animal.update');
    await repo.restoreItem(s, review, '');
    await backend.client.dispose();
    await open();
    s = await repo.load();
    expect(s.animals.singleWhere((a) => a.id == id).title, 'Sol recuperada');
    expect(await repo.readPhoto(s, id, photo), bytes);
  });
  test(
    'recovery waits for the new photo revision before applying its framing',
    () async {
      var s = await repo.load();
      final parent = s.animals.first.id;
      final bytes = Uint8List.fromList([255, 216, 255, 0]);
      final item = (
        kind: 'photo',
        id: uuid.v4(),
        data: <String, dynamic>{
          'name': 'control.jpg',
          'animalId': parent,
          'primary': true,
          'mime': 'image/jpeg',
          'data': 'data:image/jpeg;base64,${base64Encode(bytes)}',
          'cropX': 17.5,
          'cropY': 63,
          'cropZoom': 2.1,
        },
      );
      final plan = await repo.inspectBackup(s, item);
      expect(plan.steps.map((e) => e.action), ['photo.create', 'photo.crop']);
      await repo.restoreItem(s, plan, '');
      await repo.syncEvents(manual: true);
      s = await repo.load();
      final photo = AnimalPhoto.fromSnapshot(s, parent).single;
      expect(photo.crop.x, 17.5);
      expect(photo.crop.y, 63);
      expect(photo.crop.zoom, 2.1);
      expect(await repo.readPhoto(s, parent, photo), bytes);
      expect((await repo.inspectBackup(s, item)).steps, isEmpty);
      expect(await db.universalPending(demoOwner, demoOwner), isEmpty);
    },
  );

  test('demo attendance, partial close, resume and full close preserve one event per animal', () async {
    var s = await repo.load();
    var journey = (await repo.journeys(s)).single;
    final id = journey.roster.first['id'] as String;
    await repo.attendJourney(s, journey, id, 278);
    await repo.syncEvents(manual: true);
    s = await repo.load();
    journey = (await repo.journeys(s)).single;
    expect(journey.attended, 1);
    await repo.finishJourney(s, journey);
    await repo.syncEvents(manual: true);
    s = await repo.load();
    journey = (await repo.journeys(s)).single;
    expect(journey.status, 'incomplete');
    await repo.resumeJourney(s, journey);
    await repo.syncEvents(manual: true);
    s = await repo.load();
    journey = (await repo.journeys(s)).single;
    for (final a in journey.roster.skip(1)) {
      await repo.attendJourney(s, journey, a['id'] as String, 291);
      await repo.syncEvents(manual: true);
      journey = (await repo.journeys(s)).single;
    }
    await repo.finishJourney(s, journey);
    await repo.syncEvents(manual: true);
    s = await repo.load();
    journey = (await repo.journeys(s)).single;
    expect(journey.status, 'completed');
    expect(
      s.animals.expand((a) => a.events).where((e) => e.fromJourney),
      hasLength(5),
    );
    expect(await db.universalPending(demoOwner, demoOwner), isEmpty);
  });

  test('offline gallery, targets and forecasts survive reconnect and evaluate once', () async {
    final online = await repo.load();
    final id = online.animals.firstWhere((a) => a.active).id;
    final bytes = Uint8List.fromList([255, 216, 255, 0]);
    await repo.addPhotos(online, id, [
      (id: uuid.v4(), name: 'campo.jpg', bytes: bytes),
    ]);
    await repo.syncEvents(manual: true);
    await repo.load();
    backend.offline = true;
    var s = await repo.load();
    expect(s.offline, isTrue);
    expect(
      await repo.readPhoto(s, id, AnimalPhoto.fromSnapshot(s, id).single),
      bytes,
    );
    await repo.setWeightTarget(s, id, 300, 450);
    final fid = uuid.v4();
    final date = DateTime.now().subtract(const Duration(days: 2));
    await repo.createForecast(
      s,
      id,
      fid,
      ForecastDraft(baselineWeight: 240, baselineDate: date, gain: .5, days: 2),
    );
    s = await repo.load();
    expect(savedForecasts(s, id).single.predicted, 241);
    expect(
      s.animals.singleWhere((a) => a.id == id).value('targetWeightMin'),
      '300.0',
    );
    expect(s.operationStates, isNotEmpty);
    backend.offline = false;
    await repo.syncEvents(manual: true);
    s = await repo.load();
    expect(s.operationStates, isEmpty);
    expect(savedForecasts(s, id).single.status, 'pending');
    final today = DateTime.now().toIso8601String().substring(0, 10);
    await repo.addEvent(
      s,
      id,
      EventDraft(id: uuid.v4(), type: 'weight', date: today, weight: 250),
    );
    await repo.syncEvents(manual: true);
    s = await repo.load();
    expect(s.operationStates, isEmpty);
    final evaluated = savedForecasts(s, id).single;
    expect(evaluated.actual, 250);
    expect(evaluated.error, 9);
    backend.offline = true;
    s = await repo.load();
    await repo.deleteForecast(s, id, fid);
    await repo.setWeightTarget(s, id, null, null);
    s = await repo.load();
    expect(savedForecasts(s, id), isEmpty);
    expect(
      s.animals.singleWhere((a) => a.id == id).value('targetWeightMin'),
      isEmpty,
    );
    backend.offline = false;
    await repo.syncEvents(manual: true);
    s = await repo.load();
    expect(savedForecasts(s, id), isEmpty);
    expect(s.operationStates, isEmpty);
  });
}
