import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../livestock/data/supabase_inventory_repository.dart';
import '../../../livestock/domain/inventory.dart';
import '../../../livestock/domain/animal_form_config.dart';
import '../../domain/ranch_backup.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.repository});
  final SupabaseInventoryRepository repository;
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  bool busy = false;
  String message = '', query = '';
  InventorySnapshot? scope;
  List<BackupItem> items = [];
  BackupIndex index = BackupIndex([]);
  final done = <BackupItem>{};
  SupabaseInventoryRepository get repo => widget.repository;
  Future<void> run(Future<String> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      message = await action();
    } on StateError catch (e) {
      message = e.message;
    } on FormatException {
      message =
          'Elige una copia JSON válida de Ganaderov (versión 1, hasta 64 MB).';
    } catch (_) {
      message = 'No se pudo completar. Revisa el archivo, la conexión y los permisos del rancho.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String> export() async {
    final s = await repo.load();
    final bytes = await repo.exportBackup(s);
    if (!mounted || repo.client.auth.currentUser?.id != s.userId) return '';
    final path = await FilePicker.saveFile(
      fileName:
          'ganadero-copia-${DateTime.now().toIso8601String().split('T').first}.json',
      bytes: bytes,
      mimeType: 'application/json',
    );
    return path == null ? '' : 'Copia guardada · ${s.animals.length} animales.';
  }

  Future<String> open() async {
    final s = await repo.load();
    checkBackupOwner(s);
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (file == null) return '';
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.readAsByteStream()) {
      if (bytes.length + chunk.length > backupLimit) {
        throw StateError('La copia supera 64 MB.');
      }
      bytes.add(chunk);
    }
    if (!mounted || repo.client.auth.currentUser?.id != s.userId) return '';
    items = parseBackup(bytes.takeBytes(), s, repo.project);
    index = BackupIndex(items);
    done.clear();
    scope = s;
    query = '';
    return '${items.length} registros para revisar en ${s.ranchName}. No se ha aplicado ningún cambio.';
  }

  Future<String> review(BackupItem item) async {
    final s = await repo.load();
    if (s.userId != scope?.userId || s.ownerId != scope?.ownerId) {
      throw StateError('La cuenta o el rancho cambió.');
    }
    final result = await repo.inspectBackup(s, item);
    if (!mounted) return '';
    if (result.steps.isEmpty) {
      done.add(item);
      return 'La copia coincide con los datos actuales.';
    }
    var reason = '';
    const pretty = JsonEncoder.withIndent('  ');
    final options = result.selectable;
    final chosen = options.keys.toSet();
    final config = AnimalFormConfig(s.config);
    final requiresReason = result.steps.any((e) => e.action == 'event.update');
    final labels = {
      for (final f in animalFields) f.id: config.label(f),
      'date': 'Fecha',
      'weight': 'Peso en kg',
      'product': 'Producto',
      'notes': 'Observaciones',
    };
    const actions = {
      'animal.create': 'Registrar animal',
      'animal.update': 'Actualizar ficha',
      'animal.archive': 'Archivar ficha',
      'animal.restore': 'Reactivar ficha',
      'animal.target.update': 'Cambiar meta de peso',
      'event.create': 'Añadir registro',
      'event.update': 'Corregir registro',
      'forecast.create': 'Crear pronóstico',
      'photo.create': 'Recuperar original',
      'photo.primary': 'Elegir foto principal',
      'photo.crop': 'Restaurar encuadre',
      'journey.create': 'Crear jornada',
      'journey.add_animals': 'Agregar animales',
      'journey.attend': 'Recuperar asistencia',
      'journey.finish': 'Cerrar jornada',
      'journey.resume': 'Reanudar jornada',
      'config.update': 'Recuperar configuración del rancho',
    };
    String display(dynamic value) => switch (value) {
      null || '' => 'Sin dato',
      true => 'Sí',
      false => 'No',
      Map() || List() => pretty.convert(value),
      _ => value.toString(),
    };
    final approved = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text('Recuperar en ${s.ranchName}'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(index.title(item)),
              const Divider(),
              if (options.isNotEmpty) ...[
                const Text(
                  'Marca los cambios que quieres aplicar. Los demás datos se conservarán.',
                ),
                for (final entry in options.entries)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(labels[entry.key] ?? entry.key),
                    subtitle: Text(
                      'Actual · ${display(result.remote['data'][entry.key == 'product' ? 'label' : entry.key])}\nCopia · ${display(entry.value)}',
                    ),
                    value: chosen.contains(entry.key),
                    onChanged: (yes) => setDialogState(() {
                      if (yes == true) {
                        chosen.add(entry.key);
                      } else {
                        chosen.remove(entry.key);
                      }
                    }),
                  ),
              ] else ...[
                if (result.remote['data'] != null)
                  ExpansionTile(
                    title: const Text('Datos actuales'),
                    tilePadding: EdgeInsets.zero,
                    children: [
                      SelectableText(pretty.convert(result.remote['data'])),
                    ],
                  ),
                for (final step in result.steps) ...[
                  Text(
                    actions[step.action] ?? step.action,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  SelectableText(pretty.convert(step.changes)),
                ],
              ],
              if (item.kind == 'photo' && result.remote['data'] == null)
                Image.memory(
                  originalBytes(item.data),
                  cacheWidth: 400,
                  errorBuilder: (_, e, s) => const Text('Imagen no disponible'),
                ),
              if (item.kind == 'forecast')
                const Text(
                  'Se recuperan los datos de partida. El servidor calcula la evaluación.',
                ),
              if (requiresReason)
                TextField(
                  onChanged: (v) => setDialogState(() => reason = v),
                  decoration: const InputDecoration(
                    labelText: 'Motivo de la corrección',
                  ),
                  maxLength: 500,
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed:
                  (options.isNotEmpty && chosen.isEmpty) ||
                      (requiresReason && reason.trim().isEmpty)
                  ? null
                  : () => Navigator.pop(c, true),
              child: const Text('Aplicar cambios'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || approved != true) return '';
    await repo.restoreItem(
      s,
      result,
      reason,
      fields: options.isEmpty ? null : chosen,
    );
    if (chosen.length == options.length) done.add(item);
    return 'Registro encolado. Comprueba la confirmación en Sincronización.';
  }

  @override
  Widget build(BuildContext context) {
    final filtered = index.search(query);
    return Scaffold(
      appBar: AppBar(title: const Text('Copias de seguridad')),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: filtered.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'La copia JSON contiene fichas, historial, fotos originales, jornadas, pronósticos y configuración. Guárdala en un lugar privado. El archivo no está cifrado.',
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: busy ? null : () => run(export),
                    icon: const Icon(Icons.file_download_outlined),
                    label: const Text('Exportar copia'),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => run(open),
                    icon: const Icon(Icons.file_upload_outlined),
                    label: const Text('Revisar copia JSON'),
                  ),
                  const Text(
                    'Solo el propietario puede importar. Revisa cada cambio antes de enviarlo. Las bajas eliminadas no se aplican y las asistencias se recuperan desde su jornada.',
                  ),
                  if (busy) const LinearProgressIndicator(),
                  if (message.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        message,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  if (items.isNotEmpty)
                    TextField(
                      key: ObjectKey(items),
                      onChanged: (v) =>
                          setState(() => query = v.trim().toLowerCase()),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: 'Buscar por arete o actividad',
                      ),
                    ),
                  if (items.isNotEmpty && filtered.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 16),
                      child: Text('No hay coincidencias en la copia.'),
                    ),
                ],
              );
            }
            final item = filtered[i - 1];
            return ListTile(
              title: Text(index.title(item)),
              subtitle: done.contains(item) ? const Text('Revisado') : null,
              trailing: Icon(
                done.contains(item) ? Icons.check : Icons.chevron_right,
              ),
              onTap: busy || done.contains(item)
                  ? null
                  : () => run(() => review(item)),
            );
          },
        ),
      ),
    );
  }
}
