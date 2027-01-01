import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../../../../core/widgets/ranch_illustration.dart';
import '../../../auth/domain/auth_gateway.dart';
import '../../domain/inventory.dart';
import '../../domain/animal_form_config.dart';
import 'animal_editor.dart';
import '../../domain/capture_preferences.dart';
import '../widgets/tag_scanner.dart';
import 'event_editor.dart';
import '../../domain/event_draft.dart';
import '../../../settings/domain/ranch.dart';
import '../../../settings/domain/animal_configuration.dart';
import '../../domain/animal_photos.dart';
import '../widgets/animal_gallery.dart';
import 'historical_event_editor.dart';
import '../../domain/local_changes.dart';

class LivestockPage extends StatefulWidget {
  const LivestockPage({
    super.key,
    required this.repository,
    required this.auth,
    required this.ranchChanges,
  });
  final InventoryRepository repository;
  final AuthGateway auth;
  final Listenable ranchChanges;
  @override
  State<LivestockPage> createState() => _LivestockPageState();
}

class _LivestockPageState extends State<LivestockPage> {
  final _search = TextEditingController();
  Timer? _searchTimer;
  String _query = '';
  String _order = 'tag';
  bool _descending = false;
  Future<void> _scan() async {
    final tag = await scanTag(context);
    if (!mounted || tag == null) return;
    _searchTimer?.cancel();
    setState(() {
      _search.text = _query = tag;
      final exact = _animals.where(
        (a) => [
          a.value('tag'),
          a.value('officialId'),
        ].any((v) => v.toLowerCase() == tag.toLowerCase()),
      );
      if (exact.length == 1) _archived = !exact.single.active;
    });
  }

