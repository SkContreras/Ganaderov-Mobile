import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'core/database/offline_store.dart';
import 'demo/field_backend.dart';
import 'features/auth/domain/auth_gateway.dart';
import 'features/livestock/data/supabase_inventory_repository.dart';
import 'features/dashboard/data/supabase_dashboard_repository.dart';
import 'features/settings/data/supabase_ranch_repository.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (appFlavor != 'demo') {
    throw StateError('Usa el paquete aislado de demostración.');
  }
  runApp(_Demo());
}

class _Demo extends StatefulWidget {
  @override
  State<_Demo> createState() => _DemoState();
}

class _DemoState extends State<_Demo> {
  late Future<Widget> startup = _start();
  Future<Widget> _start() async {
    final store = await OfflineStore.protected(provision: true);
    try {
      final backend = FieldBackend(store);
      await backend.open();
      final ranch = SupabaseRanchRepository(backend.client);
      final inventory = SupabaseInventoryRepository(
        backend.client,
        store: store,
        onSynced: ranch.invalidate,
        universalEnabled: true,
        eventRpcEnabled: true,
        journeyRpcEnabled: true,
        incrementalEnabled: true,
        project: demoProject,
      );
      await inventory.syncEvents();
      return ProviderScope(
        child: GanaderovApp(
          auth: _ExampleAccount(backend, inventory, ranch),
          dashboardRepository: SupabaseDashboardRepository(inventory),
          inventoryRepository: inventory,
          ranchRepository: ranch,
        ),
      );
    } catch (_) {
      await store.close();
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Widget>(
    future: startup,
    builder: (context, snapshot) {
      if (snapshot.hasData) return snapshot.requireData;
      if (snapshot.hasError) {
        debugPrint('Error local de demo: ${snapshot.error}');
      }
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.agriculture,
                  color: Color(0xff22684b),
                  size: 52,
                ),
                const SizedBox(height: 16),
                if (snapshot.hasError) ...[
                  const Text('No se pudo abrir el rancho de ejemplo.'),
                  FilledButton(
                    onPressed: () => setState(() => startup = _start()),
                    child: const Text('Reintentar'),
                  ),
                ] else ...[
                  const Text('Abriendo El Encino…'),
                  const SizedBox(height: 20),
                  const CircularProgressIndicator(),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _ExampleAccount extends AuthGateway implements DemoSession {
  _ExampleAccount(this.backend, this.inventory, this.ranch);
  final FieldBackend backend;
  final SupabaseInventoryRepository inventory;
  final SupabaseRanchRepository ranch;
  @override
  bool get simulatedOffline => backend.offline;
  @override
  bool switching = false;

  @override
  Future<void> switchNetwork() async {
    if (switching) return;
    switching = true;
    try {
      if (!backend.offline) {
        // Prime both caches, even when the user has only visited Home.
        final snapshot = await inventory.load();
        await inventory.journeys(snapshot);
        backend.offline = true;
        ranch.invalidate();
      } else {
        backend.offline = false;
        await inventory.syncEvents(manual: true);
      }
    } finally {
      switching = false;
      notifyListeners();
    }
  }

  @override
  bool get demo => true;
  @override
  bool get signedIn => true;
  @override
  bool get recovering => false;
  @override
  String get email => 'Andrea · Cuenta de ejemplo';
  @override
  String? get notice => null;
  Never _unavailable() =>
      throw UnsupportedError('Esta demo no usa cuentas reales.');
  @override
  Future<void> login(String email, String password) async => _unavailable();
  @override
  Future<bool> register(String email, String password) async => _unavailable();
  @override
  Future<void> recover(String email) async => _unavailable();
  @override
  Future<void> reset(String password) async => _unavailable();
  @override
  Future<void> social(bool google) async => _unavailable();
  @override
  Future<void> logout() async => _unavailable();
}
