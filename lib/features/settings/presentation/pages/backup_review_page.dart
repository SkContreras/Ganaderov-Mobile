import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../domain/ranch_backup.dart';

typedef BackupOutcome = ({bool complete, String message});

/// An immutable selection of records from one file. Only a reviewed operation
/// can mark a row complete. Returning to the file picker starts a new review.
class BackupReviewPage extends StatefulWidget {
  const BackupReviewPage({
    super.key,
    required this.ranchName,
    required this.items,
    required this.onReview,
  });

  final String ranchName;
  final List<BackupItem> items;
  final Future<BackupOutcome?> Function(BuildContext, BackupItem, String)
  onReview;

  @override
  State<BackupReviewPage> createState() => _BackupReviewPageState();
}

class _BackupReviewPageState extends State<BackupReviewPage> {
  late final index = BackupIndex(widget.items);
  late List<BackupItem> filtered = widget.items;
  final done = <BackupItem>{};
  final search = TextEditingController();
  final scroll = ScrollController();
  bool busy = false;
  String message =
      'Revisa primero las fichas. Abrir la copia no aplica cambios.';

  @override
  void dispose() {
    scroll.dispose();
    search.dispose();
    super.dispose();
  }

  void filter(String query) {
    setState(
      () =>
          filtered = query.trim().isEmpty ? widget.items : index.search(query),
    );
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  Future<void> review(BackupItem item) async {
    if (busy || done.contains(item)) return;
    FocusScope.of(context).unfocus();
    setState(() => busy = true);
    try {
      final result = await widget.onReview(context, item, index.title(item));
      if (!mounted || result == null) return;
      if (result.complete) done.add(item);
      message = result.message;
    } on StateError catch (e) {
      message = e.message;
    } on FormatException {
      message = 'El registro de la copia tiene un formato incompatible.';
    } catch (_) {
      message = 'No se pudo completar la revisión. Comprueba la conexión y los permisos del rancho.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final total = widget.items.length;
    final showProgress = busy && ModalRoute.isCurrentOf(context) == true;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Revisar copia'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(4),
          child: LinearProgressIndicator(
            minHeight: 4,
            value: showProgress
                ? null
                : (total == 0 ? 0.0 : done.length / total),
          ),
        ),
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Reserve the same space for success, errors and cancellation. A
            // taller message remains scrollable at large Android text sizes.
            final statusHeight = math.min(
              constraints.maxHeight * .27,
              22 + MediaQuery.textScalerOf(context).scale(14) * 4.5,
            );
            return Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: scroll,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    itemCount: filtered.isEmpty ? 2 : filtered.length + 1,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              widget.ranchName,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 4),
                            Text('${done.length} de $total revisados'),
                            TextField(
                              controller: search,
                              onChanged: filter,
                              decoration: InputDecoration(
                                prefixIcon: const Icon(Icons.search),
                                hintText: 'Arete, nombre o actividad',
                                suffixIcon: search.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: 'Limpiar búsqueda',
                                        onPressed: () {
                                          search.clear();
                                          filter('');
                                        },
                                        icon: const Icon(Icons.clear),
                                      ),
                              ),
                            ),
                          ],
                        );
                      }
                      if (filtered.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.only(top: 16),
                          child: Text('No hay coincidencias en la copia.'),
                        );
                      }
                      final item = filtered[i - 1];
                      final reviewed = done.contains(item);
                      return ListTile(
                        key: ValueKey((item.kind, item.id)),
                        contentPadding: EdgeInsets.zero,
                        title: Text(index.title(item)),
                        subtitle: Text(reviewed ? 'Revisado' : 'Por revisar'),
                        trailing: reviewed
                            ? Icon(
                                Icons.check_circle_outline,
                                color: colors.primary,
                              )
                            : const Icon(Icons.chevron_right),
                        onTap: busy || reviewed ? null : () => review(item),
                      );
                    },
                  ),
                ),
                SizedBox(
                  height: statusHeight,
                  width: double.infinity,
                  child: ColoredBox(
                    color: colors.surfaceContainer,
                    child: SingleChildScrollView(
                      key: ValueKey(message),
                      primary: false,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: Semantics(liveRegion: true, child: Text(message)),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
