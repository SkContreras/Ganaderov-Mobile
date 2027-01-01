import 'package:uuid/uuid.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../widgets/growth_chart.dart';
import '../../../livestock/presentation/widgets/animal_selector.dart';

import '../../../livestock/domain/capture_preferences.dart';

import '../../../../core/widgets/ranch_illustration.dart';
import '../../../auth/domain/auth_gateway.dart';
import '../../../livestock/domain/inventory.dart';
import '../../domain/productive_analysis.dart';

class AnalysisPage extends StatefulWidget {
  const AnalysisPage({
    super.key,
    required this.repository,
    required this.auth,
    required this.changes,
  });
  final InventoryRepository repository;
  final AuthGateway auth;
  final Listenable changes;
  @override
  State<AnalysisPage> createState() => _AnalysisPageState();
}

class _AnalysisPageState extends State<AnalysisPage> {
  InventorySnapshot? _snapshot;
  List<InventoryAnimal> _animals = [];
  String? _id, _lot;
  PriceQuote? _applied;
  String? _scope;
  bool _loading = true, _failed = false, _savingForecast = false;
  int _forecastCount = 10;
  Future<bool> _forecastAction(Future<void> Function() action) async {
    if (_savingForecast) return false;
    setState(() => _savingForecast = true);
    try {
      await action();
      final previous = _snapshot;
      final repository = widget.repository;
      if (previous != null && repository is OfflineInventory) {
        try {
          final updated = await (repository as OfflineInventory)
              .refreshLocalInventory(previous);
          if (mounted && identical(previous, _snapshot)) {
            setState(() {
              _snapshot = updated;
              _animals = updated.animals.where((a) => a.active).toList();
            });
          }
        } catch (_) {
          if (mounted) await _load();
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Cambio guardado. Revisa su envío en Sincronización.',
            ),
          ),
        );
      }
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is StateError ? e.message : 'No se pudo guardar. Revisa la conexión y vuelve a intentarlo.',
            ),
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _savingForecast = false);
    }
  }

  int _request = 0;
  @override
  void initState() {
    super.initState();
    widget.auth.addListener(_changed);
    widget.changes.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    widget.auth.removeListener(_changed);
    widget.changes.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (!widget.auth.signedIn || widget.auth.recovering) {
      _request++;
      setState(() {
        _snapshot = null;
        _animals = [];
        _scope = null;
        _applied = null;
        _forecastCount = 10;
        _id = null;
        _lot = null;
        _loading = false;
        _failed = false;
      });
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    if (!widget.auth.signedIn || widget.auth.recovering) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final s = await widget.repository.load().timeout(
        const Duration(seconds: 45),
      );
      final animals = s.animals.where((a) => a.active).toList();
      if (!mounted || request != _request || !widget.auth.signedIn) return;
      setState(() {
        final scope = '${s.userId}/${s.ownerId}';
        if (_scope != scope) {
          _scope = scope;
          _applied = null;
          _id = null;
          _lot = null;
        }
        _snapshot = s;
        _animals = animals;
        if (!animals.any((a) => a.id == _id)) _id = null;
        if (!animals.any((a) => a.value('lot') == _lot)) _lot = null;
      });
    } catch (_) {
      if (mounted && request == _request) {
        setState(() {
          _failed = true;
          _snapshot = null;
          _animals = [];
        });
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final animal = _animals.where((a) => a.id == _id).firstOrNull;
    final points = animal == null ? <WeightPoint>[] : weightHistory(animal);
    final basis = recentGrowth(points);
    final lots =
        _animals
            .map((a) => a.value('lot'))
            .where((v) => v.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final lot = _lot == null ? null : summarizeLot(_animals, _lot!);
    final writer = widget.repository is ForecastWriter
        ? widget.repository as ForecastWriter
        : null;
    final canWrite =
        writer?.forecastWritesEnabled == true &&
        _snapshot?.canCaptureAnimals == true &&
        !_savingForecast;
    final forecasts = animal == null || _snapshot == null
        ? <ForecastView>[]
        : savedForecasts(_snapshot!, animal.id);
    return SafeArea(
      top: false,
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Análisis ganadero',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                IconButton(
                  tooltip: 'Actualizar análisis',
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: RanchIllustration('ranch-analysis', aspectRatio: 2.33),
            ),
            if (_loading) const LinearProgressIndicator(),
            if (_failed)
              const Text(
                'No se pudieron consultar los datos. Actualiza para reintentar.',
              ),
            if (_snapshot != null && _snapshot!.status != 'active')
              const Text('Necesitas pertenecer a un rancho activo.'),
            if (_snapshot?.status == 'active') ...[
              Text(_snapshot!.ranchName),
              if (_snapshot!.offline)
                Text(
                  'Sin conexión · datos del ${DateFormat('dd/MM HH:mm').format(_snapshot!.cachedAt!)}',
                ),
              const SizedBox(height: 12),
              AnimalSelector(
                value: _id ?? '',
                label: 'Animal',
                emptyLabel: 'Captura manual',
                animals: _animals,
                onChanged: (v) => setState(() {
                  _id = v.isEmpty ? null : v;
                  _forecastCount = 10;
                }),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                key: ValueKey('lot-$_lot'),
                initialValue: _lot ?? '',
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Lote del inventario',
                ),
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('Cantidad manual'),
                  ),
                  for (final l in lots)
                    DropdownMenuItem(
                      value: l,
                      child: Text(
                        _animals.first.optionLabels['lot']?[l] ?? l,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => setState(() => _lot = v == '' ? null : v),
              ),
              if (lot != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      'Animales activos: ${lot.count} · Con pesaje: ${lot.weighed} · Con GMD: ${lot.withGrowth}\nPeso medio disponible: ${lot.meanWeight?.toStringAsFixed(1) ?? "—"} kg · GMD media: ${lot.meanGain?.toStringAsFixed(3) ?? "—"} kg/día',
                    ),
                  ),
                ),
              if (animal != null) ...[
                Text(
                  'Evolución del peso',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (points.isEmpty) const Text('Sin pesajes válidos.'),
                if (points.isNotEmpty) ...[
                  Text(
                    'Último peso promedio: ${points.last.weight.toStringAsFixed(1)} kg · ${DateFormat('dd/MM/yyyy').format(points.last.date)}',
                  ),
                  if (DateTime.now()
                          .toUtc()
                          .difference(points.last.date)
                          .inDays >=
                      30)
                    const Text(
                      'Aviso: el último pesaje tiene al menos 30 días.',
                    ),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text('Pesajes por fecha (${points.length})'),
                    children: [
                      for (final p in points.reversed)
                        ListTile(
                          dense: true,
                          title: Text(DateFormat('dd/MM/yyyy').format(p.date)),
                          trailing: Text(
                            '${p.weight.toStringAsFixed(1)} kg (${p.count})',
                          ),
                        ),
                    ],
                  ),
                ],
                if (basis == null)
                  const Text(
                    'No hay dos fechas distintas dentro de los últimos 30 días de pesajes para calcular GMD.',
                  )
                else
                  Text(
                    'GMD medida: ${basis.gain.toStringAsFixed(3)} kg/día · ${basis.days} días · ${basis.points.length} fechas',
                  ),
                if (basis?.variable == true)
                  const Text('Aviso: hubo ganancias y pérdidas entre pesajes.'),
                if (writer?.forecastWritesEnabled == true &&
                    _snapshot!.canCaptureAnimals)
                  OutlinedButton(
                    onPressed: !canWrite
                        ? null
                        : () async {
                            final s = _snapshot!;
                            final result = await showDialog<List<double?>>(
                              context: context,
                              builder: (_) => _TargetRangeDialog(
                                minimum: double.tryParse(
                                  animal.value('targetWeightMin'),
                                ),
                                maximum: double.tryParse(
                                  animal.value('targetWeightMax'),
                                ),
                              ),
                            );
                            if (result != null && mounted) {
                              await _forecastAction(
                                () => writer!.setWeightTarget(
                                  s,
                                  animal.id,
                                  result[0],
                                  result[1],
                                ),
                              );
                            }
                          },
                    child: const Text('Editar rango de peso objetivo'),
                  ),
                if (forecasts.isNotEmpty) ...[
                  Text(
                    'Pronósticos guardados',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  for (final f in forecasts.take(_forecastCount))
                    ListTile(
                      title: Text(
                        '${f.predicted.toStringAsFixed(1)} kg · ${DateFormat('dd/MM/yyyy').format(DateTime.parse(f.targetDate))}',
                      ),
                      subtitle: Text(
                        f.actual == null
                            ? 'Pendiente de una pesada posterior'
                            : 'Real: ${f.actual!.toStringAsFixed(1)} kg · ${DateFormat('dd/MM/yyyy').format(DateTime.parse(f.actualDate!))} · Error: ${f.error!.toStringAsFixed(2)} kg${f.absolutePercent == null ? "" : " · ${f.absolutePercent!.toStringAsFixed(1)}%"}',
                      ),
                      trailing:
                          writer?.forecastWritesEnabled == true &&
                              _snapshot!.canCaptureAnimals
                          ? IconButton(
                              tooltip: 'Eliminar pronóstico',
                              onPressed: !canWrite
                                  ? null
                                  : () async {
                                      final s = _snapshot!;
                                      final yes = await showDialog<bool>(
                                        context: context,
                                        builder: (context) => AlertDialog(
                                          title: const Text(
                                            'Eliminar pronóstico',
                                          ),
                                          content: const Text(
                                            'Se conservará el historial de auditoría en el servidor.',
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(context, false),
                                              child: const Text('Cancelar'),
                                            ),
                                            FilledButton(
                                              onPressed: () =>
                                                  Navigator.pop(context, true),
                                              child: const Text('Eliminar'),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (yes == true && mounted) {
                                        await _forecastAction(
                                          () => writer!.deleteForecast(
                                            s,
                                            animal.id,
                                            f.id,
                                          ),
                                        );
                                      }
                                    },
                              icon: const Icon(Icons.delete_outline),
                            )
                          : null,
                    ),
                  if (forecasts.length > _forecastCount)
                    TextButton(
                      onPressed: () => setState(() => _forecastCount += 10),
                      child: const Text('Ver más pronósticos'),
                    ),
                ],
              ],
              if (widget.repository is AnalysisPreferences)
                _QuotePanel(
                  key: ValueKey(
                    'quotes-${_snapshot!.userId}-${_snapshot!.ownerId}',
                  ),
                  snapshot: _snapshot!,
                  access: widget.repository as AnalysisPreferences,
                  animals: _animals,
                  lot: _lot,
                  onApply: (q) => setState(
                    () => _applied = q == null
                        ? null
                        : PriceQuote.fromJson(q.toJson()),
                  ),
                ),
              _ScenarioTools(
                snapshot: _snapshot!,
                quote: _applied,
                history: points,
                key: ValueKey(
                  '${_snapshot!.userId}-${_snapshot!.ownerId}-$_id-$_lot-${lot?.count}-${points.isEmpty ? '' : points.last.weight}-${basis?.gain}',
                ),
                initialCount: lot?.count,
                initialTarget: double.tryParse(
                  animal?.value('targetWeightMin') ?? '',
                ),
                initialWeight: points.isEmpty ? null : points.last.weight,
                initialGain: basis?.gain,
                baseDate: points.isEmpty ? null : points.last.date,
                onSave: canWrite && animal != null
                    ? (id, draft) => _forecastAction(
                        () => writer!.createForecast(
                          _snapshot!,
                          animal.id,
                          id,
                          draft,
                        ),
                      )
                    : null,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ScenarioTools extends StatefulWidget {
  const _ScenarioTools({
    super.key,
    required this.snapshot,
    required this.history,
    this.quote,
    this.initialWeight,
    this.initialGain,
    this.baseDate,
    this.initialCount,
    this.initialTarget,
    this.onSave,
  });
  final InventorySnapshot snapshot;
  final PriceQuote? quote;
  final List<WeightPoint> history;
  final Future<bool> Function(String, ForecastDraft)? onSave;
  final double? initialWeight, initialGain, initialTarget;
  final int? initialCount;
  final DateTime? baseDate;
  @override
  State<_ScenarioTools> createState() => _ScenarioToolsState();
}

class _ScenarioToolsState extends State<_ScenarioTools> {
  late final _weight = TextEditingController(
    text: widget.initialWeight?.toStringAsFixed(1) ?? '',
  );
  late final _gain = TextEditingController(
    text: widget.initialGain?.toStringAsFixed(3) ?? '',
  );
  String? _submitted;
  final _forecastIds = <String, String>{};
  late DateTime _base = widget.baseDate ?? DateTime.now();
  late PriceQuote? _quote = widget.quote;
  late final _feedDays = TextEditingController();
  @override
  void initState() {
    super.initState();
    _price.text = _quote?.average.toString() ?? '';
    _cost.text = '0';
    _loadDefaults();
  }

  @override
  void didUpdateWidget(_ScenarioTools old) {
    super.didUpdateWidget(old);
    if (widget.quote != old.quote) {
      _quote = widget.quote;
      _price.text = _quote?.average.toString() ?? '';
      _future.clear();
    }
  }

  Future<void> _loadDefaults() async {
    try {
      final defaults = await LocalRanchSettings(widget.snapshot)
          .read('analysis');
      if (!mounted) return;
      setState(() {
        if (_cost.text == '0') _cost.text = defaults['cost']?.toString() ?? '0';
        if (_ration.text.isEmpty) {
          _ration.text = defaults['ration']?.toString() ?? '';
        }
        if (_feedPrice.text.isEmpty) {
          _feedPrice.text = defaults['price']?.toString() ?? '';
        }
        if (_target.text.isEmpty) {
          _target.text = defaults['target']?.toString() ?? '';
        }
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No se pudieron recuperar las preferencias productivas.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _saveDefaults() async {
    try {
      final data = <String, dynamic>{};
      for (final item in [
        ('cost', _cost),
        ('price', _feedPrice),
        ('ration', _ration),
        ('target', _target),
      ]) {
        if (item.$2.text.trim().isEmpty) continue;
        final value = _n(item.$2);
        if (value == null || value < 0) {
          throw StateError('Usa importes y cantidades válidos.');
        }
        data[item.$1] = value;
      }
      await LocalRanchSettings(widget.snapshot).write('analysis', data);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Preferencias guardadas en este dispositivo.'),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Revisa las cantidades. No se guardaron los valores.',
            ),
          ),
        );
      }
    }
  }

  final _days = TextEditingController(text: '30'),
      _price = TextEditingController(),
      _future = TextEditingController(),
      _cost = TextEditingController(),
      _ration = TextEditingController(),
      _feedPrice = TextEditingController();
  late final _target = TextEditingController(
        text: widget.initialTarget?.toString() ?? '',
      ),
      _count = TextEditingController(
        text: (widget.initialCount ?? 1).toString(),
      );
  @override
  void dispose() {
    for (final c in [
      _weight,
      _gain,
      _days,
      _price,
      _future,
      _cost,
      _target,
      _count,
      _ration,
      _feedPrice,
      _feedDays,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  double? _n(TextEditingController c) {
    final v = double.tryParse(c.text.trim().replaceAll(',', '.'));
    return v != null && v.isFinite ? v : null;
  }

  Widget _field(String label, TextEditingController c) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: TextField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(
        decimal: true,
        signed: true,
      ),
      onChanged: (_) => setState(() {
        if (c == _price) _quote = null;
      }),
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    ),
  );
  String money(double v) =>
      NumberFormat.currency(locale: 'es_MX', symbol: r'$').format(v);
  @override
  Widget build(BuildContext context) {
    final w = _n(_weight),
        g = _n(_gain),
        d = int.tryParse(_days.text),
        p = _n(_price),
        c = _n(_cost),
        t = _n(_target),
        n = int.tryParse(_count.text),
        ration = _n(_ration),
        fp = _n(_feedPrice);
    final valid =
        w != null &&
        g != null &&
        d != null &&
        d >= 0 &&
        d <= 3650 &&
        w >= 0 &&
        w <= 100000 &&
        g.abs() <= 100 &&
        (w + g * d).isFinite &&
        w + g * d >= 0 &&
        w + g * d <= 100000;
    final baseDay = DateTime.utc(_base.year, _base.month, _base.day);
    final feedDays = _feedDays.text.trim().isEmpty
        ? d
        : int.tryParse(_feedDays.text);
    double? priceFor(int days) {
      if (days == 0) return p;
      if (_future.text.trim().isNotEmpty) return _n(_future);
      return _quote?.projectedPrice(w! + g! * days, days) ?? p;
    }

    final explicitPriceValid =
        _future.text.trim().isEmpty || _n(_future) != null;
    final f = valid && explicitPriceValid ? priceFor(d) : null;
    final sale = valid && p != null && f != null && c != null
        ? SaleScenario(
            weight: w,
            gain: g,
            days: d,
            price: p,
            futurePrice: f,
            dailyCost: c,
          )
        : null;
    final result = sale?.valid == true ? sale : null;
    final target = w != null && g != null && t != null
        ? targetDays(w, g, t)
        : null;
    final feed =
        n != null &&
        n > 0 &&
        ration != null &&
        ration >= 0 &&
        fp != null &&
        fp >= 0 &&
        feedDays != null &&
        feedDays >= 0 &&
        feedDays <= 3650 &&
        (n * ration * fp * feedDays).isFinite;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        Text(
          'Proyección de crecimiento',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          widget.baseDate == null
              ? 'Escenario manual: los valores no son mediciones.'
              : 'Fecha base: ${DateFormat('dd/MM/yyyy').format(widget.baseDate!)}. Si editas la GMD, será un supuesto.',
        ),
        Wrap(
          children: [
            TextButton.icon(
              icon: const Icon(Icons.calendar_month),
              label: Text(DateFormat('dd/MM/yyyy').format(_base)),
              onPressed: () async {
                final chosen = await showDatePicker(
                  context: context,
                  initialDate: _base,
                  firstDate: DateTime(1900),
                  lastDate: DateTime.now(),
                );
                if (mounted && chosen != null) setState(() => _base = chosen);
              },
            ),
            if (widget.initialWeight != null)
              TextButton(
                onPressed: () => setState(() {
                  _weight.text = widget.initialWeight!.toStringAsFixed(1);
                  _gain.text = widget.initialGain?.toStringAsFixed(3) ?? '';
                  _base = widget.baseDate ?? DateTime.now();
                }),
                child: const Text('Usar datos del expediente'),
              ),
          ],
        ),
        Wrap(
          spacing: 6,
          children: [
            for (final days in const [7, 15, 30, 45, 60, 90])
              ChoiceChip(
                label: Text('$days días'),
                selected: d == days,
                onSelected: (_) => setState(() => _days.text = days.toString()),
              ),
          ],
        ),
        Slider(
          min: 0,
          max: 365,
          divisions: 365,
          value: (d ?? 0).clamp(0, 365).toDouble(),
          label: '${d ?? 0} días',
          onChanged: (v) => setState(() => _days.text = v.round().toString()),
        ),
        _field('Peso base (kg)', _weight),
        _field('GMD (kg/día)', _gain),
        _field('Plazo (días)', _days),
        if (!valid && _weight.text.isNotEmpty && _gain.text.isNotEmpty)
          const Text(
            'Revisa los pesos, la ganancia y el plazo de 0 a 3650 días.',
          ),
        GrowthChart(
          history: widget.history,
          baseline: w != null && w >= 0 && w <= 100000
              ? WeightPoint(baseDay, w, 0)
              : null,
          forecast: valid && d > 0
              ? WeightPoint(baseDay.add(Duration(days: d)), w + g * d, 0)
              : null,
        ),
        if (valid)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Peso proyectado: ${(w + g * d).toStringAsFixed(1)} kg\nFecha objetivo: ${DateFormat('dd/MM/yyyy').format(baseDay.add(Duration(days: d)))}',
              ),
            ),
          ),
        if (valid && d > 0 && widget.onSave != null)
          OutlinedButton(
            onPressed: _submitted == '$w/$g/$d/$_base'
                ? null
                : () async {
                    final draft = ForecastDraft(
                      baselineWeight: w,
                      gain: g,
                      days: d,
                      baselineDate: _base,
                    );
                    if (!draft.valid) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Revisa peso, fecha, días y ganancia del pronóstico.',
                          ),
                        ),
                      );
                      return;
                    }
                    final signature = '$w/$g/$d/$_base';
                    final id = _forecastIds.putIfAbsent(
                      signature,
                      () => const Uuid().v4(),
                    );
                    setState(() => _submitted = signature);
                    final saved = await widget.onSave!(id, draft);
                    if (!saved && mounted && _submitted == signature) {
                      setState(() => _submitted = null);
                    }
                  },
            child: const Text('Guardar pronóstico en expediente'),
          ),
        const SizedBox(height: 20),
        Text('Peso objetivo', style: Theme.of(context).textTheme.titleLarge),
        _field('Peso objetivo (kg)', _target),
        Text(
          target == null
              ? 'Completa los datos. Una GMD no positiva no alcanza un objetivo superior.'
              : target == 0
              ? 'Ya alcanzó el peso objetivo.'
              : '$target días estimados desde la fecha base${target <= 36500 ? " · ${DateFormat('dd/MM/yyyy').format(baseDay.add(Duration(days: target)))}" : ""}.',
        ),
        const SizedBox(height: 20),
        Text(
          'Rentabilidad de venta (MXN)',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        _field('Precio actual por kg', _price),
        _field('Precio futuro por kg (opcional)', _future),
        _field('Costo diario por animal', _cost),
        if (result != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    result.net > 0
                        ? 'Esperar genera más valor'
                        : result.net < 0
                        ? 'Vender hoy genera más valor'
                        : 'Ambas opciones dan el mismo resultado',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_quote != null) ...[
                    Text(
                      '${_quote!.category} · ${money(w! * _quote!.minimum)} – ${money(w * _quote!.maximum)}',
                    ),
                    if (_future.text.isEmpty &&
                        result.days > 0 &&
                        _quote!.nextThreshold != null &&
                        result.projected >= _quote!.nextThreshold!)
                      Text(
                        'Siguiente categoría ${_quote!.nextCategory}: ${money(result.futurePrice)}/kg${_quote!.nextMinimum == null ? '' : ' · desde ${money(result.projected * _quote!.nextMinimum!)}'}${_quote!.nextMaximum == null ? '' : ' · hasta ${money(result.projected * _quote!.nextMaximum!)}'}',
                      ),
                  ],
                  Text('Venta base: ${money(result.current)}'),
                  Text('Venta futura bruta: ${money(result.gross)}'),
                  Text('Costos: ${money(result.cost)}'),
                  Text(
                    'Venta futura neta: ${money(result.gross - result.cost)}',
                  ),
                  Text(
                    'Diferencia: ${money(result.net)}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (result.breakPrice != null)
                    Text(
                      'Precio de equilibrio: ${money(result.breakPrice!)}/kg',
                    ),
                  if (result.breakCost != null)
                    Text(
                      'Costo diario de equilibrio: ${money(result.breakCost!)}/día',
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 20),
        if (result != null) ...[
          Text(
            'Comparación de plazos',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const Text(
            'Cada plazo usa el precio supuesto o la categoría que alcanza el peso proyectado.',
          ),
          for (final period
              in (<int>{7, 15, 30, 45, 60, 90, result.days}.toList()..sort())
                  .map(
                    (n) => SaleScenario(
                      weight: result.weight,
                      gain: result.gain,
                      days: n,
                      price: result.price,
                      futurePrice: priceFor(n)!,
                      dailyCost: result.dailyCost,
                    ),
                  )
                  .where((s) => s.valid))
            ListTile(
              title: Text(
                '${period.days} días · ${period.projected.toStringAsFixed(1)} kg',
              ),
              trailing: Text(money(period.net)),
            ),
        ],
        Text(
          'Alimentación y lote',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        _field('Número de animales', _count),
        _field('Ración kg/animal/día', _ration),
        _field('Precio del alimento por kg', _feedPrice),
        _field('Días de alimentación (por defecto el plazo)', _feedDays),
        TextButton(
          onPressed: _saveDefaults,
          child: const Text('Guardar valores habituales'),
        ),
        if (feed)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Alimento total: ${(n * ration * feedDays).toStringAsFixed(1)} kg',
                  ),
                  Text('Costo por animal/día: ${money(ration * fp)}'),
                  Text('Costo total: ${money(n * ration * fp * feedDays)}'),
                  TextButton(
                    onPressed: () => setState(
                      () => _cost.text = (ration * fp).toStringAsFixed(2),
                    ),
                    child: const Text('Usar como costo diario'),
                  ),
                ],
              ),
            ),
          ),
        if (result != null && n != null && n > 0 && (result.net * n).isFinite)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Grupo homogéneo · $n ${n == 1 ? "animal" : "animales"}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text('Venta actual · ${money(result.current * n)}'),
                  Text('Venta futura bruta · ${money(result.gross * n)}'),
                  Text('Costo del plazo · ${money(result.cost * n)}'),
                  Text(
                    'Diferencia estimada · ${money(result.net * n)}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const Text(
                    'Supone el mismo peso, crecimiento y precio para todo el grupo.',
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        const Text(
          'Simulaciones lineales bajo los supuestos capturados. No garantizan crecimiento, precios ni ganancias. No sustituyen un presupuesto completo.',
        ),
      ],
    );
  }
}

