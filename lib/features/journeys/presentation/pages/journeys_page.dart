import 'package:material_ui/material_ui.dart';

import '../../../livestock/presentation/widgets/weight_review.dart';
import '../../../livestock/presentation/widgets/tag_scanner.dart';

import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/widgets/ranch_illustration.dart';
import '../../../auth/domain/auth_gateway.dart';
import '../../../livestock/domain/inventory.dart';
import '../../../livestock/domain/event_draft.dart';
import '../../domain/journey.dart';
import '../../../livestock/domain/local_changes.dart';

class JourneysPage extends StatefulWidget {
  const JourneysPage({
    super.key,
    required this.inventory,
    required this.auth,
    required this.changes,
  });
  final InventoryRepository inventory;
  final AuthGateway auth;
  final Listenable changes;
  @override
  State<JourneysPage> createState() => _JourneysPageState();
}

class _JourneysPageState extends State<JourneysPage> {
  InventorySnapshot? _snapshot;
  List<Journey> _items = [];
  Map<String, Set<String>> _pending = {};
  ExtendedJourneyRepository? get extended =>
      repository is ExtendedJourneyRepository
      ? repository as ExtendedJourneyRepository
      : null;
  bool get offlineEnabled => extended?.supportsOfflineJourneys == true;
  bool get manager => ['owner', 'admin'].contains(_snapshot?.role);
  String? _selected;
  (String, String)? _scope;
  Set<String> _activeIds = const {};

  void _show(
    InventorySnapshot snapshot,
    List<Journey> journeys,
    Map<String, Set<String>> pending,
  ) {
    final scope = (snapshot.userId, snapshot.ownerId);
    if ((_scope != null && _scope != scope) ||
        (_selected != null && !journeys.any((j) => j.id == _selected))) {
      _selected = null;
      _search.clear();
      _query = '';
      _filter = 'all';
    }
    _scope = scope;
    _snapshot = snapshot;
    _items = journeys;
    _activeIds = {
      for (final a in snapshot.animals)
        if (a.active) a.id,
    };
    _pending = pending;
  }

  String _day(String date) {
    final parsed = DateTime.tryParse(date);
    return parsed == null ? date : DateFormat('dd/MM/yyyy').format(parsed);
  }

  String _attendanceLabel(Journey journey, Map<String, dynamic> row) {
    final pending = _pending[journey.id]?.contains(row['id']) == true;
    final weight = row['weight'];
    final attended = row['attended'] == true;
    final status = journey.type == 'weight' && attended && weight is num
        ? '${NumberFormat("0.##").format(weight)} kg'
        : attended
        ? 'Atendido'
        : 'Pendiente';
    return pending ? '$status · Sin confirmar' : status;
  }

  final _search = TextEditingController();
  String _query = '', _filter = 'all';
  bool _loading = false, _busy = false;
  String? _error;
  int _request = 0;
  JourneyRepository? get repository => widget.inventory is JourneyRepository
      ? widget.inventory as JourneyRepository
      : null;
  @override
  void initState() {
    super.initState();
    widget.auth.addListener(_changed);
    widget.changes.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    widget.auth.removeListener(_changed);
    widget.changes.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (!widget.auth.signedIn || widget.auth.recovering) {
      _search.clear();
      _query = '';
      _filter = 'all';
      _request++;
      setState(() {
        _snapshot = null;
        _items = [];
        _selected = null;
        _scope = null;
        _activeIds = const {};
        _pending = {};
        _loading = false;
      });
    } else {
      _load();
    }
  }

  Future<Map<String, Set<String>>> _attendance(
    InventorySnapshot s,
    List<Journey> journeys,
  ) async {
    if (!offlineEnabled || journeys.isEmpty) return {};
    if (extended case JourneyQueue queue) return queue.pendingAttendance(s);
    return {
      for (final j in journeys)
        j.id: await extended!.pendingJourneyAnimals(s, j.id),
    };
  }

