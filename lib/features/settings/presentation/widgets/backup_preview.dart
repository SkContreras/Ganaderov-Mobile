import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../livestock/domain/animal_form_config.dart';
import '../../../livestock/domain/event_draft.dart';
import '../../../livestock/domain/inventory.dart';
import '../../domain/ranch_backup.dart';

/// Keep wire-format field names and UUIDs out of the main confirmation.
/// Full payloads are still available for a detailed comparison.
class BackupLabels {
  BackupLabels(InventorySnapshot snapshot)
    : config = AnimalFormConfig(snapshot.config),
      animals = {
        for (final a in snapshot.animals)
          a.id: [
            a.value('tag'),
            a.value('name'),
          ].where((s) => s.isNotEmpty).join(' · '),
      };
  final AnimalFormConfig config;
  final Map<String, String> animals;
  late final names = {
    for (final f in animalFields) f.id: config.label(f),
    'animalId': 'Animal',
    'animalIds': 'Animales',
    'type': 'Actividad',
    'date': 'Fecha',
    'weight': 'Peso',
    'product': 'Producto',
    'dose': 'Dosis',
    'notes': 'Observaciones',
    'baselineWeight': 'Peso de partida',
    'baselineDate': 'Fecha de partida',
    'gainKgPerDay': 'Ganancia diaria',
    'days': 'Plazo en días',
    'minimum': 'Peso mínimo',
    'maximum': 'Peso máximo',
    'allowIncomplete': 'Permitir cierre parcial',
    'primary': 'Foto principal',
    'mime': 'Formato',
    'cropX': 'Posición horizontal',
    'cropY': 'Posición vertical',
    'cropZoom': 'Acercamiento',
  };

  String value(String key, dynamic v) {
    if (v == null || v == '') return 'Sin dato';
    if (v is bool) return v ? 'Sí' : 'No';
    if (v is String) {
      if (['animalId', 'motherId', 'fatherId'].contains(key)) {
        return animals[v]?.isNotEmpty == true
            ? animals[v]!
            : 'Sin identificar · $v';
      }
      if (key == 'type') return eventTypes[v] ?? v;
      if (key == 'mime') return v.split('/').last.toUpperCase();
      if ((key == 'date' || key.endsWith('Date') || key == 'locationSince') &&
          validDay(v)) {
        return v.split('-').reversed.join('/');
      }
      return config.choices(key)[v] ?? v;
    }
    if (v is num) {
      if (['weight', 'baselineWeight', 'minimum', 'maximum'].contains(key)) {
        return '$v kg';
      }
      if (key == 'gainKgPerDay') return '$v kg/día';
      if (key == 'cropZoom') return '$v×';
      if (key == 'cropX' || key == 'cropY') return '$v %';
    }
    if (key == 'animalIds' && v is List) {
      final first = v.take(4).map((id) => value('animalId', id)).join(', ');
      return v.length > 4 ? '$first y ${v.length - 4} más' : first;
    }
    if (v is Map || v is List) return jsonEncode(v);
    return v.toString();
  }

  String describe(RecoveryStep step) {
    final data = step.changes;
    if (step.action == 'config.update') {
      final shared = data['config'] as Map;
      final fields = shared['fields'] as Map;
      final lists = shared['lists'] as Map;
      return 'Se reemplazará la configuración compartida del rancho. Revisa ${fields.length} campos y ${lists.length} listas antes de confirmar.';
    }
    final raw = data['fields'] is Map
        ? (data['fields'] as Map).cast<String, dynamic>()
        : data;
    final lines = <String>[];
    for (final entry in raw.entries) {
      final k = entry.key, v = entry.value;
      if (k == 'previousPrimaryId') {
        if (v != null) {
          lines.add('La foto principal anterior se conservará en la galería.');
        }
        continue;
      }
      if ((v == null || v == '') && step.action.endsWith('.create')) continue;
      final title = k == 'name' && step.action == 'photo.create'
          ? 'Archivo'
          : names[k] ?? k;
      lines.add('$title · ${value(k, v)}');
    }
    return lines.join('\n');
  }
}

class BackupStepList extends StatelessWidget {
  const BackupStepList({super.key, required this.steps, required this.labels});
  final List<RecoveryStep> steps;
  final BackupLabels labels;

  static const actions = {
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

  Widget _step(RecoveryStep step) {
    final details = labels.describe(step);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            actions[step.action] ?? step.action,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          if (details.isNotEmpty) Text(details),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (steps.length <= 6)
        for (final step in steps) _step(step)
      else ...[
        Text('${steps.length} cambios por revisar'),
        const SizedBox(height: 8),
        SizedBox(
          width: MediaQuery.sizeOf(context).width,
          height: 235,
          child: ListView.builder(
            primary: false,
            itemCount: steps.length,
            itemBuilder: (_, i) => _step(steps[i]),
          ),
        ),
      ],
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('Detalles técnicos'),
        children: [
          SizedBox(
            width: MediaQuery.sizeOf(context).width,
            height: 200,
            child: ListView.builder(
              primary: false,
              itemCount: steps.length,
              itemBuilder: (_, i) => SelectableText(
                const JsonEncoder.withIndent('  ').convert(steps[i].changes),
              ),
            ),
          ),
        ],
      ),
    ],
  );
}
