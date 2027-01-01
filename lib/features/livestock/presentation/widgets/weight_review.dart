import 'package:material_ui/material_ui.dart';

import '../../domain/inventory.dart';

int? ageMonths(Map fields, DateTime now) {
  final estimated = fields['estimatedAge'];
  final birth = DateTime.tryParse(fields['birthDate']?.toString() ?? '');
  final recorded = estimated is Map
      ? DateTime.tryParse(estimated['recordedAt']?.toString() ?? '')
      : null;
  final base = birth ?? recorded;
  final initial = birth != null
      ? 0
      : int.tryParse(
          (estimated is Map ? estimated['monthsAtRecord'] : estimated)
                  ?.toString() ??
              '',
        );
  if (initial == null || initial < 0) return null;
  if (base == null) return initial;
  return initial +
      (now.year - base.year) * 12 +
      now.month -
      base.month -
      (now.day < base.day ? 1 : 0);
}

({double min, double max, int count})? referenceRange(
  List<InventoryAnimal> animals,
  int? age,
  DateTime now,
) {
  if (age == null || age < 0) return null;
  final values = <double>[];
  for (final a in animals) {
    final months = ageMonths(a.fields, now), weight = a.latestWeight?.weight;
    if (a.active &&
        months != null &&
        weight != null &&
        (months - age).abs() <= 3) {
      values.add(weight);
    }
  }
  if (values.length < 4) return null;
  values.sort();
  final q1 = values[((values.length - 1) * .25).floor()],
      q3 = values[((values.length - 1) * .75).floor()];
  return (
    min: (q1 - 20).clamp(0, double.infinity).toDouble(),
    max: q3 + 20,
    count: values.length,
  );
}

Future<bool> confirmWeight(
  BuildContext context,
  InventorySnapshot snapshot,
  Map fields,
  double weight,
  String day, {
  InventoryAnimal? animal,
  bool journey = false,
}) async {
  final now = DateTime.now();
  final range = referenceRange(snapshot.animals, ageMonths(fields, now), now);
  final unusual = range != null && (weight < range.min || weight > range.max);
  final date = DateTime.tryParse(day);
  final previous = animal?.events
      .where(
        (e) =>
            e.type == 'weight' &&
            e.weight != null &&
            e.date != null &&
            (!journey || date == null || e.date!.isBefore(date)),
      )
      .firstOrNull;
  if (!unusual && previous == null) return true;
  final messages = <String>[];
  if (previous != null) {
    final change = weight - previous.weight!;
    messages.add(
      '${change >= 0 ? '+' : ''}${change.toStringAsFixed(1)} kg frente a la pesada de ${previous.weight} kg.',
    );
    final days = date?.difference(previous.date!).inDays ?? 0;
    messages.add(
      days > 0
          ? 'Ganancia media diaria de ${(change / days).toStringAsFixed(2)} kg en $days días.'
          : 'La fecha no es posterior a la última pesada.',
    );
  }
  if (unusual) {
    messages.add(
      'Fuera del intervalo de ${range.min.toStringAsFixed(1)} a ${range.max.toStringAsFixed(1)} kg calculado con ${range.count} animales de edad similar de este rancho. Comprueba la lectura.',
    );
  }
  if (!unusual) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(messages.join(' '))));
    return true;
  }
  return await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('¿Confirmar $weight kg?'),
          content: Text(messages.join('\n\n')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Revisar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Confirmar'),
            ),
          ],
        ),
      ) ??
      false;
}
