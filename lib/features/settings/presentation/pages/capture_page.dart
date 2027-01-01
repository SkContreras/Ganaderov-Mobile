import 'package:material_ui/material_ui.dart';

import '../../../livestock/domain/capture_preferences.dart';
import '../../../livestock/domain/inventory.dart';

class CapturePage extends StatefulWidget {
  const CapturePage({super.key, required this.inventory});
  final InventoryRepository inventory;
  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  LocalRanchSettings? storage;
  Map<String, dynamic>? values;
  String? error;
  bool busy = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final snapshot = await widget.inventory.load();
      if (snapshot.status != 'active') {
        throw StateError('Selecciona un rancho activo.');
      }
      storage = LocalRanchSettings(snapshot);
      values = await storage!.preferences();
    } catch (_) {
      error =
          'No se pudieron abrir tus preferencias. Revisa el acceso al rancho.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await storage!.write('capture', values!);
      if (values!['draft'] != true) await storage!.write('draft', {});
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = 'No se pudieron guardar tus preferencias.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Captura en campo')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (busy) const LinearProgressIndicator(),
          if (values != null) ...[
            Text(
              storage!.snapshot.ranchName,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const Text(
              'Solo para tu cuenta y este rancho en este dispositivo. No se reutilizan pesos, tratamientos ni fechas de nacimiento.',
            ),
            for (final e in captureOptions.entries)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(e.value),
                value: values![e.key] == true,
                onChanged: busy
                    ? null
                    : (v) => setState(() => values![e.key] = v),
              ),
            const Divider(),
            for (final e in captureDefaults.entries)
              TextFormField(
                initialValue: values!['defaults'][e.key]?.toString(),
                enabled: !busy,
                maxLength: e.key == 'prefix' ? 40 : 100,
                decoration: InputDecoration(labelText: e.value),
                onChanged: (v) => values!['defaults'][e.key] = v.trim(),
              ),
            FilledButton(
              onPressed: busy ? null : save,
              child: const Text('Guardar preferencias'),
            ),
          ],
          if (error != null) Text(error!),
        ],
      ),
    ),
  );
}
