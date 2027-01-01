import 'package:material_ui/material_ui.dart';

import '../../domain/inventory.dart';
import 'tag_scanner.dart';

/// Analysis and parent selection can both involve the entire herd. Keep one
/// visible row in the form and build search results only as they enter view.
class AnimalSelector extends StatelessWidget {
  const AnimalSelector({
    super.key,
    required this.animals,
    required this.value,
    required this.label,
    required this.onChanged,
    this.emptyLabel = 'Sin seleccionar',
    this.validator,
  });
  final List<InventoryAnimal> animals;
  final String value, label, emptyLabel;
  final ValueChanged<String>? onChanged;
  final FormFieldValidator<String>? validator;

  @override
  Widget build(BuildContext context) => FormField<String>(
    key: ValueKey((label, value)),
    initialValue: value,
    validator: validator,
    enabled: onChanged != null,
    builder: (state) {
      final selected = animals.where((a) => a.id == value).firstOrNull;
      final name = value.isEmpty
          ? emptyLabel
          : selected == null
          ? '$value (actual)'
          : _title(selected);
      return Semantics(
        button: true,
        child: InkWell(
          onTap: onChanged == null
              ? null
              : () async {
                  final result =
                      await Navigator.of(
                        context,
                        rootNavigator: true,
                      ).push<String>(
                        MaterialPageRoute(
                          builder: (_) => _SearchPage(
                            animals: animals,
                            title: label.replaceFirst(RegExp(r' \*$'), ''),
                            selected: value,
                            emptyLabel: emptyLabel,
                          ),
                        ),
                      );
                  if (result != null && context.mounted && state.mounted) {
                    state.didChange(result);
                    onChanged?.call(result);
                  }
                },
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              enabled: onChanged != null,
              border: const OutlineInputBorder(),
              errorText: state.errorText,
              suffixIcon: const Icon(Icons.search),
            ),
            child: Text(name, overflow: TextOverflow.ellipsis, maxLines: 1),
          ),
        ),
      );
    },
  );
}

String _title(InventoryAnimal a) {
  final label = [
    a.value('tag'),
    a.value('name'),
  ].where((s) => s.isNotEmpty).join(' · ');
  return label.isEmpty ? a.title : label;
}

class _SearchPage extends StatefulWidget {
  const _SearchPage({
    required this.animals,
    required this.selected,
    required this.title,
    required this.emptyLabel,
  });
  final List<InventoryAnimal> animals;
  final String title, selected, emptyLabel;
  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> {
  final _query = TextEditingController();
  late final _entries = [
    for (final a in widget.animals) (animal: a, text: a.searchText),
  ];
  late List<InventoryAnimal> matches = widget.animals;
  final _list = ScrollController();

  void _filter(String value) {
    final terms = inventoryTerms(value);
    setState(
      () => matches = terms.isEmpty
          ? widget.animals
          : [
              for (final item in _entries)
                if (terms.every(item.text.contains)) item.animal,
            ],
    );
    if (_list.hasClients) _list.jumpTo(0);
  }

  @override
  void dispose() {
    _query.dispose();
    _list.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _query,
              onChanged: _filter,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                hintText: 'Arete, nombre, raza o lote',
                prefixIcon: IconButton(
                  tooltip: 'Escanear arete',
                  icon: const Icon(Icons.qr_code_scanner),
                  onPressed: () async {
                    final tag = await scanTag(context);
                    if (mounted && tag != null) {
                      _query.text = tag;
                      _filter(tag);
                    }
                  },
                ),
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Limpiar búsqueda',
                        onPressed: () {
                          _query.clear();
                          _filter('');
                        },
                        icon: const Icon(Icons.clear),
                      ),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _list,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: matches.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  if (_query.text.trim().isEmpty) {
                    return ListTile(
                      title: Text(widget.emptyLabel),
                      leading: const Icon(Icons.edit_outlined),
                      selected: widget.selected.isEmpty,
                      onTap: () => Navigator.pop(context, ''),
                    );
                  }
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      matches.isEmpty
                          ? 'No hay coincidencias. Prueba con otro arete.'
                          : '${matches.length} ${matches.length == 1 ? "resultado" : "resultados"}',
                    ),
                  );
                }
                final a = matches[i - 1];
                return ListTile(
                  selected: a.id == widget.selected,
                  title: Text(_title(a)),
                  subtitle: Text(
                    [
                      a.value('sex'),
                      a.display('breed'),
                      a.display('lot'),
                      if (!a.active) a.statusLabel,
                    ].where((s) => s.isNotEmpty).join(' · '),
                  ),
                  trailing: a.id == widget.selected
                      ? const Icon(Icons.check_circle)
                      : null,
                  onTap: () => Navigator.pop(context, a.id),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
