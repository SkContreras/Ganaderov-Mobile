import 'dart:math' as math;
import 'dart:ui' as ui show TextDirection;

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/productive_analysis.dart';

/// Measurements use calendar days. A user-entered baseline and a projection
/// belong to a separate series and must never modify the historical line.
class GrowthChart extends StatefulWidget {
  const GrowthChart({
    super.key,
    required this.history,
    required this.baseline,
    required this.forecast,
  });

  final List<WeightPoint> history;
  final WeightPoint? baseline, forecast;

  @override
  State<GrowthChart> createState() => _GrowthChartState();
}

typedef _Sample = ({String label, DateTime date, double weight});

class _GrowthChartState extends State<GrowthChart> {
  _Sample? inspected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    _Sample sample(WeightPoint p, String label) => (
      label: label,
      date: DateTime.utc(p.date.year, p.date.month, p.date.day),
      weight: p.weight,
    );
    final history = [for (final p in widget.history) sample(p, 'Pesaje')];
    final plan = [
      if (widget.baseline != null) sample(widget.baseline!, 'Base'),
      if (widget.forecast != null) sample(widget.forecast!, 'Estimación'),
    ];
    final points = [...history, ...plan];
    if (points.isEmpty) return const SizedBox.shrink();
    final selected = points.contains(inspected) ? inspected! : points.last;
    final graph = _GrowthPlot(history, plan, selected, colors);
    final label =
        '${selected.label} · ${DateFormat('dd/MM/yyyy').format(selected.date)} · ${selected.weight.toStringAsFixed(1)} kg';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Historial y proyección',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                if (history.isNotEmpty)
                  Text('● Pesajes', style: TextStyle(color: colors.primary)),
                if (plan.isNotEmpty)
                  Text(
                    plan.length == 1 ? '◇ Base' : '◇ Base  ┄  Estimación',
                    style: TextStyle(color: colors.tertiary),
                  ),
              ],
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final size = Size(constraints.maxWidth, 172);
                return Semantics(
                  image: true,
                  label: 'Peso en kilogramos. $label',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (tap) {
                      if (size.width < 115) return;
                      final nearest = graph.nearest(tap.localPosition, size);
                      if (mounted) setState(() => inspected = nearest);
                    },
                    child: RepaintBoundary(
                      child: CustomPaint(painter: graph, size: size),
                    ),
                  ),
                );
              },
            ),
            Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            if (points.length > 1)
              const Text('Toca un punto para ver su fecha y peso.'),
          ],
        ),
      ),
    );
  }
}

class _GrowthPlot extends CustomPainter {
  _GrowthPlot(this.history, this.plan, this.selected, this.colors);
  final List<_Sample> history, plan;
  final _Sample selected;
  final ColorScheme colors;
  late final points = [...history, ...plan];
  late final first = points
      .map((p) => p.date)
      .reduce((a, b) => a.isBefore(b) ? a : b);
  late final last = points
      .map((p) => p.date)
      .reduce((a, b) => a.isAfter(b) ? a : b);
  late final low = points.map((p) => p.weight).reduce(math.min);
  late final high = points.map((p) => p.weight).reduce(math.max);
  late final days = last.difference(first).inDays;
  late final pad = math.max(1.0, (high - low) * .12);
  late final min = math.max(0.0, low - pad), max = high + pad;

  Offset location(_Sample p, Size size) => Offset(
    50 +
        (size.width - 60) *
            (days == 0 ? .5 : p.date.difference(first).inDays / days),
    14 + (size.height - 42) * (1 - (p.weight - min) / (max - min)),
  );

  _Sample nearest(Offset tap, Size size) {
    double distance(_Sample p) => (tap - location(p, size)).distanceSquared;
    return points.reduce((a, b) => distance(a) < distance(b) ? a : b);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 115 || !size.width.isFinite) return;
    final grid = Paint()
      ..color = colors.outlineVariant
      ..strokeWidth = 1;
    void label(String text, double x, double y, {bool end = false}) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset(end ? x - painter.width : x, y - painter.height / 2),
      );
      painter.dispose();
    }

    for (var i = 0; i <= 4; i++) {
      final y = 14.0 + (size.height - 42) * i / 4;
      final value = max - (max - min) * i / 4;
      canvas.drawLine(Offset(48, y), Offset(size.width - 6, y), grid);
      label(
        NumberFormat(max - min < 5 ? '0.0' : '0').format(value),
        42,
        y,
        end: true,
      );
    }
    final date = DateFormat('dd/MM/yy');
    label(date.format(first), 46, size.height - 11);
    if (days > 0 && size.width > 156) {
      label(date.format(last), size.width - 4, size.height - 11, end: true);
    }

    final line = Paint()
      ..color = colors.primary
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final point = Paint()..color = colors.primary;
    if (history.isNotEmpty) {
      final path = Path();
      for (var i = 0; i < history.length; i++) {
        final pos = location(history[i], size);
        if (i == 0) {
          path.moveTo(pos.dx, pos.dy);
        } else {
          path.lineTo(pos.dx, pos.dy);
        }
        canvas.drawCircle(pos, 3, point);
      }
      canvas.drawPath(path, line);
    }
    if (plan.isNotEmpty) {
      line.color = colors.tertiary;
      final start = location(plan.first, size);
      canvas.drawPath(
        Path()
          ..moveTo(start.dx, start.dy - 5)
          ..relativeLineTo(5, 5)
          ..relativeLineTo(-5, 5)
          ..relativeLineTo(-5, -5)
          ..close(),
        line,
      );
      if (plan.length == 2) {
        final finish = location(plan.last, size);
        final delta = finish - start;
        final length = delta.distance;
        for (double x = 0; x < length; x += 9) {
          canvas.drawLine(
            start + delta * (x / length),
            start + delta * (math.min(x + 5, length) / length),
            line,
          );
        }
        canvas.drawCircle(finish, 4, point..color = colors.tertiary);
      }
    }
    canvas.drawCircle(
      location(selected, size),
      7,
      line
        ..color = colors.onSurface
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _GrowthPlot old) {
    if (old.colors != colors ||
        old.selected != selected ||
        old.points.length != points.length) {
      return true;
    }
    for (var i = 0; i < points.length; i++) {
      if (old.points[i] != points[i]) return true;
    }
    return false;
  }
}
