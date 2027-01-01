import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ganaderov/features/settings/domain/ranch_backup.dart';
import 'package:ganaderov/features/settings/presentation/pages/backup_review_page.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final sample = <BackupItem>[
    (kind: 'animal', id: 'a', data: {'tag': 'WEB-311', 'name': 'Niebla'}),
    (
      kind: 'event',
      id: 'e',
      data: {'animalId': 'a', 'type': 'weight', 'weight': 241.5},
    ),
    (kind: 'photo', id: 'p', data: {'animalId': 'a', 'name': 'ejemplo.webp'}),
  ];

  Future<void> open(
    WidgetTester t,
    Future<BackupOutcome?> Function(BackupItem) action, {
    List<BackupItem>? items,
    double scale = 1,
  }) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(360, 640),
            textScaler: TextScaler.linear(scale),
          ),
          child: BackupReviewPage(
            ranchName: 'El Encino · Ejemplo',
            items: items ?? sample,
            onReview: (context, item, title) => action(item),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('review does not shift the next row and cannot submit twice', (
    t,
  ) async {
    final pending = Completer<BackupOutcome?>();
    var calls = 0;
    await open(t, (item) {
      calls++;
      return pending.future;
    });
    final row = find.textContaining('Ficha ·');
    final photo = find.textContaining('Fotografía ·');
    final start = t.getTopLeft(photo);
    expect(photo.hitTestable(), findsOneWidget);
    expect(find.text('0 de 3 revisados'), findsOneWidget);
    await t.tap(row);
    await t.pump();
    await t.tap(row);
    await t.tap(photo);
    await t.pump();
    expect(t.getTopLeft(photo), start);
    expect(calls, 1);
    pending.complete((
      complete: true,
      message:
          'Registro encolado. Comprueba la confirmación en Sincronización.',
    ));
    await t.pumpAndSettle();
    expect(t.getTopLeft(photo), start);
    expect(find.text('Revisado'), findsOneWidget);
    expect(find.text('1 de 3 revisados'), findsOneWidget);
    await t.tap(row);
    expect(calls, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'cancel, stale review and partial changes leave the record available',
    (t) async {
      var count = 0;
      await open(t, (item) async {
        count++;
        if (count == 1) return null;
        if (count == 2) {
          throw StateError('Los datos cambiaron. Vuelve a revisar la copia.');
        }
        if (count == 3) return (complete: false, message: 'Parte recuperada');
        return (
          complete: true,
          message: 'La copia coincide con los datos actuales.',
        );
      });
      final row = find.textContaining('Actividad ·');
      final start = t.getTopLeft(row);
      for (final expected in [
        'Revisa primero',
        'Los datos cambiaron',
        'Parte recuperada',
        'La copia coincide',
      ]) {
        await t.tap(row);
        await t.pumpAndSettle();
        expect(find.textContaining(expected), findsOneWidget);
        expect(t.getTopLeft(row), start);
        expect(
          find.text('Revisado'),
          count == 4 ? findsOneWidget : findsNothing,
        );
      }
      expect(count, 4);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'large files keep the filter after the search field goes off screen',
    (t) async {
      final items = <BackupItem>[
        ...sample,
        for (var i = 0; i < 1000; i++)
          (kind: 'animal', id: 'a$i', data: {'tag': 'T-$i', 'name': 'Álamo'}),
      ];
      await open(t, (item) async => null, items: items, scale: 1.6);
      await t.enterText(find.byType(TextField), 'alamo');
      await t.pumpAndSettle();
      expect(find.textContaining('Niebla'), findsNothing);
      expect(find.byType(ListTile).evaluate().length, lessThan(25));
      final list = t.widget<ListView>(find.byType(ListView)).controller!;
      list.jumpTo(3000);
      await t.pumpAndSettle();
      list.jumpTo(0);
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'alamo',
      );
      await t.tap(find.byTooltip('Limpiar búsqueda'));
      await t.pumpAndSettle();
      expect(find.textContaining('Niebla'), findsWidgets);
      await t.enterText(find.byType(TextField), 'nada');
      await t.pumpAndSettle();
      expect(find.text('No hay coincidencias en la copia.'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