class _QuotePanel extends StatefulWidget {
  const _QuotePanel({
    super.key,
    required this.snapshot,
    required this.access,
    required this.animals,
    this.lot,
    required this.onApply,
  });
  final ValueChanged<PriceQuote?> onApply;
  final InventorySnapshot snapshot;
  final AnalysisPreferences access;
  final List<InventoryAnimal> animals;
  final String? lot;
  @override
  State<_QuotePanel> createState() => _QuotePanelState();
}

class _QuotePanelState extends State<_QuotePanel> {
  List<PriceQuote> _quotes = [];
  String? _selected;
  bool _busy = false;
  String? _error;
  final _days = TextEditingController(text: '30'),
      _cost = TextEditingController(text: '0');
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _days.dispose();
    _cost.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final q = await widget.access.quotes(widget.snapshot);
      if (mounted) {
        setState(() {
          _quotes = q;
          if (!q.any((x) => x.id == _selected)) _selected = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _edit() async {
    final quote = await showDialog<PriceQuote>(
      context: context,
      builder: (_) => const _QuoteDialog(),
    );
    if (!mounted || quote == null) return;
    await _run(() => widget.access.saveQuote(widget.snapshot, quote));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final quote = _quotes.where((q) => q.id == _selected).firstOrNull,
        days = int.tryParse(_days.text),
        cost = double.tryParse(_cost.text);
    LotSaleResult? result;
    if (quote != null &&
        widget.lot != null &&
        days != null &&
        days >= 0 &&
        days <= 3650 &&
        cost != null &&
        cost.isFinite &&
        cost >= 0) {
      result = evaluateLot(widget.animals, widget.lot!, days, quote, cost);
    }
    final money = NumberFormat.currency(locale: 'es_MX', symbol: r'$');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Cotizaciones locales',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const Text(
              'Precios capturados por el usuario, no precios en tiempo real. Se guardan cifrados en este dispositivo.',
            ),
            DropdownButtonFormField<String>(
              key: ValueKey(_selected),
              initialValue: _selected ?? '',
              isExpanded: true,
              items: [
                const DropdownMenuItem(
                  value: '',
                  child: Text('Seleccionar cotización'),
                ),
                for (final q in _quotes)
                  DropdownMenuItem(
                    value: q.id,
                    child: Text(
                      '${q.category} · ${DateFormat('dd/MM/yyyy').format(DateTime.parse(q.date))} · ${q.average} MXN/kg',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (v) => setState(() => _selected = v == '' ? null : v),
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: _busy ? null : _edit,
                  child: const Text('Nueva cotización'),
                ),
                if (quote != null)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                            await widget.access.deleteQuote(
                              widget.snapshot,
                              quote.id,
                            );
                            widget.onApply(null);
                          }),
                    child: const Text('Eliminar'),
                  ),
              ],
            ),
            if (quote != null) ...[
              OutlinedButton(
                onPressed: () => widget.onApply(quote),
                child: const Text('Aplicar al escenario de venta'),
              ),
              Text(
                'Rango: ${quote.minimum}–${quote.maximum} MXN/kg · promedio ${quote.average}',
              ),
              if (DateTime.now().difference(DateTime.parse(quote.date)).inDays >
                  30)
                const Text(
                  'Cotización de más de 30 días: verifica su vigencia.',
                ),
              if (widget.lot != null) ...[
                Text(
                  'Rentabilidad individual agregada · ${widget.animals.firstOrNull?.optionLabels['lot']?[widget.lot] ?? widget.lot}',
                ),
                TextField(
                  controller: _days,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Plazo (días)'),
                ),
                TextField(
                  controller: _cost,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Costo diario por animal (MXN)',
                  ),
                ),
                if (result != null)
                  Text(
                    'Incluidos: ${result.included} · Excluidos por datos insuficientes: ${result.excluded}\nVenta actual: ${money.format(result.current)}\nVenta proyectada: ${money.format(result.gross)}\nCostos: ${money.format(result.cost)}\nDiferencia: ${money.format(result.net)}',
                  ),
              ],
            ],
            if (_error != null) Text(_error!),
            if (_busy) const LinearProgressIndicator(),
          ],
        ),
      ),
    );
  }
}