  void _scheduleSearch() {
    _searchTimer?.cancel();
    _searchTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) setState(() => _query = _search.text);
    });
  }

  InventorySnapshot? _snapshot;
  List<InventoryAnimal> _animals = [];
  String? _selectedId;
  (String, String)? _loadedScope;
  bool _archived = false, _loading = true, _failed = false;
  bool _sharingPhoto = false;

  Future<void> _sharePhoto(InventoryAnimal animal) async {
    final snapshot = _snapshot;
    final repository = widget.repository;
    if (_sharingPhoto || snapshot == null || repository is! AnimalPhotos) {
      return;
    }
    setState(() => _sharingPhoto = true);
    final request = _request;
    try {
      await shareAnimalPhoto(
        context: context,
        snapshot: snapshot,
        animal: animal,
        repository: repository as AnimalPhotos,
        isCurrent: () =>
            mounted &&
            request == _request &&
            identical(_snapshot, snapshot) &&
            widget.auth.signedIn &&
            !widget.auth.recovering,
      );
    } finally {
      if (mounted) setState(() => _sharingPhoto = false);
    }
  }

  int _request = 0;
  @override
  void initState() {
    super.initState();
    widget.auth.addListener(_authChanged);
    widget.ranchChanges.addListener(_authChanged);
    _load();
  }

  void _authChanged() {
    if (!mounted) return;
    if (!widget.auth.signedIn || widget.auth.recovering) {
      _request++;
      _searchTimer?.cancel();
      _search.clear();
      setState(() {
        _archived = false;
        _loadedScope = null;
        _query = '';
        _snapshot = null;
        _animals = [];
        _selectedId = null;
        _loading = false;
        _failed = false;
      });
    } else {
      _load(keepSelected: _selectedId);
    }
  }

  @override
  void dispose() {
    widget.auth.removeListener(_authChanged);
    widget.ranchChanges.removeListener(_authChanged);
    _searchTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({String? keepSelected}) async {
    final request = ++_request;
    if (!widget.auth.signedIn || widget.auth.recovering) return;
    setState(() {
      _loading = true;
      _failed = false;
      _snapshot = null;
      _animals = [];
      // A second refresh may start while the first one is still loading.
      // Preserve the ID only. Never display unverified data during the refresh.
      _selectedId = keepSelected;
    });
    try {
      final snapshot = await widget.repository.load().timeout(
        const Duration(seconds: 45),
      );
      final animals = snapshot.animals;
      if (!mounted || request != _request || !widget.auth.signedIn) return;
      setState(() {
        _snapshot = snapshot;
        _animals = animals;
        final scope = (snapshot.userId, snapshot.ownerId);
        if (_loadedScope != null && _loadedScope != scope) {
          _searchTimer?.cancel();
          _search.clear();
          _query = '';
          _archived = false;
        }
        _selectedId =
            _loadedScope == scope && animals.any((a) => a.id == keepSelected)
            ? keepSelected
            : null;
        _loadedScope = scope;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _edit([
    InventoryAnimal? animal,
    Map<String, String> seed = const {},
  ]) async {
    final snapshot = _snapshot;
    final repository = widget.repository;
    if (snapshot == null ||
        !snapshot.canCaptureAnimals ||
        repository is! AnimalWriter) {
      return;
    }
    var prefs = <String, dynamic>{};
    var initial = <String, String>{};
    if (animal == null) {
      final local = LocalRanchSettings(snapshot);
      try {
        prefs = await local.preferences();
        initial = captureSeed(snapshot, prefs, seed);
        if (prefs['draft'] == true && seed.isEmpty) {
          final draft = await local.read('draft');
          if (!mounted) return;
          if (draft.isNotEmpty) {
            final use = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('¿Continuar el borrador?'),
                content: Text(
                  'Arete ${draft['tag'] ?? ''} · ${draft['name'] ?? ''}. Las fotos se seleccionan de nuevo.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: const Text('Descartar'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('Continuar'),
                  ),
                ],
              ),
            );
            if (use == null) return;
            if (use) {
              initial = Map<String, String>.from(draft);
            } else {
              await local.write('draft', {});
            }
          }
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Preferencias locales no disponibles.'),
            ),
          );
        }
      }
      if (!mounted ||
          _snapshot?.userId != snapshot.userId ||
          _snapshot?.ownerId != snapshot.ownerId) {
        return;
      }
    }
    Map<String, String>? next;
    final saved = await Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute(
        builder: (_) => AnimalEditor(
          seed: initial,
          preferences: prefs,
          onRepeat: (fields) => next = fields,
          snapshot: snapshot,
          writer: repository as AnimalWriter,
          animal: animal,
        ),
      ),
    );
    if (!mounted) return;
    if (saved == true) {
      await _localChanged(keepSelected: animal?.id);
      if (mounted &&
          next != null &&
          _snapshot?.ownerId == snapshot.ownerId &&
          _snapshot?.userId == snapshot.userId) {
        await _edit(null, next!);
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Ficha guardada. Revisa su estado en Sincronización.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _localChanged({String? keepSelected}) async {
    final repository = widget.repository,
        snapshot = _snapshot,
        request = _request;
    if (snapshot != null &&
        repository is OfflineInventory &&
        (repository as OfflineInventory).supportsOfflineInventory) {
      final next = await (repository as OfflineInventory).refreshLocalInventory(
        snapshot,
      );
      if (!mounted || request != _request || !widget.auth.signedIn) return;
      setState(() {
        _snapshot = next;
        _animals = next.animals;
        final scope = (next.userId, next.ownerId);
        _selectedId = _loadedScope == scope ? keepSelected : null;
        _loadedScope = scope;
      });
    } else {
      await _load(keepSelected: keepSelected);
    }
  }

  Future<void> _correctEvent(
    InventoryAnimal animal,
    AnimalEvent event, {
    bool remove = false,
  }) async {
    final snapshot = _snapshot, repository = widget.repository;
    if (snapshot == null ||
        !snapshot.canCaptureAnimals ||
        repository is! HistoricalEventWriter ||
        !(repository as HistoricalEventWriter).supportsHistoricalEvents) {
      return;
    }
    final saved = await Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute(
        builder: (_) => HistoricalEventEditor(
          snapshot: snapshot,
          animal: animal,
          event: event,
          writer: repository as HistoricalEventWriter,
          remove: remove,
        ),
      ),
    );
    if (mounted && saved == true) await _localChanged(keepSelected: animal.id);
  }

  bool _preparing = false;
  Future<void> _prepareOffline() async {
    final snapshot = _snapshot, repository = widget.repository;
    if (snapshot == null || repository is! OfflineInventory || _preparing) {
      return;
    }
    final request = _request;
    setState(() => _preparing = true);
    try {
      final fresh = await (repository as OfflineInventory)
          .prepareOfflineInventory(snapshot);
      if (mounted &&
          request == _request &&
          widget.auth.signedIn &&
          fresh.ownerId == snapshot.ownerId &&
          fresh.userId == snapshot.userId) {
        setState(() {
          _snapshot = fresh;
          _animals = fresh.animals;
          if (!_animals.any((a) => a.id == _selectedId)) _selectedId = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Inventario y jornadas listos sin conexión por 24 horas. Las fotos deben haberse abierto antes.',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted && request == _request && widget.auth.signedIn) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No se completó la descarga. Actualiza el inventario y vuelve a intentarlo.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Future<void> _photoChanged(String animalId) async {
    final repository = widget.repository,
        snapshot = _snapshot,
        request = _request;
    if (snapshot == null) return;
    if (repository is OfflineAnimalPhotos &&
        (repository as OfflineAnimalPhotos).supportsOfflinePhotoChanges) {
      final next = await (repository as OfflineAnimalPhotos)
          .refreshPhotoChanges(snapshot);
      if (!mounted || request != _request || !widget.auth.signedIn) return;
      setState(() {
        _snapshot = next;
        _animals = next.animals;
        _selectedId = animalId;
      });
    } else {
      await _load(keepSelected: animalId);
    }
  }

  bool _statusBusy = false;
  Future<void> _changeStatus(InventoryAnimal animal) async {
    final snapshot = _snapshot, repository = widget.repository;
    if (_statusBusy ||
        snapshot == null ||
        !snapshot.canCaptureAnimals ||
        repository is! AnimalLifecycleWriter) {
      return;
    }
    final config = AnimalFormConfig(snapshot.config);
    final choices = config
        .choices('status')
        .entries
        .where((e) => config.active(e.key) != animal.active)
        .toList();
    if (choices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No hay estados configurados para esta transición.'),
        ),
      );
      return;
    }
    final status = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(animal.active ? 'Archivar animal' : 'Restaurar animal'),
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Se conservarán la ficha, fotografías y actividades. Selecciona el nuevo estado.',
            ),
          ),
          for (final e in choices)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, e.key),
              child: Text(e.value),
            ),
        ],
      ),
    );
    if (!mounted || status == null || _statusBusy) return;
    setState(() => _statusBusy = true);
    try {
      await (repository as AnimalLifecycleWriter).setAnimalStatus(
        snapshot,
        animal.id,
        status,
      );
      if (mounted) {
        _archived = !config.active(status);
        await _localChanged(keepSelected: animal.id);
      }
    } on StateError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${e.message}. Si falta un motivo, usa Editar ficha y estado.',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        await _load(keepSelected: animal.id);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'No se confirmó el cambio. Revisa el estado antes de repetir.',
              ),
            ),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _statusBusy = false);
    }
  }

  Future<void> _registerEvent(InventoryAnimal animal, String type) async {
    final snapshot = _snapshot;
    final repository = widget.repository;
    if (snapshot == null ||
        snapshot.status != 'active' ||
        !animal.active ||
        repository is! AnimalEventWriter) {
      return;
    }
    final saved = await Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute(
        builder: (_) => EventEditor(
          snapshot: snapshot,
          animal: animal,
          writer: repository as AnimalEventWriter,
          initialType: type,
        ),
      ),
    );
    if (!mounted || saved != true) return;
    if (snapshot.offlineWritesEnabled) {
      await _localChanged(keepSelected: animal.id);
    } else {
      if (widget.ranchChanges is RanchRepository) {
        (widget.ranchChanges as RanchRepository).invalidate();
      }
      await _load(keepSelected: animal.id);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Registro guardado en el dispositivo. Consulta Sincronización en Ajustes.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final activeCount = _animals.where((a) => a.active).length;
    final filtered = _animals
        .where(
          (animal) =>
              animal.active != _archived &&
              (_query.trim().isEmpty || animal.matches(_query)),
        )
        .toList();
    filtered.sort(
      (a, b) => _descending
          ? compareAnimals(b, a, _order)
          : compareAnimals(a, b, _order),
    );
    final selected = _animals.where((a) => a.id == _selectedId).firstOrNull;
    if (selected != null) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) setState(() => _selectedId = null);
        },
        child: _AnimalDetail(
          animal: selected,
          config: AnimalFormConfig(_snapshot!.config),
          animals: _animals,
          onRegister:
              selected.active &&
                  widget.repository is AnimalEventWriter &&
                  ['owner', 'admin', 'worker'].contains(_snapshot?.role)
              ? (type) => _registerEvent(selected, type)
              : null,
          gallery: widget.repository is AnimalPhotos && _snapshot != null
              ? AnimalGallery(
                  snapshot: _snapshot!,
                  animal: selected,
                  repository: widget.repository as AnimalPhotos,
                  onChanged: () => _photoChanged(selected.id),
                )
              : null,
          onEdit:
              _snapshot?.canCaptureAnimals == true &&
                  widget.repository is AnimalWriter
              ? () => _edit(selected)
              : null,
          onChangeStatus:
              !_statusBusy &&
                  _snapshot?.canCaptureAnimals == true &&
                  widget.repository is AnimalLifecycleWriter
              ? () => _changeStatus(selected)
              : null,
          onCorrect:
              _snapshot?.canCaptureAnimals == true &&
                  selected.active &&
                  widget.repository is HistoricalEventWriter &&
                  (widget.repository as HistoricalEventWriter)
                      .supportsHistoricalEvents
              ? (event) => _correctEvent(selected, event)
              : null,
          onDelete:
              _snapshot?.canCaptureAnimals == true &&
                  selected.active &&
                  widget.repository is HistoricalEventWriter &&
                  (widget.repository as HistoricalEventWriter)
                      .supportsHistoricalEvents
              ? (event) => _correctEvent(selected, event, remove: true)
              : null,
          onBack: () => setState(() => _selectedId = null),
        ),
      );
    }
    return SafeArea(
      top: false,
      child: RefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Inventario de ganado',
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Actualizar inventario',
                          onPressed: _loading ? null : _load,
                          icon: const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                    if (_snapshot?.status == 'active')
                      Text(
                        _snapshot!.ranchName,
                        style: theme.textTheme.bodySmall,
                      ),
                    if (_snapshot?.offline == true)
                      Text(
                        'Sin conexión · copia del ${DateFormat('dd/MM HH:mm').format(_snapshot!.cachedAt!)}',
                      ),
                    if (_snapshot?.status == 'active') ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (_snapshot?.canCaptureAnimals == true &&
                              widget.repository is AnimalWriter)
                            FilledButton.icon(
                              onPressed: _loading ? null : () => _edit(),
                              icon: const Icon(Icons.add),
                              label: const Text('Registrar animal'),
                            ),
                          if (_snapshot?.offline == false &&
                              widget.repository is OfflineInventory &&
                              (widget.repository as OfflineInventory)
                                  .supportsOfflineInventory)
                            IconButton.outlined(
                              tooltip: 'Preparar trabajo sin conexión',
                              onPressed: _preparing || _loading
                                  ? null
                                  : _prepareOffline,
                              icon: _preparing
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.download_for_offline_outlined,
                                    ),
                            ),
                        ],
                      ),
                    ],
                    if (_loading) ...[
                      const SizedBox(height: 16),
                      const LinearProgressIndicator(),
                      const Text('Consultando inventario…'),
                    ],
                    if (_failed) ...[
                      const SizedBox(height: 16),
                      const Text(
                        'No se pudo consultar el inventario. Revisa tu conexión.',
                      ),
                      TextButton(
                        onPressed: _load,
                        child: const Text('Reintentar'),
                      ),
                    ],
                    if (!_loading && !_failed && _snapshot?.status != 'active')
                      Text(
                        _snapshot?.status == 'pending'
                            ? 'Solicitud de acceso pendiente.'
                            : 'No perteneces a un rancho activo.',
                      ),
                    if (_snapshot?.status == 'active') ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: _search,
                        onChanged: (_) {
                          setState(() {});
                          _scheduleSearch();
                        },
                        decoration: InputDecoration(
                          hintText: 'Buscar por arete, nombre o raza',
                          isDense: true,
                          prefixIcon: IconButton(
                            onPressed: _scan,
                            tooltip: 'Escanear arete',
                            icon: const Icon(Icons.qr_code_scanner),
                          ),
                          border: const OutlineInputBorder(),
                          suffixIcon: _search.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Limpiar búsqueda',
                                  onPressed: () {
                                    _searchTimer?.cancel();
                                    _search.clear();
                                    setState(() {
                                      _query = '';
                                    });
                                  },
                                  icon: const Icon(Icons.close),
                                ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        children: [
                          ChoiceChip(
                            label: Text('Activos ($activeCount)'),
                            selected: !_archived,
                            onSelected: (_) =>
                                setState(() => _archived = false),
                          ),
                          ChoiceChip(
                            label: Text(
                              'Archivo (${_animals.length - activeCount})',
                            ),
                            selected: _archived,
                            onSelected: (_) => setState(() => _archived = true),
                          ),
                          PopupMenuButton<String>(
                            tooltip: 'Ordenar por ${inventoryOrder[_order]}',
                            icon: Icon(
                              _descending ? Icons.arrow_downward : Icons.sort,
                            ),
                            onSelected: (key) => setState(() {
                              _descending = key == _order
                                  ? !_descending
                                  : false;
                              _order = key;
                            }),
                            itemBuilder: (_) => [
                              for (final e in inventoryOrder.entries)
                                PopupMenuItem(
                                  value: e.key,
                                  child: Text(
                                    e.value +
                                        (e.key == _order
                                            ? (_descending ? ' ↓' : ' ↑')
                                            : ''),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                      if (_query.trim().isNotEmpty)
                        Text(
                          '${filtered.length} ${filtered.length == 1 ? 'resultado' : 'resultados'}',
                          style: theme.textTheme.bodySmall,
                        ),
                      if (_animals.isEmpty && !_archived && _query.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 16),
                          child: Center(
                            child: SizedBox(
                              width: 180,
                              child: RanchIllustration(
                                'ranch-inventory-empty',
                                aspectRatio: 190 / 84,
                              ),
                            ),
                          ),
                        ),
                      if (filtered.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Center(
                            child: Text('No hay animales que coincidan.'),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            if (_snapshot?.status == 'active')
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final animal = filtered[index];
                    return _AnimalCard(
                      key: ValueKey(animal.id),
                      animal: animal,
                      config: AnimalFormConfig(_snapshot!.config),
                      onTap: () => setState(() => _selectedId = animal.id),
                      onShare:
                          !_sharingPhoto &&
                              widget.repository is AnimalPhotos &&
                              AnimalPhoto.fromSnapshot(
                                _snapshot!,
                                animal.id,
                              ).isNotEmpty
                          ? () => _sharePhoto(animal)
                          : null,
                    );
                  }, childCount: filtered.length),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String _date(DateTime? date) =>
    date == null ? 'Sin fecha' : DateFormat('dd/MM/yyyy').format(date);
String _kg(double? weight) =>
    weight == null ? 'Sin pesaje' : '${NumberFormat('0.##').format(weight)} kg';

class _AnimalCard extends StatelessWidget {
  const _AnimalCard({
    super.key,
    required this.animal,
    required this.onTap,
    required this.config,
    this.onShare,
  });
  final InventoryAnimal animal;
  final VoidCallback onTap;
  final VoidCallback? onShare;
  final AnimalFormConfig config;
  static const _summaryFieldIds = {'tag', 'sex', 'color'};

  @override
  Widget build(BuildContext context) {
    final weight = animal.latestWeight;
    final colors = Theme.of(context).colorScheme;
    final summaryFields = <Widget>[];
    for (final field in configurationFields) {
      if (!_summaryFieldIds.contains(field.id) || !config.tableVisible(field)) {
        continue;
      }
      final value = animal.value(field.id);
      if (value.isEmpty) continue;
      summaryFields.add(
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '${config.label(field)}: ',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              TextSpan(text: value),
            ],
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: colors.primaryContainer,
                child: Icon(
                  !config.tableVisible(
                        animalFields.firstWhere((f) => f.id == 'sex'),
                      )
                      ? Icons.pets_outlined
                      : animal.value('sex') == 'Hembra'
                      ? Icons.female
                      : animal.value('sex') == 'Macho'
                      ? Icons.male
                      : Icons.pets_outlined,
                  color: colors.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      animal.title,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    if (summaryFields.isNotEmpty)
                      Wrap(spacing: 12, runSpacing: 4, children: summaryFields),
                    if (config.tableVisible(
                      animalFields.firstWhere((f) => f.id == 'status'),
                    ))
                      Text(
                        animal.statusLabel,
                        style: TextStyle(
                          color: animal.active
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    if (animal.syncState != null)
                      Text(pendingLabel(animal.syncState)),
                    Wrap(
                      spacing: 8,
                      children: [
                        Text(_kg(weight?.weight)),
                        if (weight != null) Text(_date(weight.date)),
                      ],
                    ),
                  ],
                ),
              ),
              if (onShare != null)
                IconButton(
                  tooltip: 'Compartir fotografía de ${animal.title}',
                  icon: const Icon(Icons.share_outlined),
                  onPressed: onShare,
                ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

class _AnimalDetail extends StatelessWidget {
  const _AnimalDetail({
    required this.animal,
    required this.onBack,
    required this.config,
    required this.animals,
    this.onEdit,
    this.gallery,
    this.onRegister,
    this.onChangeStatus,
    this.onCorrect,
    this.onDelete,
  });
  final InventoryAnimal animal;
  final VoidCallback onBack;
  final AnimalFormConfig config;
  final List<InventoryAnimal> animals;
  final VoidCallback? onEdit, onChangeStatus;
  final Widget? gallery;
  final ValueChanged<String>? onRegister;
  final ValueChanged<AnimalEvent>? onCorrect, onDelete;
  String fieldValue(AnimalField field) {
    final value = animal.fields[field.id];
    if (value == null) return '';
    if (field.kind == 'boolean') return value == true ? 'Sí' : 'No';
    if (field.kind == 'age' && value is Map) {
      final recorded = DateTime.tryParse(value['recordedAt']?.toString() ?? '');
      final age = '${value['monthsAtRecord'] ?? ''} meses';
      return recorded == null ? age : '$age al ${_date(recorded)}';
    }
    if (field.kind == 'parent') {
      return animals.where((a) => a.id == value).firstOrNull?.title ??
          value.toString();
    }
    if (field.kind == 'date' ||
        field.id == 'createdAt' ||
        field.id == 'updatedAt') {
      final date = DateTime.tryParse(value.toString());
      if (date != null) {
        if (field.kind == 'date' || value.toString().length == 10) {
          return _date(date);
        }
        return DateFormat('dd/MM/yyyy · HH:mm').format(date.toLocal());
      }
    }
    if (field.kind == 'list' && field.id != 'status') {
      return animal.display(field.id);
    }
    return config.choices(field.id)[value.toString()] ?? value.toString();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final weights = animal.events
        .where((event) => event.type == 'weight')
        .toList();
    final latest = animal.latestWeight;
    return SafeArea(
      top: false,
      child: ListView(
        key: PageStorageKey(('animal', animal.id)),
        padding: const EdgeInsets.all(20),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back),
              label: const Text('Volver al inventario'),
            ),
          ),
          Text(
            animal.title,
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(animal.statusLabel),
          if (animal.syncState != null) Text(pendingLabel(animal.syncState)),
          if (onRegister != null)
            Wrap(
              spacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => onRegister!('weight'),
                  icon: const Icon(Icons.monitor_weight_outlined),
                  label: const Text('Registrar pesaje'),
                ),
                OutlinedButton.icon(
                  onPressed: () => onRegister!('vaccine'),
                  icon: const Icon(Icons.medical_services_outlined),
                  label: const Text('Registrar tratamiento'),
                ),
              ],
            ),
          if (gallery != null) ...[const SizedBox(height: 12), gallery!],
          if (onEdit != null)
            OutlinedButton.icon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit),
              label: const Text('Editar ficha y estado'),
            ),
          if (onChangeStatus != null)
            OutlinedButton(
              onPressed: onChangeStatus,
              child: Text(
                animal.active ? 'Archivar animal' : 'Restaurar animal',
              ),
            ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Último peso registrado'),
                  Text(
                    _kg(latest?.weight),
                    style: theme.textTheme.headlineSmall,
                  ),
                  if (latest != null) Text(_date(latest.date)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Identificación y datos generales',
            style: theme.textTheme.titleLarge,
          ),
          _DetailFields(
            key: ValueKey(animal.id),
            config: config,
            read: fieldValue,
          ),
          const SizedBox(height: 20),
          Text(
            'Historial de pesajes (${weights.length})',
            style: theme.textTheme.titleLarge,
          ),
          if (weights.isEmpty) const Text('No hay pesajes registrados.'),
          for (final event in weights)
            ListTile(
              leading: const Icon(Icons.monitor_weight_outlined),
              title: Text(_kg(event.weight)),
              subtitle: Text(_date(event.date)),
            ),
          const SizedBox(height: 20),
          Text('Historial de actividades', style: theme.textTheme.titleLarge),
          if (animal.historyState != null)
            Text(pendingLabel(animal.historyState)),
          if (animal.events.isEmpty)
            const Text('No hay actividades registradas.'),
          for (final event in animal.events)
            ListTile(
              leading: const Icon(Icons.event_note_outlined),
              title: Text(event.label),
              subtitle: Text(
                [
                  _date(event.date),
                  event.product,
                  event.notes,
                  event.actor,
                  if (event.syncState != null) pendingLabel(event.syncState),
                  if (event.fromJourney) 'Se corrige desde su jornada',
                ].where((s) => s.isNotEmpty).join(' · '),
              ),
              trailing:
                  !event.fromJourney &&
                      event.id.isNotEmpty &&
                      (onCorrect != null || onDelete != null)
                  ? PopupMenuButton<String>(
                      tooltip: 'Acciones del historial',
                      onSelected: (action) {
                        if (action == 'edit') {
                          onCorrect?.call(event);
                        } else {
                          onDelete?.call(event);
                        }
                      },
                      itemBuilder: (_) => [
                        if (onCorrect != null)
                          const PopupMenuItem(
                            value: 'edit',
                            child: Text('Corregir con motivo'),
                          ),
                        if (onDelete != null)
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('Eliminar con motivo'),
                          ),
                      ],
                    )
                  : null,
            ),
        ],
      ),
    );
  }
}

class _DetailFields extends StatefulWidget {
  const _DetailFields({super.key, required this.config, required this.read});
  final AnimalFormConfig config;
  final String Function(AnimalField) read;
  @override
  State<_DetailFields> createState() => _DetailFieldsState();
}

class _DetailFieldsState extends State<_DetailFields> {
  bool summary = false, empty = false;
  @override
  Widget build(BuildContext context) => Card(
    child: Column(
      children: [
        Wrap(
          spacing: 6,
          children: [
            ChoiceChip(
              label: const Text('Resumen'),
              selected: summary,
              onSelected: (_) => setState(() => summary = true),
            ),
            ChoiceChip(
              label: const Text('Ficha completa'),
              selected: !summary,
              onSelected: (_) => setState(() => summary = false),
            ),
          ],
        ),
        SwitchListTile(
          title: const Text('Mostrar campos vacíos'),
          value: empty,
          onChanged: (v) => setState(() => empty = v),
        ),
        for (final field in configurationFields)
          if (widget.config.detailVisible(field, summary: summary) &&
              (empty || widget.read(field).isNotEmpty))
            ListTile(
              title: Text(widget.config.label(field)),
              subtitle: Text(
                widget.read(field).isEmpty ? 'Sin dato' : widget.read(field),
              ),
            ),
      ],
    ),
  );
}
