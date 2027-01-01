import 'package:material_ui/material_ui.dart';

import 'dart:async';

import '../../domain/capture_preferences.dart';
import '../../../settings/domain/animal_configuration.dart';

import 'package:intl/intl.dart';

import '../widgets/tag_scanner.dart';
import '../widgets/animal_selector.dart';
import '../widgets/initial_records.dart';
import '../widgets/weight_review.dart';
import '../../domain/animal_registration.dart';

import '../../domain/inventory.dart';
import '../../domain/animal_form_config.dart';

import 'package:uuid/uuid.dart';

import '../../../../core/sync/manual_resolution.dart';

class AnimalEditor extends StatefulWidget {
  const AnimalEditor({
    super.key,
    required this.snapshot,
    required this.writer,
    this.animal,
    this.onRepeat,
    this.seed = const {},
    this.preferences = const {},
  });
  final InventorySnapshot snapshot;
  final AnimalWriter writer;
  final ValueChanged<Map<String, String>>? onRepeat;
  final Map<String, String> seed;
  final Map<String, dynamic> preferences;
  final InventoryAnimal? animal;
  @override
  State<AnimalEditor> createState() => _AnimalEditorState();
}

class _AnimalEditorState extends State<AnimalEditor> {
  Timer? _draftTimer;
  bool _saved = false, _changed = false;
  Map<String, String> _latestDraft = {};
  Future<void> _pending = Future.value();
  Future<void> _writeDraft(Map<String, String> data) {
    final storage = LocalRanchSettings(_snapshot);
    return _pending = _pending
        .then((_) => storage.write('draft', data))
        .catchError((Object _) {
          if (mounted) {
            setState(() => _error = 'No se pudo guardar el borrador local.');
          }
        });
  }

