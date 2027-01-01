import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ganaderov/features/analysis/domain/productive_analysis.dart';
import 'package:ganaderov/features/analysis/presentation/pages/analysis_page.dart';
import 'package:ganaderov/features/auth/domain/auth_gateway.dart';
import 'package:ganaderov/features/livestock/domain/animal_registration.dart';
import 'package:ganaderov/features/livestock/domain/event_draft.dart';
import 'package:ganaderov/features/livestock/domain/inventory.dart';
import 'package:ganaderov/features/livestock/presentation/pages/animal_editor.dart';
import 'package:ganaderov/features/settings/presentation/pages/account_page.dart';

import 'package:ganaderov/app.dart';
import 'package:ganaderov/features/livestock/presentation/widgets/animal_selector.dart';
import 'package:ganaderov/features/journeys/domain/journey.dart';
import 'package:ganaderov/features/analysis/presentation/widgets/growth_chart.dart';
import 'package:ganaderov/features/settings/domain/animal_configuration.dart';

import 'widget_test.dart' show FakeAuth, FakeRanch, FakeDashboard;

class _Repo
    implements
        AnimalWriter,
        AnimalRegistration,
        InventoryRepository,
        AnalysisPreferences {
  List<EventDraft>? saved;
  Map<String, dynamic>? fields;
  @override
  Future<InventorySnapshot> load() async => const InventorySnapshot(
    status: 'active',
    role: 'owner',
    offlineWritesEnabled: true,
    ranchName: 'Norte',
  );
  @override
  Future<void> saveAnimal(
    InventorySnapshot s,
    String? id,
    Map<String, dynamic> changes, {
    String? operationId,
    String? createId,
  }) async => fail('Expected atomic registration');
  @override
  Future<void> registerAnimal(
    InventorySnapshot s,
    String id,
    String operation,
    Map<String, dynamic> fields,
    List<EventDraft> events,
    List<InitialPhoto> photos,
  ) async {
    this.fields = fields;
    saved = events;
  }

  @override
  Future<List<PriceQuote>> quotes(InventorySnapshot s) async => [
    const PriceQuote(
      id: 'q',
      category: 'Becerro',
      date: '2026-01-01',
      minimum: 30,
      average: 40,
      maximum: 50,
      nextAverage: 35,
      nextThreshold: 225,
    ),
  ];
  @override
  Future<void> saveQuote(InventorySnapshot snapshot, PriceQuote quote) async {}
  @override
  Future<void> deleteQuote(InventorySnapshot snapshot, String id) async {}
}

class _CatalogRepo extends _Repo
    implements RanchConfigurationWriter, OfflineInventory {
  Map<String, dynamic> config = {};
  String owner = 'owner';
  @override
  bool get supportsConfiguration => true;
  @override
  bool get supportsOfflineInventory => true;
  @override
  Future<InventorySnapshot> prepareOfflineInventory(
    InventorySnapshot snapshot,
  ) => load();
  @override
  Future<InventorySnapshot> load() async => InventorySnapshot(
    status: 'active',
    role: 'owner',
    offlineWritesEnabled: true,
    config: config,
    ownerId: owner,
    ranchName: 'El Encino',
    records: const [
      {
        'animal_id': 'a',
        'payload': {
          'animal': {
            'id': 'a',
            'name': 'Estero',
            'tag': 'T-2027',
            'sex': 'Macho',
            'status': 'Activo',
            'birthDate': '2024-06-29',
            'createdAt': '2024-06-29T02:30:00Z',
          },
        },
      },
    ],
  );
  @override
  Future<InventorySnapshot> refreshLocalInventory(InventorySnapshot s) =>
      load();
  @override
  Future<void> saveConfiguration(
    InventorySnapshot snapshot,
    Map<String, dynamic> config, {
    String? operationId,
  }) async {
    this.config = config;
  }
}