  Future<void> _load() async {
    final repo = repository;
    if (repo == null || !widget.auth.signedIn || widget.auth.recovering) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
      _snapshot = null;
      _items = [];
    });
    try {
      final snapshot = await widget.inventory.load();
      final items =
          snapshot.status == 'active' && (!snapshot.offline || offlineEnabled)
          ? await repo.journeys(snapshot)
          : <Journey>[];
      final pending = await _attendance(snapshot, items);
      if (!mounted || request != _request || !widget.auth.signedIn) return;
      setState(() => _show(snapshot, items, pending));
    } catch (_) {
      if (mounted && request == _request) {
        setState(() => _error = 'No se pudieron consultar las jornadas.');
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) await _refreshLocal();
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message.toString());
    } catch (_) {
      if (mounted) {
        await _load();
        if (mounted) {
          setState(
            () => _error =
                'No se confirmó el cambio. Actualiza antes de repetir.',
          );
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshLocal() async {
    final snapshot = _snapshot,
        inventory = widget.inventory,
        repo = extended,
        request = _request;
    if (snapshot == null ||
        inventory is! OfflineInventory ||
        repo == null ||
        !repo.supportsOfflineJourneys) {
      await _load();
      return;
    }
    final next = await (inventory as OfflineInventory).refreshLocalInventory(
      snapshot,
    );
    final journeys = await repo.refreshLocalJourneys(next);
    final pending = await _attendance(next, journeys);
    if (!mounted || request != _request || !widget.auth.signedIn) return;
    setState(() => _show(next, journeys, pending));
  }

  Future<void> _create() async {
    final snapshot = _snapshot, repo = repository;
    if (snapshot == null || repo == null) return;
    final result = await Navigator.of(context, rootNavigator: true)
        .push<String>(
          MaterialPageRoute(
            builder: (_) =>
                _CreateJourney(snapshot: snapshot, repository: repo),
          ),
        );
    if (mounted && result != null) {
      _search.clear();
      _query = '';
      _filter = 'all';
      _selected = result;
      await _refreshLocal();
    }
  }

  Future<void> _attend(Journey j, Map<String, dynamic> animal) async {
    final snapshot = _snapshot, repo = repository;
    if (snapshot == null || repo == null) return;
    double? weight;
    if (j.type == 'weight') {
      weight = await showDialog<double>(
        context: context,
        builder: (_) =>
            _WeightDialog(initial: (animal['weight'] as num?)?.toDouble()),
      );
      if (weight == null || !mounted) return;
      final record = snapshot.animals
          .where((a) => a.id == animal['id'])
          .firstOrNull;
      if (record == null ||
          !await confirmWeight(
            context,
            snapshot,
            record.fields,
            weight,
            j.date,
            animal: record,
            journey: true,
          ) ||
          !mounted) {
        return;
      }
    }
    await _run(
      () => repo.attendJourney(snapshot, j, animal['id'] as String, weight),
    );
  }

  Future<void> _addAnimals(Journey j) async {
    final s = _snapshot, repo = extended;
    if (s == null || repo == null) return;
    final present = j.roster.map((a) => a['id']).toSet();
    final options = s.animals
            .where((a) => a.active && !present.contains(a.id))
            .toList(),
        selected = <String>{};
    final ids = await showDialog<Set<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Agregar animales'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final a in options)
                  CheckboxListTile(
                    value: selected.contains(a.id),
                    title: Text(a.title),
                    onChanged: (v) => update(() {
                      if (v == true) {
                        selected.add(a.id);
                      } else {
                        selected.remove(a.id);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(context, selected),
              child: const Text('Agregar'),
            ),
          ],
        ),
      ),
    );
    if (ids != null && mounted) {
      await _run(() => repo.addJourneyAnimals(s, j, ids));
    }
  }

  Future<void> _finish(Journey j) async {
    final s = _snapshot, repo = repository;
    if (s == null || repo == null || !s.canCaptureAnimals) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Finalizar jornada'),
        content: Text(
          'Se generarán los historiales de ${j.attended} animales. Quedarán ${j.pending} pendientes.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Finalizar'),
          ),
        ],
      ),
    );
    if (mounted && yes == true) await _run(() => repo.finishJourney(s, j));
  }

  Future<void> _resume(Journey j) async {
    final s = _snapshot, repo = repository;
    if (s == null ||
        repo == null ||
        !s.canCaptureAnimals ||
        !repo.supportsJourneyResume) {
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reanudar jornada'),
        content: Text(
          'Se conservarán ${j.attended} animales atendidos. Podrás continuar con ${j.pending} pendientes.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reanudar'),
          ),
        ],
      ),
    );
    if (mounted && yes == true) await _run(() => repo.resumeJourney(s, j));
  }

  @override
  Widget build(BuildContext context) {
    final selected = _items.where((j) => j.id == _selected).firstOrNull;
    final active = _activeIds;
    final queued = _pending[selected?.id]?.length ?? 0;
    final roster = selected?.roster ?? const <Map<String, dynamic>>[];
    final filtered = roster.where(
      (a) =>
          (_filter == 'all' ||
              (_filter == 'attended') == (a['attended'] == true)) &&
          '${a['tag']} ${a['name']}'.toLowerCase().contains(_query),
    );
    const labels = {
      'product': 'Producto',
      'dose': 'Dosis',
      'notes': 'Observaciones',
    };
    return PopScope(
      canPop: _selected == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !_busy) setState(() => _selected = null);
      },
      child: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            key: PageStorageKey((
              'journeys',
              _snapshot?.userId,
              _snapshot?.ownerId,
              _selected,
            )),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(20),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Jornadas de campo',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Actualizar jornadas',
                    onPressed: _busy || _loading ? null : _load,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              if (selected == null)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: RanchIllustration('ranch-journeys'),
                ),
              if (_loading || _busy) const LinearProgressIndicator(),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (!_loading &&
                  _snapshot != null &&
                  _snapshot!.status != 'active')
                const Text('Necesitas pertenecer a un rancho activo.'),
              if (_snapshot?.offline == true)
                Text(
                  offlineEnabled
                      ? 'Sin conexión · trabajando con las jornadas descargadas.'
                      : 'Las jornadas requieren conexión a internet.',
                ),
              if (selected == null &&
                  _snapshot?.status == 'active' &&
                  (_snapshot?.offline == false || offlineEnabled)) ...[
                FilledButton.icon(
                  onPressed: _busy ? null : _create,
                  icon: const Icon(Icons.add),
                  label: const Text('Nueva jornada'),
                ),
                if (_items.isEmpty) const Text('No hay jornadas registradas.'),
                for (final section in [
                  (true, 'En curso'),
                  (false, 'Historial de jornadas'),
                ])
                  if (_items.any((j) => j.open == section.$1)) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 20, bottom: 6),
                      child: Text(
                        section.$2,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    for (final j in _items.where((j) => j.open == section.$1))
                      Card(
                        child: ListTile(
                          title: Text(j.title),
                          subtitle: Text(
                            '${_day(j.date)} · ${j.attended}/${j.size} atendidos · ${j.open
                                ? 'En curso'
                                : j.status == 'completed'
                                ? 'Completada'
                                : 'Incompleta'}${j.syncState == null ? '' : '\n${pendingLabel(j.syncState)}'}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () {
                            setState(() {
                              _search.clear();
                              _selected = j.id;
                              _query = '';
                              _filter = 'all';
                            });
                          },
                        ),
                      ),
                  ],
              ],
              if (selected != null) ...[
                TextButton.icon(
                  onPressed: () => setState(() => _selected = null),
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('Volver a jornadas'),
                ),
                Text(
                  selected.title,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                Text(_day(selected.date)),
                if (selected.syncState != null)
                  Text(pendingLabel(selected.syncState)),
                if (queued > 0)
                  Text(
                    queued == 1
                        ? '1 asistencia por confirmar'
                        : '$queued asistencias por confirmar',
                  ),
                if (offlineEnabled &&
                    selected.open &&
                    (selected.type != 'other' || manager))
                  OutlinedButton(
                    onPressed: _busy ? null : () => _addAnimals(selected),
                    child: const Text('Agregar animales'),
                  ),
                for (final k in ['product', 'dose', 'notes'])
                  if ((selected.payload[k]?.toString() ?? '').isNotEmpty)
                    Text('${labels[k]} · ${selected.payload[k]}'),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: roster.isEmpty ? 0 : selected.attended / roster.length,
                ),
                Text(
                  '${selected.attended} de ${roster.length} atendidos · ${selected.pending} ${selected.pending == 1 ? 'pendiente' : 'pendientes'}',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _search,
                  onChanged: (v) =>
                      setState(() => _query = v.toLowerCase().trim()),
                  decoration: InputDecoration(
                    prefixIcon: IconButton(
                      tooltip: 'Escanear arete',
                      icon: const Icon(Icons.qr_code_scanner),
                      onPressed: () async {
                        final tag = await scanTag(context);
                        if (!mounted ||
                            tag == null ||
                            _selected != selected.id) {
                          return;
                        }
                        setState(() {
                          _search.text = tag;
                          _query = tag.toLowerCase();
                          _filter = 'all';
                        });
                      },
                    ),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Limpiar búsqueda',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(() {
                              _search.clear();
                              _query = '';
                            }),
                          ),
                    hintText: 'Buscar arete o nombre',
                  ),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final f in const [
                      ('all', 'Todos'),
                      ('attended', 'Atendidos'),
                      ('pending', 'Pendientes'),
                    ])
                      ChoiceChip(
                        label: Text(f.$2),
                        selected: _filter == f.$1,
                        onSelected: (_) => setState(() => _filter = f.$1),
                      ),
                  ],
                ),
                if (filtered.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Text('No hay animales con estos filtros.'),
                  ),
                for (final a in filtered)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        a['attended'] == true
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                      ),
                      title: Text('${a['tag'] ?? ''} · ${a['name'] ?? ''}'),
                      subtitle: Text(_attendanceLabel(selected, a)),
                      trailing:
                          selected.open &&
                              (standardJourneyTypes.contains(selected.type) ||
                                  (selected.type == 'other' &&
                                      manager &&
                                      offlineEnabled)) &&
                              _pending[selected.id]?.contains(a['id']) !=
                                  true &&
                              active.contains(a['id']) &&
                              (a['attended'] != true ||
                                  selected.type == 'weight')
                          ? TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => _attend(selected, a),
                              child: Text(
                                selected.type == 'weight' ? 'Pesar' : 'Atender',
                              ),
                            )
                          : null,
                    ),
                  ),
                if (selected.open &&
                    _snapshot?.canCaptureAnimals == true &&
                    (standardJourneyTypes.contains(selected.type) ||
                        (selected.type == 'other' && offlineEnabled)))
                  FilledButton(
                    onPressed: _busy ? null : () => _finish(selected),
                    child: const Text('Finalizar jornada'),
                  ),
                if (selected.status == 'incomplete' &&
                    selected.pending > 0 &&
                    _snapshot?.canCaptureAnimals == true &&
                    repository?.supportsJourneyResume == true)
                  OutlinedButton(
                    onPressed: _busy ? null : () => _resume(selected),
                    child: const Text('Reanudar jornada'),
                  ),
                if (selected.open && _snapshot?.canCaptureAnimals != true)
                  const Text('Un administrador debe finalizar la jornada.'),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _WeightDialog extends StatefulWidget {
  const _WeightDialog({this.initial});
  final double? initial;
  @override
  State<_WeightDialog> createState() => _WeightDialogState();
}