  Map<String, String> _draft() => {
    for (final key in _controls.keys) key: value(key),
    if (_initial.currentState != null)
      for (final e in _initial.currentState!.fields.entries)
        'initial.${e.key}': e.value.text,
  };
  void _scheduleDraft() {
    if (widget.animal != null ||
        widget.preferences['draft'] != true ||
        _saved) {
      return;
    }
    _changed = true;
    _latestDraft = _draft();
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) _writeDraft(_draft());
    });
  }

  final _key = GlobalKey<FormState>();
  final _initial = GlobalKey<InitialRecordsState>();
  bool get registration =>
      widget.animal == null &&
      _snapshot.offlineWritesEnabled &&
      widget.writer is AnimalRegistration;
  final _controls = <String, TextEditingController>{};
  final _operationId = const Uuid().v4(), _createId = const Uuid().v4();
  bool _busy = false;
  String? _error;
  late InventorySnapshot _snapshot = widget.snapshot;
  late List<InventoryAnimal> _candidates = _snapshot.animals
      .where((a) => a.id != widget.animal?.id)
      .toList();
  late AnimalFormConfig config = AnimalFormConfig(_snapshot.config);
  late bool _showExtra =
      widget.animal != null ||
      animalFields.any(
        (f) => !config.basic(f) && config.visible(f) && config.requiredField(f),
      );
  final _errorsKey = GlobalKey();

  Future<void> _addOption(AnimalField field) async {
    final repository = widget.writer;
    if (repository is! RanchConfigurationWriter ||
        repository is! OfflineInventory ||
        _busy) {
      return;
    }
    var label = '';
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Añadir a ${configurationLists[field.id]?.toLowerCase()}'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Esta opción se guardará en la lista compartida del rancho.',
            ),
            TextField(
              autofocus: true,
              maxLength: 80,
              onChanged: (v) => label = v.trim(),
              decoration: InputDecoration(labelText: config.label(field)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Añadir'),
          ),
        ],
      ),
    );
    if (!mounted || approved != true || label.isEmpty) return;
    setState(() => _busy = true);
    try {
      final next = editableAnimalConfiguration(config.raw);
      final entries = (next['lists'] as Map)[field.id] as List;
      final previous = entries
          .whereType<Map>()
          .where(
            (e) => e['label'].toString().toLowerCase() == label.toLowerCase(),
          )
          .firstOrNull;
      if (previous != null && previous['enabled'] != true) {
        throw StateError(
          'La opción está desactivada. Reactívala desde Ajustes.',
        );
      }
      final id =
          previous?['value'] as String? ?? '${field.id}-${const Uuid().v4()}';
      if (previous == null) {
        entries.add({'value': id, 'label': label, 'enabled': true});
        await (repository as RanchConfigurationWriter).saveConfiguration(
          _snapshot,
          next,
        );
        final latest = await (repository as OfflineInventory)
            .refreshLocalInventory(_snapshot);
        if (!mounted) return;
        if (latest.ownerId != _snapshot.ownerId ||
            latest.userId != _snapshot.userId) {
          throw StateError('Cambió la cuenta o el rancho.');
        }
        _snapshot = latest;
        _candidates = latest.animals
            .where((a) => a.id != widget.animal?.id)
            .toList();
        config = AnimalFormConfig(latest.config);
        if (!config.choices(field.id).containsKey(id)) {
          throw StateError(
            'Revisa la opción en Sincronización antes de asignarla.',
          );
        }
      }
      if (mounted) setState(() => _controls[field.id]!.text = id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is StateError
                  ? e.message
                  : 'No se pudo confirmar la opción. Revisa Ajustes.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reveal(BuildContext? target) async {
    if (target == null) return;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && target.mounted) {
      await Scrollable.ensureVisible(
        target,
        alignment: .15,
        duration: const Duration(milliseconds: 220),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    for (final f in animalFields) {
      final v = widget.animal?.fields[f.id] ?? widget.seed[f.id];
      _controls[f.id] = TextEditingController(
        text: f.kind == 'age' && v is Map
            ? (v['monthsAtRecord'] ?? '').toString()
            : v?.toString() ?? (f.id == 'status' ? 'Activo' : ''),
      );
      _controls[f.id]!.addListener(_scheduleDraft);
    }
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    if (!_saved && _changed) unawaited(_writeDraft(_latestDraft));
    for (final c in _controls.values) {
      c.dispose();
    }
    super.dispose();
  }

  String value(String id) => _controls[id]!.text.trim();
  Future<void> _save({bool repeat = false}) async {
    if (_busy || _key.currentState == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final invalid = _key.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      setState(() => _showExtra = true);
      await _reveal(invalid.first.context);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final changes = <String, dynamic>{};
      for (final f in animalFields.where(
        (f) =>
            config.visible(f) &&
            config.applies(f, value('status'), value('originType')),
      )) {
        final v = value(f.id);
        if (f.kind == 'age') {
          final old = widget.animal?.fields[f.id];
          if (v.isEmpty) {
            changes[f.id] = null;
          } else if (old is Map && old['monthsAtRecord'].toString() == v) {
            changes[f.id] = old;
          } else {
            changes[f.id] = {
              'monthsAtRecord': int.parse(v),
              'recordedAt': DateFormat('yyyy-MM-dd').format(DateTime.now()),
            };
          }
        } else if (f.kind == 'boolean') {
          changes[f.id] = v == 'true';
        } else {
          changes[f.id] = v;
        }
      }
      if (widget.animal != null) {
        changes.removeWhere(
          (key, value) =>
              sameConflictValue(widget.animal!.fields[key], value) ||
              (widget.animal!.fields[key] == null &&
                  (value == '' || value == false)),
        );
      }
      if (changes.isEmpty) {
        if (mounted) Navigator.of(context).pop(false);
        return;
      }
      if (registration) {
        final records = _initial.currentState!;
        final events = records.events();
        final weight = events.where((e) => e.type == 'weight').firstOrNull;
        if (weight != null &&
            (!await confirmWeight(
                  context,
                  _snapshot,
                  changes,
                  weight.weight!,
                  weight.date,
                ) ||
                !mounted)) {
          return;
        }
        await (widget.writer as AnimalRegistration).registerAnimal(
          _snapshot,
          _createId,
          _operationId,
          changes,
          events,
          records.photos,
        );
      } else {
        await widget.writer.saveAnimal(
          _snapshot,
          widget.animal?.id,
          changes,
          operationId: _operationId,
          createId: _createId,
        );
      }
      _saved = true;
      _draftTimer?.cancel();
      if (widget.animal == null && widget.preferences['draft'] == true) {
        await _writeDraft({});
      }
      if (mounted && repeat) {
        widget.onRepeat?.call({
          for (final id in ['tag', 'breed', 'lot', 'paddock'])
            if (value(id).isNotEmpty) id: value(id),
        });
      }
      if (mounted) Navigator.of(context).pop(true);
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message.toString());
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) await _reveal(_errorsKey.currentContext);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'No se confirmó el guardado. Actualiza el inventario antes de repetir la operación.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _input(AnimalField f) {
    final writer = widget.writer;
    if (f.kind != 'list' ||
        f.id == 'status' ||
        !configurationLists.containsKey(f.id) ||
        !_snapshot.canCaptureAnimals ||
        writer is! RanchConfigurationWriter ||
        !(writer as RanchConfigurationWriter).supportsConfiguration ||
        writer is! OfflineInventory) {
      return _field(f);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _field(f)),
        IconButton(
          tooltip: 'Añadir opción de ${config.label(f).toLowerCase()}',
          onPressed: _busy ? null : () => _addOption(f),
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }

  Widget _field(AnimalField f) {
    final c = _controls[f.id]!;
    final required =
        config.requiredField(f) &&
        !(f.id == 'estimatedAge' && value('birthDate').isNotEmpty);
    final options = config.choices(f.id);
    final select =
        f.kind == 'select' ||
        f.kind == 'boolean' ||
        (f.kind == 'list' && options.isNotEmpty);
    final label = '${config.label(f)}${required ? ' *' : ''}';
    String? validate(String? v) {
      final s = (v ?? '').trim();
      if (required && s.isEmpty) return 'Campo obligatorio';
      if (f.id == 'tag' &&
          s.isNotEmpty &&
          _snapshot.animals.any(
            (a) =>
                a.id != widget.animal?.id &&
                a.value('tag').toLowerCase() == s.toLowerCase(),
          )) {
        return 'Este arete ya está registrado';
      }
      if (f.id == 'birthDate' &&
          s.isNotEmpty &&
          DateTime.tryParse(s)?.isAfter(DateTime.now()) == true) {
        return 'La fecha de nacimiento no puede estar en el futuro';
      }
      if (f.kind == 'age' && s.isNotEmpty && value('birthDate').isNotEmpty) {
        return 'Ya hay una fecha de nacimiento';
      }
      if (f.kind == 'age' &&
          s.isNotEmpty &&
          (int.tryParse(s) == null || int.parse(s) < 0)) {
        return 'Introduce meses enteros';
      }
      if (f.kind == 'date' &&
          s.isNotEmpty &&
          (DateTime.tryParse(s)?.toIso8601String().split('T').first != s ||
              !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s))) {
        return 'Formato AAAA-MM-DD';
      }
      return null;
    }

    if (f.kind == 'parent') {
      return AnimalSelector(
        key: ValueKey(f.id),
        value: c.text,
        label: label,
        validator: validate,
        animals: _candidates,
        onChanged: _busy ? null : (v) => setState(() => c.text = v),
      );
    }
    if (select) {
      final entries = {'': 'Sin seleccionar', ...options};
      if (c.text.isNotEmpty && !entries.containsKey(c.text)) {
        entries[c.text] = '${c.text} (actual)';
      }
      return DropdownButtonFormField<String>(
        key: ValueKey((f.id, c.text)),
        initialValue: c.text,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: [
          for (final e in entries.entries)
            DropdownMenuItem(
              value: e.key,
              child: Text(e.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: _busy ? null : (v) => setState(() => c.text = v ?? ''),
        validator: validate,
      );
    }
    return TextFormField(
      controller: c,
      enabled: !_busy,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        suffixIcon: ['tag', 'officialId'].contains(f.id)
            ? IconButton(
                tooltip: 'Escanear arete',
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: _busy
                    ? null
                    : () async {
                        final tag = await scanTag(context);
                        if (mounted && tag != null) {
                          setState(() => c.text = tag);
                        }
                      },
              )
            : f.kind == 'date'
            ? IconButton(
                tooltip: 'Elegir fecha',
                icon: const Icon(Icons.calendar_month),
                onPressed: _busy
                    ? null
                    : () async {
                        final now = DateTime.now();
                        final previous = DateTime.tryParse(c.text);
                        final date = await showDatePicker(
                          context: context,
                          firstDate: DateTime(1900),
                          lastDate: now,
                          initialDate:
                              previous != null &&
                                  !previous.isAfter(now) &&
                                  previous.year >= 1900
                              ? previous
                              : now,
                        );
                        if (mounted && date != null) {
                          setState(
                            () =>
                                c.text = DateFormat('yyyy-MM-dd').format(date),
                          );
                        }
                      },
              )
            : null,
        hintText: f.kind == 'date' ? 'AAAA-MM-DD' : null,
      ),
      keyboardType: f.kind == 'age' ? TextInputType.number : TextInputType.text,
      onChanged: f.id == 'birthDate' ? (_) => setState(() {}) : null,
      validator: validate,
    );
  }

  bool _inSection(AnimalField field, bool basic) =>
      config.visible(field) &&
      config.basic(field) == basic &&
      config.applies(field, value('status'), value('originType'));

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          widget.animal == null ? 'Registrar animal' : 'Editar animal',
        ),
        automaticallyImplyLeading: !_busy,
      ),
      body: SafeArea(
        child: Form(
          key: _key,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Los campos con * son obligatorios.'),
                if (_snapshot.offlineWritesEnabled && widget.animal == null)
                  Text(
                    _snapshot.offline
                        ? 'Sin conexión. El ID se asignará al sincronizar.'
                        : 'El ID interno se asigna al confirmar el alta.',
                  ),
                const SizedBox(height: 16),
                for (final basic in [true, false])
                  if (animalFields.any((f) => _inSection(f, basic))) ...[
                    if (basic)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          'Datos básicos',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      )
                    else
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.tune),
                        title: const Text('Datos adicionales'),
                        trailing: Icon(
                          _showExtra ? Icons.expand_less : Icons.expand_more,
                        ),
                        onTap: _busy
                            ? null
                            : () => setState(() => _showExtra = !_showExtra),
                      ),
                    Visibility(
                      visible: basic || _showExtra,
                      maintainState: true,
                      child: Column(
                        children: [
                          for (final f in animalFields.where(
                            (f) => _inSection(f, basic),
                          ))
                            Padding(
                              key: ValueKey(f.id),
                              padding: const EdgeInsets.only(bottom: 14),
                              child: Theme(
                                data: Theme.of(context).copyWith(
                                  visualDensity:
                                      widget.preferences['large'] == true
                                      ? const VisualDensity(vertical: 4)
                                      : VisualDensity.standard,
                                ),
                                child: _input(f),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                if (registration)
                  InitialRecords(
                    key: _initial,
                    busy: _busy,
                    seed: widget.seed,
                    onChanged: _scheduleDraft,
                  ),
                if (_error != null)
                  Text(
                    _error!,
                    key: _errorsKey,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: Text(_busy ? 'Guardando…' : 'Guardar animal'),
                ),
                if (widget.animal == null && widget.onRepeat != null)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _save(repeat: true),
                    icon: const Icon(Icons.add),
                    label: const Text('Guardar y agregar otro'),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
