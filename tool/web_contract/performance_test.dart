import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/core/database/local_cipher.dart';
import 'package:ganaderov/core/database/offline_store.dart';
import 'package:ganaderov/demo/field_backend.dart';
import 'package:ganaderov/features/livestock/data/supabase_inventory_repository.dart';
import 'package:uuid/uuid.dart';

class _Measured extends FieldBackend {
  _Measured(super.store);
  int reads = 0;
  @override
  Row entity(String kind, String id) {
    if (kind != 'config') reads++;
    return super.entity(kind, id);
  }
}

void main() {
  test('prepare and reopen a large fictional inventory and create a field journey', () async {
    const count = 1000;
    const uuid = Uuid();
    final db = OfflineStore(
      NativeDatabase.memory(),
      LocalCipher(Uint8List(32)),
    );
    final backend = _Measured(db);
    await backend.open();
    addTearDown(() async {
      await backend.client.dispose();
      await db.close();
    });
    final repo = SupabaseInventoryRepository(
      backend.client,
      store: db,
      universalEnabled: true,
      eventRpcEnabled: true,
      journeyRpcEnabled: true,
      incrementalEnabled: true,
      project: demoProject,
    );
    final ids = <String>{};
    backend.animals.clear();
    backend.journeys.clear();
    for (var i = 0; i < count; i++) {
      final id = uuid.v4();
      ids.add(id);
      backend.animals[id] = <String, dynamic>{
        'animal': {
          'id': id,
          'tag': 'C-$i',
          'sex': 'Hembra',
          'status': 'Activo',
          'lot': 'Norte',
          'name': 'Animal $i',
        },
        'photos': [],
        'events': [
          {
            'id': uuid.v4(),
            'animalId': id,
            'weight': 250,
            'date': '2026-02-04',
            'type': 'weight',
          },
        ],
        'forecasts': [],
      };
    }
    final timer = Stopwatch()..start();
    var s = await repo.load();
    expect(s.animals, hasLength(count));
    final cold = timer.elapsedMilliseconds;
    final initial = backend.reads;
    timer.reset();
    s = await repo.load();
    final warm = timer.elapsedMilliseconds;
    final extra = backend.reads - initial;
    await repo.journeys(s);
    backend.offline = true;
    s = await repo.load();
    expect(s.offline, isTrue);
    timer.reset();
    await repo.createJourney(
      s,
      uuid.v4(),
      'weight',
      '2026-02-05',
      '',
      '',
      '',
      ids,
    );
    final next = await repo.refreshLocalJourneys(s);
    final batch = timer.elapsedMilliseconds;
    expect(next.single.roster, hasLength(count));
    // ignore: avoid_print
    print(
      'animals=$count prepareMs=$cold repeatMs=$warm offlineJourneyMs=$batch firstEntities=$initial repeatedEntities=$extra',
    );
    expect(initial, greaterThanOrEqualTo(count));
    expect(extra, 0);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
