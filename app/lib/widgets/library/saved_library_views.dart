import 'package:flutter/material.dart';
import 'package:papyrus/models/library_view.dart';
import 'package:papyrus/providers/saved_views_provider.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';

CollectionFilterChip buildSavedViewsChip(
  BuildContext context,
  SavedViewsProvider<CollectionView> provider, {
  VoidCallback? onApplied,
}) => CollectionFilterChip(
  label: provider.activeViewName ?? 'Views',
  semanticLabel: 'Views',
  icon: Icons.bookmarks_outlined,
  isSelected: provider.activeViewName != null,
  tooltip: 'Switch view',
  maxLabelWidth: (MediaQuery.sizeOf(context).width * .35).clamp(0, 180).toDouble(),
  onPressed: () async {
    final applied = await showSavedLibraryViews(context, provider);

    if (applied == true && context.mounted) {
      onApplied?.call();
    }
  },
);

Future<String?> _promptLibraryViewName(
  BuildContext context,
  SavedViewsProvider<CollectionView> library, {
  String? original,
}) {
  final scope = library.viewScope;
  final form = GlobalKey<FormState>();
  var name = original ?? '';

  return showDialog<String>(
    animationStyle: AppMotion.animationStyle(context),
    context: context,
    builder: (context) {
      void submit() {
        if (scope != library.viewScope) {
          Navigator.pop(context);
        } else if (form.currentState!.validate()) {
          Navigator.pop(context, name.trim());
        }
      }

      return AlertDialog(
        title: Text(original == null ? 'Create new' : 'Rename view'),
        content: Form(
          key: form,
          child: TextFormField(
            autofocus: true,
            initialValue: name,
            decoration: const InputDecoration(labelText: 'View name'),
            textInputAction: TextInputAction.done,
            onChanged: (value) => name = value,
            onFieldSubmitted: (_) => submit(),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Enter a name';
              }

              return library.nameAvailable(value, except: original) ? null : 'A view with this name already exists';
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: submit, child: Text(original == null ? 'Create' : 'Rename')),
        ],
      );
    },
  );
}

Future<bool?> _confirmViewDeletion(BuildContext context, String name) => showDialog<bool>(
  context: context,
  animationStyle: AppMotion.animationStyle(context),
  builder: (context) => AlertDialog(
    title: Text('Delete “$name”?'),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Delete'),
      ),
    ],
  ),
);

Future<bool> _writeLibraryView(BuildContext context, Future<void> Function() write) async {
  try {
    await write();
    return true;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not save your library views.')));
    }

    return false;
  }
}

enum _ViewAction { rename, delete }

Future<bool?> showSavedLibraryViews(BuildContext context, SavedViewsProvider<CollectionView> library) {
  final scope = library.viewScope;

  Future<void> createView(BuildContext context) async {
    final name = await _promptLibraryViewName(context, library);

    if (name == null || !context.mounted || library.viewScope != scope) {
      return;
    }

    final saved = await _writeLibraryView(context, () => library.saveView(name));

    if (saved && context.mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, true);
    }
  }

  return showModalBottomSheet<bool>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    sheetAnimationStyle: AppMotion.animationStyle(context),
    builder: (context) => ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final sameScope = library.viewScope == scope;
        final names = sameScope ? library.savedViewNames.toList() : <String>[];

        return AppBottomSheet(
          title: 'Views',
          contentPadding: const EdgeInsets.symmetric(vertical: Spacing.sm),
          body: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final name in names)
                ListTile(
                  selected: library.activeViewName == name,
                  title: Text(name),
                  leading: Icon(library.activeViewName == name ? Icons.check_rounded : Icons.bookmarks_outlined),
                  onTap: () async {
                    if (scope != library.viewScope) {
                      return;
                    }

                    final saved = await _writeLibraryView(context, () => library.selectView(name));

                    if (saved && context.mounted && ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.pop(context, true);
                    }
                  },
                  trailing: PopupMenuButton<_ViewAction>(
                    tooltip: 'Manage $name',
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: _ViewAction.rename, child: Text('Rename')),
                      PopupMenuItem(value: _ViewAction.delete, child: Text('Delete')),
                    ],
                    onSelected: (action) async {
                      if (scope != library.viewScope) {
                        return;
                      }

                      switch (action) {
                        case _ViewAction.rename:
                          final newName = await _promptLibraryViewName(context, library, original: name);

                          if (newName != null && context.mounted && scope == library.viewScope) {
                            await _writeLibraryView(context, () => library.renameView(name, newName));
                          }
                        case _ViewAction.delete:
                          final confirmed = await _confirmViewDeletion(context, name);

                          if (confirmed != true || !context.mounted || library.viewScope != scope) {
                            return;
                          }

                          final saved = await _writeLibraryView(context, () => library.deleteView(name));

                          if (saved &&
                              context.mounted &&
                              library.savedViewNames.isEmpty &&
                              ModalRoute.of(context)?.isCurrent == true) {
                            Navigator.pop(context);
                          }
                      }
                    },
                  ),
                ),
              if (sameScope)
                ListTile(
                  leading: const Icon(Icons.bookmark_add_outlined),
                  title: const Text('Create new'),
                  onTap: () => createView(context),
                ),
            ],
          ),
        );
      },
    ),
  );
}
