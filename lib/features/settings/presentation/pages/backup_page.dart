import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../livestock/data/supabase_inventory_repository.dart';
import '../../../livestock/domain/inventory.dart';
import '../widgets/backup_preview.dart';
import '../../domain/ranch_backup.dart';
import 'backup_review_page.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.repository});
  final SupabaseInventoryRepository repository;
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  bool busy = false;
  String message = '';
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
    final items = parseBackup(bytes.takeBytes(), s, repo.project);
    if (items.isEmpty) return 'La copia no contiene registros para revisar.';
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BackupReviewPage(
          ranchName: s.ranchName,
          items: items,
          onReview: (page, item, title) => review(page, s, item, title),
        ),
      ),
    );
    return '';
  }

  Future<BackupOutcome?> review(
    BuildContext page,
    InventorySnapshot scope,
    BackupItem item,
    String title,
  ) async {
    final s = await repo.load();
    if (s.userId != scope.userId || s.ownerId != scope.ownerId) {
      throw StateError('La cuenta o el rancho cambió.');
    }
    final result = await repo.inspectBackup(s, item);
    if (!page.mounted) return null;
    if (result.steps.isEmpty) {
      return (
        complete: true,
        message: 'La copia coincide con los datos actuales.',
      );
    }
    var reason = '';
    const pretty = JsonEncoder.withIndent('  ');
    final options = result.selectable;
    final chosen = options.keys.toSet();
    final labels = BackupLabels(s);
    final requiresReason = result.steps.any((e) => e.action == 'event.update');
    final preview = item.kind == 'photo' && result.remote['data'] == null
        ? originalBytes(item.data)
        : null;
    final approved = await showDialog<bool>(
      context: page,
      builder: (c) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text('Recuperar en ${s.ranchName}'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title),
              const Divider(),
              if (preview != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 148),
                    child: Image.memory(
                      preview,
                      fit: BoxFit.contain,
                      cacheWidth: 480,
                      semanticLabel: 'Foto de la copia',
                      errorBuilder: (_, e, s) =>
                          const Text('Imagen no disponible'),
                    ),
                  ),
                ),
              if (options.isNotEmpty) ...[
                const Text(
                  'Marca los cambios que quieres aplicar. Los demás datos se conservarán.',
                ),
                for (final entry in options.entries)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(labels.names[entry.key] ?? entry.key),
                    subtitle: Text(
                      'Actual · ${labels.value(entry.key, result.remote['data'][entry.key == 'product' ? 'label' : entry.key])}\nCopia · ${labels.value(entry.key, entry.value)}',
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
                BackupStepList(steps: result.steps, labels: labels),
              ],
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
    if (!page.mounted || approved != true) return null;
    await repo.restoreItem(
      s,
      result,
      reason,
      fields: options.isEmpty ? null : chosen,
    );
    return (
      complete: chosen.length == options.length,
      message: 'Guardado para sincronizar. Consulta el resultado en Ajustes → Sincronización.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Copias de seguridad')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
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
          ],
        ),
      ),
    );
  }
}
