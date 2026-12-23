import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';

class CollectionChoiceChip<T> extends StatelessWidget {
  const CollectionChoiceChip({
    super.key,
    required this.title,
    required this.icon,
    required this.options,
    required this.selectedValue,
    required this.isSelected,
    required this.onSelected,
    this.label,
    this.semanticLabel,
    this.tooltip,
  });

  const CollectionChoiceChip.sort({
    super.key,
    required this.title,
    required this.options,
    required this.selectedValue,
    required this.isSelected,
    required this.onSelected,
    this.semanticLabel,
  }) : icon = Icons.sort_rounded,
       tooltip = title,
       label = null;

  final String title;
  final String? label;
  final String? semanticLabel;
  final String? tooltip;
  final IconData icon;
  final List<CollectionChoice<T>> options;
  final T? selectedValue;
  final bool isSelected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final selected = options.where((option) => option.value == selectedValue).firstOrNull;

    return CollectionFilterChip(
      label: label ?? selected?.label ?? title,
      semanticLabel: semanticLabel ?? title,
      tooltip: tooltip,
      icon: icon,
      isSelected: isSelected,
      onPressed: () => _select(context),
    );
  }

  Future<void> _select(BuildContext context) async {
    final result = await showModalBottomSheet<T>(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      useSafeArea: true,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (_) => _SingleSelectionSheet<T>(title: title, options: options, selectedValue: selectedValue),
    );

    if (!context.mounted || result == null || result == selectedValue) {
      return;
    }

    onSelected(result);
  }
}

class CollectionChoice<T> {
  final T value;
  final String label;
  final IconData? icon;

  const CollectionChoice({required this.value, required this.label, this.icon});
}

class _SingleSelectionSheet<T> extends StatelessWidget {
  final String title;
  final List<CollectionChoice<T>> options;
  final T? selectedValue;

  const _SingleSelectionSheet({required this.title, required this.options, required this.selectedValue});

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      header: Text(title),
      scrollable: false,
      contentPadding: EdgeInsets.zero,
      body: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: options.length,
        itemBuilder: (context, index) {
          final option = options[index];
          final isSelected = option.value == selectedValue;

          return ListTile(
            selected: isSelected,
            leading: option.icon == null ? null : Icon(option.icon),
            title: Text(option.label),
            trailing: isSelected ? const Icon(Icons.check_rounded) : null,
            onTap: () => Navigator.of(context).pop(option.value),
          );
        },
      ),
    );
  }
}
