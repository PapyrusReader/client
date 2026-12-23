import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/collection_choice_chip.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/shared/app_motion_control.dart';

class CollectionMultiChoiceChip<T> extends StatelessWidget {
  const CollectionMultiChoiceChip({
    super.key,
    required this.category,
    required this.title,
    required this.icon,
    required this.options,
    required this.selectedValues,
    required this.onSelected,
    this.semanticLabel,
    this.label,
    this.maxLabelWidth,
    this.searchable = false,
  });

  final String category;
  final String title;
  final String? semanticLabel;
  final String? label;
  final double? maxLabelWidth;
  final IconData icon;
  final List<CollectionChoice<T>> options;
  final Set<T> selectedValues;
  final ValueChanged<Set<T>> onSelected;
  final bool searchable;

  @override
  Widget build(BuildContext context) => CollectionFilterChip(
    maxLabelWidth: maxLabelWidth,
    label: label ?? _multiSelectionLabel(category, selectedValues, options),
    semanticLabel: semanticLabel ?? category,
    icon: icon,
    isSelected: selectedValues.isNotEmpty,
    tooltip: 'Filter by ${(semanticLabel ?? category).toLowerCase()}',
    onPressed: () async {
      final result = await _showMultiSelectionSheet<T>(
        context,
        title: title,
        options: options,
        selectedValues: selectedValues,
        searchable: searchable,
      );

      if (context.mounted && result != null && !setEquals(result, selectedValues)) {
        onSelected(result);
      }
    },
  );

  static String _multiSelectionLabel<T>(String category, Set<T> selectedValues, List<CollectionChoice<T>> options) {
    if (selectedValues.isEmpty) {
      return category;
    }

    if (selectedValues.length > 1) {
      return '$category · ${selectedValues.length}';
    }

    final selectedValue = selectedValues.first;

    for (final option in options) {
      if (option.value == selectedValue) {
        return option.label;
      }
    }

    return category;
  }
}

class _MultiSelectionSheet<T> extends StatefulWidget {
  final String title;
  final List<CollectionChoice<T>> options;
  final Set<T> selectedValues;
  final bool searchable;

  const _MultiSelectionSheet({
    required this.title,
    required this.options,
    required this.selectedValues,
    required this.searchable,
  });

  @override
  State<_MultiSelectionSheet<T>> createState() => _MultiSelectionSheetState<T>();
}

class _MultiSelectionSheetState<T> extends State<_MultiSelectionSheet<T>> {
  late final Set<T> _selectedValues = Set.of(widget.selectedValues);
  String _searchQuery = '';

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = _searchQuery.trim().toLowerCase();

    final visibleOptions = normalizedQuery.isEmpty
        ? widget.options
        : widget.options.where((option) => option.label.toLowerCase().contains(normalizedQuery)).toList();

    return AppBottomSheet(
      header: Text(widget.title),
      scrollable: false,
      contentPadding: EdgeInsets.zero,
      footer: BottomSheetFormActions(
        onCancel: () => Navigator.of(context).pop(),
        onSave: () => Navigator.of(context).pop(Set<T>.of(_selectedValues)),
        saveLabel: 'Apply',
      ),
      body: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.searchable)
              Padding(
                padding: const EdgeInsets.fromLTRB(Spacing.md, Spacing.md, Spacing.md, 0),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: 'Search ${widget.title.toLowerCase()}...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                  ),
                  onChanged: (query) => setState(() => _searchQuery = query),
                ),
              ),
            if (visibleOptions.isEmpty)
              const Padding(padding: EdgeInsets.symmetric(horizontal: 24, vertical: 40), child: Text('No matches'))
            else
              ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
                itemCount: visibleOptions.length,
                itemBuilder: (context, index) {
                  final option = visibleOptions[index];
                  final isSelected = _selectedValues.contains(option.value);

                  return AppMotionControl(
                    value: isSelected,
                    builder: (focusNode) => CheckboxListTile(
                      focusNode: focusNode,
                      value: isSelected,
                      secondary: option.icon == null ? null : Icon(option.icon),
                      title: Text(option.label),
                      controlAffinity: ListTileControlAffinity.trailing,
                      onChanged: (_) {
                        setState(() {
                          if (isSelected) {
                            _selectedValues.remove(option.value);
                          } else {
                            _selectedValues.add(option.value);
                          }
                        });
                      },
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

Future<Set<T>?> _showMultiSelectionSheet<T>(
  BuildContext context, {
  required String title,
  required List<CollectionChoice<T>> options,
  required Set<T> selectedValues,
  bool searchable = false,
}) {
  return showModalBottomSheet<Set<T>>(
    sheetAnimationStyle: AppMotion.animationStyle(context),
    context: context,
    useSafeArea: true,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: false,
    builder: (_) =>
        _MultiSelectionSheet<T>(title: title, options: options, selectedValues: selectedValues, searchable: searchable),
  );
}
