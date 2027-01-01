import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../domain/animal_registration.dart';
import '../../domain/event_draft.dart';
import '../../domain/animal_photos.dart';

class InitialRecords extends StatefulWidget {
  const InitialRecords({
    super.key,
    required this.busy,
    required this.seed,
    required this.onChanged,
  });
  final Map<String, String> seed;
  final VoidCallback onChanged;
  final bool busy;
  @override
  State<InitialRecords> createState() => InitialRecordsState();
}

class InitialRecordsState extends State<InitialRecords> {
  @override
  void initState() {
    super.initState();
    for (final e in fields.entries) {
      e.value.text = widget.seed['initial.${e.key}'] ?? '';
      e.value.addListener(widget.onChanged);
    }
  }

  final photos = <InitialPhoto>[];
  final fields = {
    for (final id in [
      'bathDate',
      'weightDate',
      'weight',
      'vaccineDate',
      'vaccine',
      'dewormDate',
      'deworm',
      'note',
    ])
      id: TextEditingController(),
  };
  final format = DateFormat('yyyy-MM-dd');
  String get today => format.format(DateTime.now());
  String value(String id) => fields[id]!.text.trim();
  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  List<EventDraft> events() {
    final result = <EventDraft>[];
    for (final type in ['bath', 'weight', 'vaccine', 'deworm', 'note']) {
      final date = type == 'note' ? '' : value('${type}Date');
      final text = type == 'bath' ? '' : value(type);
      if (date.isEmpty && text.isEmpty) continue;
      if (type != 'bath' && text.isEmpty) {
        throw StateError(
          'Falta completar ${eventTypes[type]} en registros iniciales.',
        );
      }
      final draft = EventDraft(
        id: const Uuid().v4(),
        type: type,
        date: date.isEmpty ? today : date,
        product: ['vaccine', 'deworm'].contains(type) ? text : '',
        weight: type == 'weight'
            ? double.tryParse(text.replaceAll(',', '.'))
            : null,
        notes: type == 'note' ? text : '',
      );
      draft.validate();
      result.add(draft);
    }
    return result;
  }

  Future<void> pick(bool camera) async {
    try {
      final picker = ImagePicker();
      final files = camera
          ? [await picker.pickImage(source: ImageSource.camera)]
                .whereType<XFile>()
          : await picker.pickMultiImage();
      final additions = <InitialPhoto>[];
      var size = photos.fold<int>(0, (v, p) => v + p.bytes.length);
      for (final file in files) {
        final length = await file.length();
        size += length;
        if (length > 10 * 1024 * 1024 || size > 24 * 1024 * 1024) {
          throw StateError(
            'Hasta 10 MB por imagen y 24 MB por alta. Puedes añadir más desde la galería.',
          );
        }
        final data = await file.readAsBytes();
        if (imageMime(data) == null) {
          throw StateError('Elige imágenes JPEG, PNG o WebP.');
        }
        additions.add((id: const Uuid().v4(), name: file.name, bytes: data));
      }
      if (mounted) setState(() => photos.addAll(additions));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is StateError
                  ? e.message
                  : 'No se pudo abrir la cámara o galería. Revisa el permiso.',
            ),
          ),
        );
      }
    }
  }

  Widget input(String id, String label) {
    final date = id.endsWith('Date');
    final weight = id == 'weight';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: TextField(
        controller: fields[id],
        enabled: !widget.busy,
        maxLength: date
            ? 10
            : weight
            ? 12
            : id == 'note'
            ? 2000
            : 120,
        maxLines: id == 'note' ? 3 : 1,
        keyboardType: weight
            ? const TextInputType.numberWithOptions(decimal: true)
            : date
            ? TextInputType.datetime
            : null,
        decoration: InputDecoration(
          labelText: label,
          counterText: '',
          border: const OutlineInputBorder(),
          hintText: date ? 'AAAA-MM-DD' : null,
          suffixIcon: !date
              ? null
              : IconButton(
                  icon: const Icon(Icons.calendar_month),
                  tooltip: 'Elegir fecha',
                  onPressed: widget.busy
                      ? null
                      : () async {
                          final selected = await showDatePicker(
                            context: context,
                            firstDate: DateTime(1900),
                            lastDate: DateTime.now(),
                          );
                          if (selected != null && mounted) {
                            fields[id]!.text = format.format(selected);
                          }
                        },
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    maintainState: true,
    title: const Text('Registros iniciales'),
    subtitle: const Text('Peso, sanidad, notas y fotos'),
    children: [
      const Text(
        'Si no eliges fecha para un peso o producto, se registrará hoy.',
      ),
      input('weight', 'Peso (kg)'),
      Wrap(
        spacing: 8,
        children: [
          for (final step in [-1, 1, 5])
            ActionChip(
              label: Text(step > 0 ? '+$step' : '$step'),
              onPressed: widget.busy
                  ? null
                  : () {
                      final number =
                          double.tryParse(
                            value('weight').replaceAll(',', '.'),
                          ) ??
                          0;
                      fields['weight']!.text = (number + step)
                          .clamp(0, 100000)
                          .toStringAsFixed(1);
                    },
            ),
        ],
      ),
      input('weightDate', 'Fecha de pesada'),
      input('bathDate', 'Fecha de baño'),
      input('vaccine', 'Vacuna'),
      input('vaccineDate', 'Fecha de vacuna'),
      input('deworm', 'Desparasitante'),
      input('dewormDate', 'Fecha de desparasitación'),
      input('note', 'Observación'),
      Wrap(
        spacing: 8,
        children: [
          TextButton.icon(
            onPressed: widget.busy ? null : () => pick(true),
            icon: const Icon(Icons.photo_camera),
            label: const Text('Cámara'),
          ),
          TextButton.icon(
            onPressed: widget.busy ? null : () => pick(false),
            icon: const Icon(Icons.photo_library),
            label: const Text('Galería'),
          ),
        ],
      ),
      for (final p in photos)
        ListTile(
          leading: Image.memory(
            p.bytes,
            cacheWidth: 100,
            width: 48,
            height: 48,
            fit: BoxFit.cover,
            errorBuilder: (_, e, s) => const Icon(Icons.broken_image),
          ),
          title: Text(p.name, overflow: TextOverflow.ellipsis),
          subtitle: p == photos.first ? const Text('Principal') : null,
          onTap: widget.busy
              ? null
              : () => setState(() {
                  photos.remove(p);
                  photos.insert(0, p);
                }),
          trailing: IconButton(
            tooltip: 'Quitar',
            onPressed: widget.busy
                ? null
                : () => setState(() => photos.remove(p)),
            icon: const Icon(Icons.close),
          ),
        ),
    ],
  );
}