class _QuoteDialog extends StatefulWidget {
  const _QuoteDialog();
  @override
  State<_QuoteDialog> createState() => _QuoteDialogState();
}

class _QuoteDialogState extends State<_QuoteDialog> {
  final _nextCategory = TextEditingController(),
      _nextMin = TextEditingController(),
      _nextMax = TextEditingController();
  final _category = TextEditingController(),
      _min = TextEditingController(),
      _avg = TextEditingController(),
      _max = TextEditingController(),
      _threshold = TextEditingController(),
      _next = TextEditingController();
  DateTime _date = DateTime.now();
  String? _error;
  @override
  void dispose() {
    for (final c in [
      _category,
      _min,
      _avg,
      _max,
      _threshold,
      _next,
      _nextCategory,
      _nextMin,
      _nextMax,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  double? n(TextEditingController c) =>
      double.tryParse(c.text.trim().replaceAll(',', '.'));
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Nueva cotización'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _category,
            maxLength: 120,
            decoration: const InputDecoration(labelText: 'Categoría'),
          ),
          TextButton(
            onPressed: () async {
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
          TextField(
            controller: _nextCategory,
            maxLength: 120,
            decoration: const InputDecoration(
              labelText: 'Siguiente categoría (opcional)',
            ),
          ),
          for (final field in [
            ('Mínimo MXN/kg', _min),
            ('Promedio MXN/kg', _avg),
            ('Máximo MXN/kg', _max),
            ('Umbral siguiente categoría (opcional)', _threshold),
            ('Mínimo siguiente categoría', _nextMin),
            ('Promedio siguiente categoría', _next),
            ('Máximo siguiente categoría', _nextMax),
          ])
            TextField(
              controller: field.$2,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(labelText: field.$1),
            ),
          if (_error != null) Text(_error!),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: () {
          final q = PriceQuote(
            id: const Uuid().v4(),
            category: _category.text.trim(),
            date: DateFormat('yyyy-MM-dd').format(_date),
            minimum: n(_min) ?? double.nan,
            average: n(_avg) ?? double.nan,
            maximum: n(_max) ?? double.nan,
            nextThreshold: _threshold.text.trim().isEmpty
                ? null
                : n(_threshold) ?? double.nan,
            nextCategory: _nextCategory.text.trim(),
            nextMinimum: _nextMin.text.isEmpty
                ? null
                : n(_nextMin) ?? double.nan,
            nextMaximum: _nextMax.text.isEmpty
                ? null
                : n(_nextMax) ?? double.nan,
            nextAverage: _next.text.trim().isEmpty
                ? null
                : n(_next) ?? double.nan,
          );
          if (!q.valid) {
            setState(
              () => _error = 'Comprueba categoría, rango y siguiente precio.',
            );
            return;
          }
          Navigator.pop(context, q);
        },
        child: const Text('Guardar'),
      ),
    ],
  );
}

class _TargetRangeDialog extends StatefulWidget {
  const _TargetRangeDialog({this.minimum, this.maximum});
  final double? minimum, maximum;
  @override
  State<_TargetRangeDialog> createState() => _TargetRangeDialogState();
}

class _TargetRangeDialogState extends State<_TargetRangeDialog> {
  late final _min = TextEditingController(
        text: widget.minimum?.toString() ?? '',
      ),
      _max = TextEditingController(text: widget.maximum?.toString() ?? '');
  String? _error;
  @override
  void dispose() {
    _min.dispose();
    _max.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Rango de peso objetivo'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _min,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Mínimo (kg)'),
        ),
        TextField(
          controller: _max,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Máximo (kg)'),
        ),
        const Text('Deja ambos campos vacíos para quitar el objetivo.'),
        if (_error != null) Text(_error!),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: () {
          if (_min.text.trim().isEmpty && _max.text.trim().isEmpty) {
            Navigator.pop(context, <double?>[null, null]);
            return;
          }
          final lo = double.tryParse(_min.text.replaceAll(',', '.')),
              hi = double.tryParse(_max.text.replaceAll(',', '.'));
          if (lo == null ||
              hi == null ||
              !lo.isFinite ||
              !hi.isFinite ||
              lo < 0 ||
              hi > 100000 ||
              lo > hi) {
            setState(() => _error = 'Rango inválido');
            return;
          }
          Navigator.pop(context, <double?>[lo, hi]);
        },
        child: const Text('Guardar'),
      ),
    ],
  );
}