class _JourneyRepo extends _CatalogRepo
    implements JourneyRepository, ExtendedJourneyRepository, JourneyQueue {
  double? weight;
  @override
  bool get supportsOfflineJourneys => true;
  @override
  bool get supportsJourneyResume => true;
  @override
  Future<List<Journey>> journeys(InventorySnapshot s) async => [
    Journey('j', '1', {
      'type': 'weight',
      'date': '2026-07-01',
      'status': 'in_progress',
      'roster': [
        {
          'id': 'a',
          'tag': 'T-2027',
          'name': 'Estero',
          'attended': weight != null,
          'weight': weight,
        },
      ],
    }),
    const Journey('past', '1', {
      'type': 'bath',
      'date': '2026-06-01',
      'status': 'completed',
      'roster': [],
    }),
  ];
  @override
  Future<void> attendJourney(
    InventorySnapshot s,
    Journey j,
    String id,
    double? kg,
  ) async {
    expect(id, 'a');
    weight = kg;
  }

  @override
  Future<List<Journey>> refreshLocalJourneys(InventorySnapshot s) =>
      journeys(s);
  @override
  Future<Map<String, Set<String>>> pendingAttendance(
    InventorySnapshot s,
  ) async => {
    if (weight != null) 'j': {'a'},
  };
  @override
  Future<Set<String>> pendingJourneyAnimals(
    InventorySnapshot s,
    String id,
  ) async => fail('use batched attendance');
  @override
  Future<void> createJourney(
    InventorySnapshot s,
    String id,
    String type,
    String date,
    String product,
    String dose,
    String notes,
    Set<String> animals,
  ) async => fail('unexpected creation');
  @override
  Future<void> createCustomJourney(
    InventorySnapshot s,
    String id,
    String type,
    String date,
    String product,
    String dose,
    String notes,
    Set<String> animals,
  ) async => fail('unexpected custom creation');
  @override
  Future<void> addJourneyAnimals(
    InventorySnapshot s,
    Journey journey,
    Set<String> ids,
  ) async => fail('unexpected roster change');
  @override
  Future<void> finishJourney(InventorySnapshot s, Journey journey) async =>
      fail('unexpected finish');
  @override
  Future<void> resumeJourney(InventorySnapshot s, Journey journey) async =>
      fail('unexpected resume');
}

class _Account extends FakeAuth implements AccountAccess {
  int codes = 0, updates = 0;
  @override
  Future<void> sendLink(String email, {required bool confirmation}) async {}
  @override
  Future<void> requestCode() async {
    codes++;
  }

  @override
  Future<void> updateAccount({
    String? email,
    String? password,
    required String code,
  }) async {
    expect(email, 'otro@example.test');
    expect(code, '123456');
    updates++;
  }

  @override
  Future<List<({String provider, String id})>> identities() async => [
    (provider: 'google', id: 'g'),
  ];
  @override
  Future<void> link(String provider) async {}
  @override
  Future<void> unlink(String id) async => fail('Never remove last identity');
}