class _WeightDialogState extends State<_WeightDialog> {
  late final _controller = TextEditingController(
    text: widget.initial?.toString() ?? '',
  );
  final _key = GlobalKey<FormState>();
  void _submit() {
    if (_key.currentState!.validate() &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(
        context,
        double.parse(_controller.text.replaceAll(',', '.')),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Registrar peso'),
    content: Form(
      key: _key,
      child: TextFormField(
        controller: _controller,
        autofocus: true,
        onFieldSubmitted: (_) => _submit(),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(labelText: 'Peso (kg)'),
        validator: (v) {
          final n = double.tryParse((v ?? '').replaceAll(',', '.'));
          return n == null || !n.isFinite || n < 0 || n > 100000
              ? 'Peso inválido'
              : null;
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Guardar')),
    ],
  );
}

class _CreateJourney extends StatefulWidget {
  const _CreateJourney({required this.snapshot, required this.repository});
  final InventorySnapshot snapshot;
  final JourneyRepository repository;
  @override
  State<_CreateJourney> createState() => _CreateJourneyState();
}

class _CreateJourneyState extends State<_CreateJourney> {
  final _id = const Uuid().v4();
  final _name = TextEditingController(),
      _product = TextEditingController(),
      _dose = TextEditingController(),
      _notes = TextEditingController();
  late final List<InventoryAnimal> _active = widget.snapshot.animals
      .where((a) => a.active)
      .toList();
  late final Set<String> _ids = _active.map((a) => a.id).toSet();
  String _find = '';
  String? _lot;
  String _type = 'weight';
  DateTime _date = DateTime.now();
  bool _busy = false, _uncertain = false;
  String? _error;
  @override
  void dispose() {
    _name.dispose();
    _product.dispose();
    _dose.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || _ids.isEmpty) return;
    if (_type == 'other' && _name.text.trim().isEmpty) {
      setState(() => _error = 'Escribe el nombre de la actividad.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_type == 'other') {
        await (widget.repository as ExtendedJourneyRepository)
            .createCustomJourney(
              widget.snapshot,
              _id,
              _name.text.trim(),
              DateFormat('yyyy-MM-dd').format(_date),
              _product.text.trim(),
              _dose.text.trim(),
              _notes.text.trim(),
              _ids,
            );
      } else {
        await widget.repository.createJourney(
          widget.snapshot,
          _id,
          _type,
          DateFormat('yyyy-MM-dd').format(_date),
          _product.text.trim(),
          _dose.text.trim(),
          _notes.text.trim(),
          _ids,
        );
      }
      if (mounted) Navigator.pop(context, _id);
    } on StateError catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() {
          _uncertain = true;
          _error = 'No se confirmó la creación. Reintenta con los mismos datos o consulta las jornadas.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = _busy || _uncertain;
    final lots =
        _active
            .map((a) => a.value('lot'))
            .where((lot) => lot.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final visible = _active
        .where(
          (a) =>
              (_lot == null || _lot == a.value('lot')) &&
              (_find.isEmpty || a.matches(_find)),
        )
        .toList();
    final filtered = _find.isNotEmpty || _lot != null;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Nueva jornada')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              DropdownButtonFormField<String>(
                initialValue: _type,
                items: [
                  for (final e in eventTypes.entries)
                    if (standardJourneyTypes.contains(e.key))
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  if (widget.repository is ExtendedJourneyRepository &&
                      (widget.repository as ExtendedJourneyRepository)
                          .supportsOfflineJourneys &&
                      ['owner', 'admin'].contains(widget.snapshot.role))
                    const DropdownMenuItem(
                      value: 'other',
                      child: Text('Actividad personalizada'),
                    ),
                ],
                onChanged: locked ? null : (v) => setState(() => _type = v!),
                decoration: const InputDecoration(labelText: 'Tipo'),
              ),
              OutlinedButton(
                onPressed: locked
                    ? null
                    : () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: _date,
                          firstDate: DateTime(1900),
                          lastDate: DateTime.now(),
                        );
                        if (mounted && d != null) setState(() => _date = d);
                      },
                child: Text(DateFormat('dd/MM/yyyy').format(_date)),
              ),
              if (_type == 'other')
                TextField(
                  controller: _name,
                  enabled: !locked,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: 'Nombre de actividad',
                  ),
                ),
              TextField(
                controller: _product,
                enabled: !locked,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Producto'),
              ),
              TextField(
                controller: _dose,
                enabled: !locked,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: 'Dosis registrada',
                ),
              ),
              TextField(
                controller: _notes,
                enabled: !locked,
                maxLength: 2000,
                decoration: const InputDecoration(labelText: 'Observaciones'),
              ),
              Text(
                'Animales seleccionados · ${_ids.length} de ${_active.length}',
              ),
              const SizedBox(height: 12),
              if (lots.isNotEmpty)
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _lot ?? '',
                  decoration: const InputDecoration(labelText: 'Lote'),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('Todos los lotes'),
                    ),
                    for (final lot in lots)
                      DropdownMenuItem(
                        value: lot,
                        child: Text(
                          _active.first.optionLabels['lot']?[lot] ?? lot,
                        ),
                      ),
                  ],
                  onChanged: locked
                      ? null
                      : (v) => setState(() => _lot = v == '' ? null : v),
                ),
              const SizedBox(height: 8),
              TextField(
                enabled: !locked,
                decoration: const InputDecoration(
                  hintText: 'Buscar arete, nombre o raza',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => _find = v.trim()),
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: locked
                        ? null
                        : () => setState(() {
                            _ids
                              ..clear()
                              ..addAll(visible.map((a) => a.id));
                          }),
                    child: Text(
                      filtered ? 'Solo visibles (${visible.length})' : 'Todos',
                    ),
                  ),
                  if (filtered)
                    TextButton(
                      onPressed: locked
                          ? null
                          : () => setState(
                              () => _ids.addAll(visible.map((a) => a.id)),
                            ),
                      child: const Text('Agregar visibles'),
                    ),
                  TextButton(
                    onPressed: locked ? null : () => setState(_ids.clear),
                    child: const Text('Ninguno'),
                  ),
                ],
              ),
              if (visible.isEmpty)
                const Text('No hay animales para esta búsqueda.'),
              for (final a in visible)
                CheckboxListTile(
                  value: _ids.contains(a.id),
                  onChanged: locked
                      ? null
                      : (v) => setState(() {
                          if (v == true) {
                            _ids.add(a.id);
                          } else {
                            _ids.remove(a.id);
                          }
                        }),
                  title: Text(a.title),
                  subtitle: Text(
                    [
                      a.value('tag'),
                      a.display('lot'),
                    ].where((s) => s.isNotEmpty).join(' · '),
                  ),
                ),
              if (_error != null) Text(_error!),
              FilledButton(
                onPressed: _busy || _ids.isEmpty ? null : _save,
                child: Text(
                  _busy ? 'Guardando…' : 'Iniciar jornada (${_ids.length})',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
