import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

typedef ActivityFilterOption = ({String id, String title, String detail});

class ActivitySearchFilter extends StatelessWidget {
  const ActivitySearchFilter({
    super.key,
    required this.width,
    required this.label,
    required this.resetLabel,
    required this.selectedId,
    required this.selectedLabel,
    required this.options,
    required this.onChanged,
  });

  final double width;
  final String label;
  final String resetLabel;
  final String? selectedId;
  final String? selectedLabel;
  final Iterable<ActivityFilterOption> Function(String query) options;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final popup = theme.popupMenuTheme;
    final shape = popup.shape;
    final menuWidth = (MediaQuery.sizeOf(context).width - 2 * Spacing.md).clamp(0.0, 360.0);

    return SizedBox(
      width: width,
      child: MenuAnchor(
        consumeOutsideTap: true,
        crossAxisUnconstrained: false,
        reservedPadding: const EdgeInsets.all(Spacing.md),
        alignmentOffset: const Offset(0, Spacing.xs),
        style: MenuStyle(
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          backgroundColor: WidgetStatePropertyAll(popup.color),
          elevation: WidgetStatePropertyAll(popup.elevation),
          shape: shape is OutlinedBorder ? WidgetStatePropertyAll(shape) : null,
        ),
        menuChildren: [
          SizedBox(
            width: menuWidth,
            child: _SearchMenu(filter: this),
          ),
        ],
        builder: (context, menu, _) => InkWell(
          onTap: () => menu.isOpen ? menu.close() : menu.open(),
          child: InputDecorator(
            isFocused: menu.isOpen,
            decoration: InputDecoration(labelText: label),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    selectedLabel ?? resetLabel,
                    style: theme.textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: Spacing.xs),
                  child: Icon(
                    menu.isOpen ? Icons.arrow_drop_up : Icons.arrow_drop_down,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchMenu extends StatefulWidget {
  const _SearchMenu({required this.filter});

  final ActivitySearchFilter filter;

  @override
  State<_SearchMenu> createState() => _SearchMenuState();
}

class _SearchMenuState extends State<_SearchMenu> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filter = widget.filter;
    final noun = filter.label.toLowerCase();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.all(Spacing.sm),
          child: TextField(
            autofocus: true,
            decoration: InputDecoration(hintText: 'Search ${noun}s', prefixIcon: const Icon(Icons.search)),
            onChanged: (value) => setState(() => _query = value.trim().toLowerCase()),
          ),
        ),
        _results(context),
      ],
    );
  }

  Widget _results(BuildContext context) {
    final filter = widget.filter;
    final matches = filter.options(_query).iterator;
    final loaded = <ActivityFilterOption>[];
    final extent = MediaQuery.textScalerOf(context).scale(40) + Spacing.md;

    final height = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    final maxHeight = (height - 120).clamp(84.0, 308.0);

    // Probe only the visible rows so short menus fit their contents.
    void loadThrough(int index) {
      while (loaded.length < index && matches.moveNext()) {
        loaded.add(matches.current);
      }
    }

    loadThrough((maxHeight / extent).ceil());
    final rows = loaded.isEmpty ? 2 : loaded.length + 1;

    return SizedBox(
      height: (rows * extent).clamp(0, maxHeight),
      child: ListView.builder(
        key: ValueKey(_query),
        primary: false,
        padding: EdgeInsets.zero,
        itemExtent: extent,
        itemBuilder: (context, index) {
          if (index == 0) {
            return _option(null, filter.resetLabel, '');
          }

          loadThrough(index);

          if (loaded.length < index) {
            if (index == 1) {
              return Center(child: Text('No ${filter.label.toLowerCase()}s found'));
            }

            return null;
          }

          final option = loaded[index - 1];
          return _option(option.id, option.title, option.detail);
        },
      ),
    );
  }

  Widget _option(String? id, String title, String detail) {
    final selected = widget.filter.selectedId == id;
    final theme = Theme.of(context);

    return InkWell(
      onTap: () {
        MenuController.maybeOf(context)?.close();
        widget.filter.onChanged(id);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Spacing.md),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.bodyLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (detail.isNotEmpty)
                    Text(
                      detail,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            if (selected) Icon(Icons.check, color: theme.colorScheme.primary, size: IconSizes.small),
          ],
        ),
      ),
    );
  }
}