void main() {
  void size(WidgetTester t) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 740);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
    'selector filters a thousand animals by tag and folded label, builds visible rows and supports clearing',
    (t) async {
      size(t);
      final animals = List.generate(
        1000,
        (i) => InventoryAnimal(
          id: 'id-$i',
          fields: {
            'tag': 'R-${i.toString().padLeft(4, '0')}',
            'name': 'Animal $i',
            'sex': 'Hembra',
            'lot': 'north',
          },
          active: true,
          statusLabel: 'Activo',
          events: const [],
          optionLabels: const {
            'lot': {'north': 'Río Norte'},
          },
        ),
      );
      String selected = '';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, refresh) => AnimalSelector(
                label: 'Madre',
                animals: animals,
                value: selected,
                onChanged: (s) => refresh(() => selected = s),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('Sin seleccionar'));
      expect(find.byType(ListTile).evaluate().length, lessThan(30));
      await t.enterText(find.byType(TextField), 'rio r-0999');
      await t.pumpAndSettle();
      expect(find.text('1 resultado'), findsOneWidget);
      await tap(t, find.text('R-0999 · Animal 999'));
      expect(selected, 'id-999');
      await tap(t, find.text('R-0999 · Animal 999'));
      await tap(t, find.text('Sin seleccionar'));
      expect(selected, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'journey keeps the measured weight visible offline and Android Back returns to the list',
    (t) async {
      size(t);
      final repo = _JourneyRepo();
      await t.pumpWidget(
        GanaderovApp(
          auth: FakeAuth()..active = true,
          dashboardRepository: FakeDashboard(),
          inventoryRepository: repo,
          ranchRepository: FakeRanch(),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('Jornadas'));
      expect(find.text('Historial de jornadas'), findsOneWidget);
      await tap(t, find.text('Pesaje'));
      expect(find.text('01/07/2026'), findsOneWidget);
      await tap(t, find.text('Pesar'));
      await t.enterText(find.widgetWithText(TextField, 'Peso (kg)'), '267,5');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(repo.weight, 267.5);
      expect(find.text('267.5 kg · Sin confirmar'), findsOneWidget);
      expect(find.text('1 asistencia por confirmar'), findsOneWidget);
      expect(find.text('Pesar'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Nueva jornada'), findsOneWidget);
      expect(find.text('Historial de jornadas'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'chart distinguishes measurements, baseline and projected weight on a narrow phone',
    (t) async {
      size(t);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GrowthChart(
              history: [
                WeightPoint(DateTime.utc(2026, 11, 1), 180, 1),
                WeightPoint(DateTime.utc(2026, 12, 1), 210, 1),
              ],
              baseline: WeightPoint(DateTime(2026, 12, 1), 210, 0),
              forecast: WeightPoint(DateTime.utc(2026, 12, 31), 240, 0),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Estimación · 31/12/2026 · 240.0 kg'), findsOneWidget);
      final area = find.descendant(
        of: find.byType(GrowthChart),
        matching: find.byType(GestureDetector),
      );
      await t.tapAt(t.getBottomLeft(area) + const Offset(50, -42));
      await t.pumpAndSettle();
      expect(find.text('Pesaje · 01/11/2026 · 180.0 kg'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'the editor uses the whole phone, shows required fields and returns to the active tab',
    (t) async {
      size(t);
      final repo = _Repo();
      await t.pumpWidget(
        GanaderovApp(
          auth: FakeAuth()..active = true,
          dashboardRepository: FakeDashboard(),
          inventoryRepository: repo,
          ranchRepository: FakeRanch(),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('Ganado'));
      await tap(t, find.text('Registrar animal'));
      expect(find.byType(AnimalEditor), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(AppBar), findsOneWidget);
      await tap(t, find.text('Guardar animal'));
      expect(find.text('Campo obligatorio'), findsWidgets);
      expect(repo.fields, isNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Inventario de ganado'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'two overlapping refreshes keep the open animal only for the same ranch',
    (t) async {
      size(t);
      final repo = _CatalogRepo(), ranch = FakeRanch();
      await t.pumpWidget(
        GanaderovApp(
          auth: FakeAuth()..active = true,
          dashboardRepository: FakeDashboard(),
          inventoryRepository: repo,
          ranchRepository: ranch,
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('Ganado'));
      await tap(t, find.text('Estero'));
      expect(find.text('Volver al inventario'), findsOneWidget);
      ranch.invalidate();
      ranch.invalidate();
      await t.pumpAndSettle();
      expect(find.text('Volver al inventario'), findsOneWidget);
      expect(find.text('29/06/2024'), findsOneWidget);
      expect(find.textContaining('T02:30:00Z'), findsNothing);
      repo.owner = 'other';
      ranch.invalidate();
      await t.pumpAndSettle();
      expect(find.text('Volver al inventario'), findsNothing);
      expect(find.text('Inventario de ganado'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'a new breed is added once to the ranch and selected by ID without losing the form',
    (t) async {
      size(t);
      final repo = _CatalogRepo();
      await t.pumpWidget(
        MaterialApp(
          home: AnimalEditor(
            snapshot: await repo.load(),
            writer: repo,
            seed: const {'tag': 'A-10', 'sex': 'Macho'},
          ),
        ),
      );
      await t.pumpAndSettle();
      for (final label in ['Charolais', 'charolais']) {
        await tap(t, find.byTooltip('Añadir opción de raza'));
        final input = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await t.enterText(input, label);
        await tap(t, find.text('Añadir'));
        expect(find.text('Charolais'), findsWidgets);
      }
      final breed = (repo.config['lists']['breed'] as List).single;
      expect(breed['label'], 'Charolais');
      expect(breed['value'], startsWith('breed-'));
      await tap(t, find.text('Guardar animal'));
      expect(repo.fields?['tag'], 'A-10');
      expect(repo.fields?['breed'], breed['value']);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'new animal on a narrow screen submits multiple records as one capture',
    (t) async {
      size(t);
      final repo = _Repo(), s = await repo.load();
      await t.pumpWidget(
        MaterialApp(
          home: AnimalEditor(
            snapshot: s,
            writer: repo,
            seed: const {'tag': '001', 'sex': 'Macho'},
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('Registros iniciales'));
      await t.enterText(find.widgetWithText(TextField, 'Peso (kg)'), '245,5');
      await t.enterText(find.widgetWithText(TextField, 'Vacuna'), 'Producto');
      await tap(t, find.text('Guardar animal'));
      expect(repo.fields?['tag'], '001');
      expect(repo.saved?.length, 2);
      expect(repo.saved?.first.weight, 245.5);
      expect(repo.saved?.last.product, 'Producto');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'account requires code, preserves the last method and updates only on explicit confirmation',
    (t) async {
      size(t);
      final auth = _Account()..active = true;
      await t.pumpWidget(MaterialApp(home: AccountPage(auth: auth)));
      await t.pumpAndSettle();
      expect(find.byTooltip('Desvincular'), findsNothing);
      await tap(t, find.text('Cambiar correo'));
      await t.enterText(find.byType(TextField), 'otro@example.test');
      await tap(t, find.text('Solicitar código'));
      expect(auth.codes, 1);
      expect(auth.updates, 0);
      await t.enterText(find.byType(TextField).last, '123456');
      await tap(t, find.text('Confirmar'));
      expect(auth.updates, 1);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'quote valuation respects threshold and preserves entries during refresh',
    (t) async {
      size(t);
      final auth = FakeAuth()..active = true;
      final changes = ValueNotifier(0);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnalysisPage(
              repository: _Repo(),
              auth: auth,
              changes: changes,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('Seleccionar cotización').first);
      await tap(t, find.textContaining('Becerro').last);
      await tap(t, find.text('Aplicar al escenario de venta'));
      await t.enterText(
        find.widgetWithText(TextField, 'Peso base (kg)'),
        '200',
      );
      await t.enterText(find.widgetWithText(TextField, 'GMD (kg/día)'), '1');
      await t.pumpAndSettle();
      changes.value++;
      await t.pumpAndSettle();
      expect(find.textContaining('Esperar genera más valor'), findsOneWidget);
      expect(find.textContaining('8,050'), findsWidgets);
      expect(find.textContaining('230.0 kg'), findsWidgets);
      await tap(t, find.text('15 días'));
      expect(find.textContaining('215.0 kg'), findsWidgets);
      expect(find.textContaining('8,600'), findsWidgets);
      await t.enterText(find.widgetWithText(TextField, 'Plazo (días)'), '0');
      await t.pumpAndSettle();
      expect(
        find.textContaining('Ambas opciones dan el mismo resultado'),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    },
  );
}
