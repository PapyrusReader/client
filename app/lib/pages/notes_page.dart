import 'package:papyrus/widgets/shared/app_drawer.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/note.dart';
import 'package:papyrus/providers/notes_provider.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/reader/reader_navigation.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/book_group_list.dart';
import 'package:papyrus/widgets/book_details/note_action_sheet.dart';
import 'package:papyrus/widgets/book_details/note_card.dart';
import 'package:papyrus/widgets/book_details/note_dialog.dart';
import 'package:papyrus/widgets/library/library_drawer.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/app_motion_control.dart';

/// Notes page showing all notes across all books.
///
/// Features search, tag filtering, sorting, and grouping by book.
class NotesPage extends StatefulWidget {
  const NotesPage({super.key});

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  late NotesProvider _provider;
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _provider = NotesProvider();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dataStore = context.read<DataStore>();
    _provider.attach(dataStore);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _provider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _provider,
      child: Consumer<NotesProvider>(
        builder: (context, provider, _) {
          final screenWidth = MediaQuery.of(context).size.width;
          final isDesktop = screenWidth >= Breakpoints.desktopSmall;

          if (isDesktop) {
            return _buildDesktopLayout(context, provider);
          }

          return _buildMobileLayout(context, provider);
        },
      ),
    );
  }

  Widget _buildMobileLayout(BuildContext context, NotesProvider provider) {
    return Scaffold(
      key: _scaffoldKey,
      drawerEnableOpenDragGesture: !AppMotion.disabled(context),
      drawer: AppDrawerScope.maybeOf(context) == null ? const LibraryDrawer(currentPath: '/library/notes') : null,
      body: SafeArea(
        child: Column(
          children: [
            LibraryMobileToolbar(
              onMenuPressed: () => openAppDrawer(context, _scaffoldKey.currentState),
              search: _buildSearchField(provider),
              actions: [_buildSortButton(provider)],
            ),

            // Tag filter chips
            _buildTagFilterChips(provider),

            const SizedBox(height: Spacing.sm),

            // Content
            Expanded(child: _buildContent(context, provider)),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopLayout(BuildContext context, NotesProvider provider) {
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Collection controls
          Container(
            padding: EdgeInsets.only(
              top: Spacing.lg,
              left: libraryPageHorizontalPadding(context),
              right: libraryPageHorizontalPadding(context),
            ),
            child: LibraryToolbar(search: _buildSearchField(provider), actions: [_buildSortButton(provider)]),
          ),
          const SizedBox(height: Spacing.md),

          // Tag filter chips
          _buildTagFilterChips(provider),

          // Content
          Expanded(child: _buildContent(context, provider)),
        ],
      ),
    );
  }

  Widget _buildSearchField(NotesProvider provider) {
    return SearchField(
      controller: _searchController,
      hintText: 'Search notes...',
      onChanged: provider.setSearchQuery,
    );
  }

  Widget _buildSortButton(NotesProvider provider) {
    return PopupMenuButton<NoteSortOption>(
      popUpAnimationStyle: AppMotion.animationStyle(context),
      icon: const Icon(Icons.sort),
      tooltip: 'Sort notes',
      onSelected: provider.setSortOption,
      itemBuilder: (context) => [
        _buildSortMenuItem(NoteSortOption.dateNewest, 'Newest first', provider.sortOption),
        _buildSortMenuItem(NoteSortOption.dateOldest, 'Oldest first', provider.sortOption),
        _buildSortMenuItem(NoteSortOption.bookTitle, 'By book title', provider.sortOption),
        _buildSortMenuItem(NoteSortOption.pinnedFirst, 'Pinned first', provider.sortOption),
      ],
    );
  }

  PopupMenuItem<NoteSortOption> _buildSortMenuItem(NoteSortOption option, String label, NoteSortOption current) {
    return PopupMenuItem(
      value: option,
      child: Row(
        children: [
          Expanded(child: Text(label)),
          if (option == current) Icon(Icons.check, size: IconSizes.small, color: Theme.of(context).colorScheme.primary),
        ],
      ),
    );
  }

  Widget _buildTagFilterChips(NotesProvider provider) {
    final sortedTags = provider.allTags.toList()..sort();

    if (sortedTags.isEmpty) {
      return const SizedBox.shrink();
    }

    final showClear = provider.activeTags.isNotEmpty;

    return SizedBox(
      height: 40,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: libraryPageHorizontalPadding(context)),
        itemCount: sortedTags.length + (showClear ? 1 : 0),
        itemBuilder: (context, index) {
          if (showClear && index == 0) {
            return Padding(
              padding: const EdgeInsets.only(right: Spacing.sm),
              child: AppMotionControl(
                value: null,
                builder: (focusNode) => ActionChip(
                  focusNode: focusNode,
                  chipAnimationStyle: appChipAnimationStyle(context),
                  label: const Text('Clear'),
                  onPressed: provider.clearTagFilters,
                  avatar: const Icon(Icons.clear, size: 16),
                ),
              ),
            );
          }

          final tag = sortedTags[index - (showClear ? 1 : 0)];
          final isSelected = provider.activeTags.contains(tag);

          return Padding(
            padding: const EdgeInsets.only(right: Spacing.sm),
            child: AppMotionControl(
              value: null,
              builder: (focusNode) => FilterChip(
                focusNode: focusNode,
                chipAnimationStyle: appChipAnimationStyle(context),
                selected: isSelected,
                label: Text(tag),
                onSelected: (_) => provider.toggleTagFilter(tag),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildContent(BuildContext context, NotesProvider provider) {
    if (!provider.hasNotes) {
      return const EmptyState(
        icon: Icons.note_outlined,
        title: 'No notes yet',
        subtitle: 'Notes you create while reading will appear here',
      );
    }

    return BookGroupList<Note>(
      groups: provider.notesByBook,
      itemLabel: 'note',
      onClearFilters: () {
        _searchController.clear();
        provider.clearAllFilters();
      },
      itemBuilder: (note) => NoteCard(
        note: note,
        onTap: () {
          final book = context.read<DataStore>().getBook(note.bookId);
          final locator = ReaderBookAdapter.noteLocator(book, note);

          if (locator == null) {
            _editNote(context, provider, note);
            return;
          }

          openBookReader(context, note.bookId, locator: locator);
        },
        onLongPress: () => _showNoteActions(context, provider, note),
      ),
    );
  }

  Future<void> _editNote(BuildContext context, NotesProvider provider, Note note) {
    final repository = context.read<DataStore>().libraryRepository?.notes;

    return NoteDialog.show(
      context,
      bookId: note.bookId,
      existingNote: note,
      onSave: (updated) => provider.updateNote(updated, previous: note, repository: repository),
    );
  }

  void _showNoteActions(BuildContext context, NotesProvider provider, Note note) async {
    final repository = context.read<DataStore>().libraryRepository?.notes;
    final action = await NoteActionSheet.show(context, note: note);

    if (!mounted || action == null) {
      return;
    }

    switch (action) {
      case NoteAction.edit:
        await NoteDialog.show(
          this.context,
          bookId: note.bookId,
          existingNote: note,
          onSave: (updated) => provider.updateNote(updated, previous: note, repository: repository),
        );
      case NoteAction.delete:
        final confirmed = await DeleteNoteDialog.show(this.context, note: note);
        if (confirmed && mounted) {
          try {
            await provider.deleteNote(note.id, repository: repository);
          } catch (_) {
            if (mounted) {
              ScaffoldMessenger.of(this.context).showSnackBar(
                snackBarAnimationStyle: AppMotion.animationStyle(this.context),
                const SnackBar(content: Text('Could not delete. Please try again.')),
              );
            }

            return;
          }
        }
    }
  }
}
