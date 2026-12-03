import 'package:flutter/material.dart';

import '../models/ward_schema.dart';

class _All {
  const _All();
}

/// Bottom sheet listing the distinct values of a filter column, with a
/// search box and an "All" option. Pops with:
///  * the chosen value (Object) to filter by,
///  * [FilterValueSheet.all] for "All" (clear the filter),
///  * null if dismissed.
class FilterValueSheet extends StatefulWidget {
  const FilterValueSheet({
    super.key,
    required this.title,
    required this.values,
    required this.selected,
  });

  /// Returned for the "All" option.
  static const Object all = _All();

  final String title;
  final Future<List<FilterOption>> values;
  final Object? selected;

  static Future<Object?> show(
    BuildContext context, {
    required String title,
    required Future<List<FilterOption>> values,
    required Object? selected,
  }) {
    return showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          FilterValueSheet(title: title, values: values, selected: selected),
    );
  }

  @override
  State<FilterValueSheet> createState() => _FilterValueSheetState();
}

class _FilterValueSheetState extends State<FilterValueSheet> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SizedBox(
        height: media.size.height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(widget.title,
                    style: Theme.of(context).textTheme.titleLarge),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                enableIMEPersonalizedLearning: false,
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search values',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) =>
                    setState(() => _search = v.trim().toLowerCase()),
              ),
            ),
            Expanded(
              child: FutureBuilder<List<FilterOption>>(
                future: widget.values,
                builder: (context, snap) {
                  if (snap.hasError) {
                    return const Center(child: Text('Could not load values.'));
                  }
                  if (!snap.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final shown = [
                    for (final v in snap.data!)
                      if (_search.isEmpty ||
                          v.label.toLowerCase().contains(_search))
                        v
                  ];
                  return ListView.builder(
                    itemCount: shown.length + 1,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return ListTile(
                          leading: const Icon(Icons.clear_all),
                          title: const Text('All'),
                          selected: widget.selected == null,
                          onTap: () =>
                              Navigator.pop(context, FilterValueSheet.all),
                        );
                      }
                      final v = shown[i - 1];
                      final sel = widget.selected != null &&
                          '${widget.selected}' == '${v.value}';
                      return ListTile(
                        title: Text(v.label),
                        selected: sel,
                        trailing: sel ? const Icon(Icons.check) : null,
                        onTap: () => Navigator.pop(context, v.value),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
