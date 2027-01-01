import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/features/settings/domain/ranch_backup.dart';
import 'package:ganaderov/features/settings/presentation/widgets/backup_preview.dart';
import 'package:material_ui/material_ui.dart';

import 'completion_test_fixtures.dart';

void main() {
  test('fields use ranch labels, dates, readable units and animal tags', () {
    final s = completionSnapshot();
    s.config['fields']['tag']['label'] = 'Arete del rancho';
    s.config['lists']['breed'] = [
      {'label': 'Suizo', 'value': 'breed-s', 'enabled': true},
    ];
    final labels = BackupLabels(s);
    const changes = <String, dynamic>{
      'fields': {
        'tag': '002',
        'name': 'Niebla',
        'sex': 'Hembra',
        'motherId': 'a',
        'breed': 'breed-s',
        'entryDate': '2026-12-30',
        'pen': '',
      },
    };
    final details = labels.describe((
      action: 'animal.create',
      changes: changes,
    ));
    expect(details, contains('Arete del rancho · 002'));
    expect(details, contains('Madre · 001 · Primera'));
    expect(details, contains('Raza · Suizo'));
    expect(details, contains('30/12/2026'));
    expect(details, isNot(contains('Corral')));
    expect(labels.value('weight', 241.5), '241.5 kg');
    expect(labels.value('type', 'vaccine'), 'Vacunación');
    expect(labels.value('primary', false), 'No');
    expect(labels.value('cropZoom', 1.45), '1.45×');
    expect(labels.value('notes', ''), 'Sin dato');
  });

  Future<void> open(WidgetTester t, List<RecoveryStep> steps) async {
    t.view.physicalSize = const Size(338, 670);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AlertDialog(
                  title: const Text('Recuperar en El Encino'),
                  scrollable: true,
                  content: BackupStepList(
                    steps: steps,
                    labels: BackupLabels(completionSnapshot()),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () {},
                      child: const Text('Aplicar cambios'),
                    ),
                  ],
                ),
              ),
              child: const Text('Revisar'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Revisar'));
    await t.pumpAndSettle();
  }

  testWidgets(
    'a technical payload stays collapsed until the reader asks for it',
    (t) async {
      await open(t, [
        (
          action: 'event.create',
          changes: {
            'animalId': 'a',
            'date': '2026-12-30',
            'weight': 241.5,
            'type': 'weight',
          },
        ),
      ]);
      expect(find.textContaining('001 · Primera'), findsOneWidget);
      expect(find.textContaining('241.5 kg'), findsOneWidget);
      expect(find.textContaining('animalId'), findsNothing);
      await t.tap(find.text('Detalles técnicos'));
      await t.pumpAndSettle();
      expect(find.textContaining('animalId'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('large journeys keep the review scrollable on a phone', (
    t,
  ) async {
    await open(t, [
      for (var i = 0; i < 1000; i++)
        (
          action: 'journey.attend',
          changes: {'animalId': 'a', 'weight': 220 + i / 10},
        ),
    ]);
    expect(find.textContaining('1000 cambios'), findsOneWidget);
    expect(find.text('Recuperar asistencia'), findsWidgets);
    expect(find.text('Recuperar asistencia').evaluate().length, lessThan(20));
    expect(find.text('Aplicar cambios'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
