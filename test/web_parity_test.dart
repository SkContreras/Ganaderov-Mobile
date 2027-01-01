import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/features/livestock/presentation/widgets/tag_scanner.dart';
import 'package:ganaderov/features/settings/domain/ranch_backup.dart';
import 'package:ganaderov/features/settings/domain/animal_configuration.dart';
import 'package:ganaderov/features/livestock/domain/capture_preferences.dart';
import 'package:ganaderov/features/livestock/domain/inventory.dart';
import 'package:ganaderov/features/livestock/domain/animal_form_config.dart';
import 'package:ganaderov/features/livestock/presentation/widgets/weight_review.dart';
import 'package:ganaderov/features/analysis/domain/productive_analysis.dart';

import 'completion_test_fixtures.dart';

void main() {
  test(
    'scanner keeps all distinct readable tags and preserves leading zeros',
    () {
      expect(tagCandidates(['  R-101 ', 'R-101', '000123', 'R-101', 'Ñ-20']), [
        'R-101',
        '000123',
        'Ñ-20',
      ]);
      expect(
        tagCandidates([null, '', '  ', 'A\nB', 'abc\x00def', 'a' * 121]),
        isEmpty,
      );
    },
  );

  final s = InventorySnapshot(
    userId: completionOwner,
    ownerId: completionOwner,
    role: 'owner',
    status: 'active',
    records: completionSnapshot().records,
  );
  const absent = {'revision': 0, 'data': null};
  final backup = <String, dynamic>{
    'format': 'ganadero-backup',
    'version': 1,
    'animals': [s.animals.single.fields],
    'events': [
      ...s.animals.single.events.map((e) => e.raw),
      {'id': 'auto', 'journeyId': 'j'},
    ],
    'photos': [],
    'deletedAnimals': [
      {'id': 'absent'},
    ],
  };
  List<BackupItem> parse(Json input) =>
      parseBackup(utf8.encode(jsonEncode(input)), s, completionProject);
  test('the backup index finds all records by tag, name or activity and preserves dates', () {
    final items = parse({
      ...backup,
      'animals': [
        {'id': 'a', 'name': 'Estero', 'tag': 'T-101'},
      ],
      'events': [
        {
          'id': 'e',
          'animalId': 'a',
          'type': 'vaccine',
          'date': '2026-07-28',
          'label': 'Ejemplo',
        },
      ],
      'photos': [
        {'id': 'p', 'animalId': 'a', 'name': 'Foto.jpg'},
      ],
      'forecasts': [
        {'id': 'f', 'animalId': 'a', 'baselineDate': '2026-07-28'},
      ],
    });
    final index = BackupIndex(items);
    expect(index.search('t-101'), hasLength(4));
    expect(index.search('vacunacion estero').single.kind, 'event');
    expect(index.search('Ejemplo').single.kind, 'event');
    expect(index.search('28/07/2026'), hasLength(2));
    expect(index.search('2026-07-28'), hasLength(2));
    expect(index.search('Estero fotografía').single.kind, 'photo');
    expect(index.search('desconocido'), isEmpty);
  });

  test('list labels remain searchable after deactivation and table visibility is independent of detail', () {
    const raw = {
      'lists': {
        'paddock': [
          {'label': 'Cañada Sur', 'value': 'pd-01', 'enabled': false},
        ],
      },
      'fields': {
        'paddock': {'table': false, 'detailVisibility': 'summary'},
        'lot': {'table': true, 'detailVisibility': 'hidden'},
      },
    };
    const snapshot = InventorySnapshot(
      status: 'active',
      config: raw,
      records: [
        {
          'animal_id': 'x',
          'payload': {
            'animal': {'id': 'x', 'paddock': 'pd-01', 'tag': 'T-13'},
          },
        },
      ],
    );
    final a = snapshot.animals.single;
    expect(a.display('paddock'), 'Cañada Sur');
    expect(a.value('paddock'), 'pd-01');
    expect(a.matches('t-13 Cañada sur'), isTrue);
    final field = animalFields.singleWhere((f) => f.id == 'paddock'),
        lot = animalFields.singleWhere((f) => f.id == 'lot');
    const cfg = AnimalFormConfig(raw);
    expect(cfg.choices('paddock'), isEmpty);
    expect(cfg.detailVisible(field, summary: true), isTrue);
    expect(cfg.tableVisible(field), isFalse);
    expect(cfg.detailVisible(lot), isFalse);
    expect(cfg.tableVisible(lot), isTrue);
  });
  test(
    'JSON review ignores absent records and never duplicates attendance events',
    () {
      final items = parse(backup);
      expect(items, hasLength(2));
      expect(() => reviewBackup(s, items.first, absent), throwsStateError);
      final fresh = (
        kind: 'animal',
        id: newAnimal,
        data: <String, dynamic>{'id': newAnimal, 'tag': '103', 'sex': 'Macho'},
      );
      expect(
        reviewBackup(s, fresh, absent).steps.single.action,
        'animal.create',
      );
      final current = {'revision': 5, 'data': s.animals.single.fields};
      expect(reviewBackup(s, items.first, current).steps, isEmpty);
      final event = items.last;
      final changed = reviewBackup(s, event, {
        'revision': 4,
        'data': {...event.data, 'weight': 65},
      });
      expect(changed.steps.single.changes, {'animalId': 'a', 'weight': 100});
      expect(changed.steps.single.action, 'event.update');
    },
  );
  test('selective restore never imports unchecked fields or a caller-supplied parent', () {
    final current = {'revision': 5, 'data': s.animals.single.fields};
    final animal = (
      kind: 'animal',
      id: 'a',
      data: <String, dynamic>{
        ...parse(backup).first.data,
        'name': 'Nueva',
        'color': 'Rojo',
      },
    );
    final review = reviewBackup(s, animal, current);
    expect(review.selectedSteps({'name'}).single.changes, {
      'fields': {'name': 'Nueva'},
    });
    expect(() => review.selectedSteps({}), throwsStateError);
    expect(() => review.selectedSteps({'internalId'}), throwsStateError);
    final event = parse(backup).last;
    final correction = reviewBackup(s, event, {
      'revision': 2,
      'data': {...event.data, 'weight': 68},
    });
    expect(correction.selectedSteps({'weight'}).single.changes, {
      'animalId': 'a',
      'weight': 100,
    });
    expect(() => correction.selectedSteps({'animalId'}), throwsStateError);
  });
  test(
    'web import and export limits include journeys and deletion markers',
    () {
      final rows = List.filled(backupCollectionLimit, {'id': 'one'});
      for (final key in [...backupTypes.keys, 'deletedAnimals']) {
        validateBackupCollections({key: rows});
        expect(
          () => validateBackupCollections({
            key: [...rows, {}],
          }),
          throwsStateError,
        );
      }
      expect(
        () => parse({
          ...backup,
          'deletedAnimals': [...rows, {}],
        }),
        throwsStateError,
      );
      expect(
        () => parse({...backup, 'deletedAnimals': 'invalid'}),
        throwsFormatException,
      );
    },
  );

  test('import blocks foreign, duplicate, deleted or malformed data', () {
    expect(() => parse({...backup, 'ownerId': 'other'}), throwsStateError);
    expect(
      () => parse({
        ...backup,
        'scope': {'ownerId': 'other'},
      }),
      throwsStateError,
    );
    expect(
      () => parse({
        ...backup,
        'scope': {'projectUrl': 'elsewhere'},
      }),
      throwsStateError,
    );
    expect(() => parse({...backup, 'projectUrl': 'other'}), throwsStateError);
    expect(
      () => parse({
        ...backup,
        'animals': [
          {'id': 'a'},
          {'id': 'a'},
        ],
      }),
      throwsFormatException,
    );
    expect(
      () => parseBackup(
        utf8.encode(jsonEncode(backup)),
        completionSnapshot(role: 'worker'),
        completionProject,
      ),
      throwsStateError,
    );
    expect(
      () => reviewBackup(s, parse(backup).first, {'data': null, 'revision': 3}),
      throwsStateError,
    );
    expect(
      () => originalBytes({
        'data': 'data:image/jpeg;base64,QUJD',
        'mime': 'image/jpeg',
      }),
      throwsStateError,
    );
  });
  test('photo and journey plans preserve order and never replace completed attendance', () {
    final photo = reviewBackup(s, (
      kind: 'photo',
      id: newEvent,
      data: {
        'name': 'p.jpg',
        'animalId': 'a',
        'mime': 'image/jpeg',
        'data': 'data:image/jpeg;base64,/9j/AA==',
        'primary': true,
        'cropX': 30,
      },
    ), absent);
    expect(photo.steps.map((e) => e.action), ['photo.create', 'photo.crop']);
    final journey = (
      kind: 'journey',
      id: newJourney,
      data: <String, dynamic>{
        'type': 'weight',
        'status': 'completed',
        'date': '2026-01-01',
        'roster': [
          {'id': 'a', 'attended': true, 'weight': 101},
        ],
      },
    );
    expect(reviewBackup(s, journey, absent).steps.map((e) => e.action), [
      'journey.create',
      'journey.attend',
      'journey.finish',
    ]);
    expect(
      () => reviewBackup(s, journey, {
        'revision': 5,
        'data': {
          ...journey.data,
          'roster': [
            {'id': 'a', 'attended': true, 'weight': 102},
          ],
        },
      }),
      throwsStateError,
    );
  });
  test('web v4 field settings are translated to shared v1 payload without losing labels', () {
    final config = editableAnimalConfiguration({});
    config['fields']['color']['label'] = 'Capa';
    config['lists']['lot'] = [
      {'value': 'Norte', 'label': 'Lote norte', 'enabled': true},
    ];
    config.remove('configVersion');
    config['schemaVersion'] = 4;
    final result = reviewBackup(s, (
      kind: 'config',
      id: s.ownerId,
      data: config,
    ), absent).steps.single.changes['config'];
    expect(result['schemaVersion'], 1);
    expect(result['configVersion'], 4);
    expect(result['fields']['color']['label'], 'Capa');
    expect(result['lists']['lot'].first['value'], 'Norte');
  });
  test('templates respect required fields and batch filter', () {
    final config = editableAnimalConfiguration({});
    config['fields']['breed']['required'] = true;
    configureCapture(config, 'location', []);
    final form = AnimalFormConfig(config);
    bool basic(String id) =>
        form.basic(animalFields.singleWhere((f) => f.id == id));
    expect(basic('breed'), isTrue);
    expect(basic('lot'), isTrue);
    expect(basic('color'), isFalse);
    configureCapture(
      config,
      'advanced',
      animalFields.where((f) => f.id == 'lot' || f.id == 'breed'),
    );
    expect(basic('breed'), isTrue);
    expect(basic('lot'), isFalse);
    expect(basic('paddock'), isTrue);
  });
  test('capture reuse skips occupied tags, preserves padding and excludes unrelated data', () {
    expect(nextFreeTag('R-009-X', {'r-010-x'}), 'R-011-X');
    expect(nextFreeTag('R-999', {}), 'R-1000');
    final seed = captureSeed(
      s,
      {
        'nextTag': true,
        'reuse': true,
        'defaults': {'prefix': 'C-'},
      },
      {
        'tag': '000',
        'breed': 'Cebú',
        'birthDate': '2023-01-01',
        'weight': '200',
        'sex': 'Hembra',
      },
    );
    expect(seed, {'tag': '002', 'breed': 'Cebú'});
    expect(
      captureSeed(s, {
        'nextTag': true,
        'defaults': {'prefix': 'C-'},
      }, {})['tag'],
      'C-001',
    );
  });
  test('age-based warnings require four animals and use the web quartiles', () {
    final animals = [
      for (final kg in [100, 120, 130, 500])
        InventoryAnimal(
          id: '$kg',
          fields: {'estimatedAge': 12},
          active: true,
          statusLabel: 'Activo',
          events: [
            AnimalEvent(
              type: 'weight',
              date: DateTime(2026),
              weight: kg.toDouble(),
            ),
          ],
        ),
    ];
    expect(
      referenceRange(animals.take(3).toList(), 12, DateTime(2026)),
      isNull,
    );
    expect(referenceRange(animals, 12, DateTime(2026)), (
      min: 80.0,
      max: 150.0,
      count: 4,
    ));
  });
  test('price thresholds apply per horizon and manual overrides never change day zero', () {
    const q = PriceQuote(
      id: 'q',
      date: '2026-01-01',
      category: 'A',
      minimum: 30,
      average: 40,
      maximum: 50,
      nextCategory: 'B',
      nextThreshold: 250,
      nextMinimum: 25,
      nextAverage: 32,
      nextMaximum: 38,
    );
    expect(q.valid, isTrue);
    expect(q.projectedPrice(249, 30), 40);
    expect(q.projectedPrice(250, 60), 32);
    expect(q.projectedPrice(250, 60, override: 50), 50);
    expect(q.projectedPrice(250, 0, override: 50), 40);
    expect(PriceQuote.fromJson(q.toJson()).toJson(), q.toJson());
    expect(
      PriceQuote.fromJson({...q.toJson(), 'nextMinimum': 33}).valid,
      isFalse,
    );
  });
}
