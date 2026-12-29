import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:papyrus/widgets/shared/expandable_bottom_sheet.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/services/metadata_service.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/image_utils.dart';
import 'package:papyrus/widgets/add_book/add_book_sheet_scaffold.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/add_book/isbn_scanner_dialog.dart';
import 'package:papyrus/widgets/book_edit/cover_image_picker.dart';
import 'package:papyrus/widgets/book_form/book_date_field.dart';
import 'package:papyrus/widgets/book_form/book_text_field.dart';
import 'package:papyrus/widgets/book_form/co_author_editor.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// ISBN lookup states.
enum _IsbnLookupState { idle, fetching, found, notFound, error }

/// Sheet for adding a physical book with optional ISBN scan/lookup.
class AddPhysicalBookSheet extends StatelessWidget {
  const AddPhysicalBookSheet({super.key});

  /// Show the sheet as a bottom sheet.
  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      useRootNavigator: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: MediaQuery.sizeOf(context).width < Breakpoints.tablet
            ? ExpandableBottomSheet(
                builder: (context, controller) => _PhysicalBookContent(scrollController: controller),
              )
            : DraggableScrollableSheet(
                initialChildSize: 0.9,
                minChildSize: 0.5,
                maxChildSize: 0.95,
                expand: false,
                builder: (context, scrollController) => _PhysicalBookContent(scrollController: scrollController),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _PhysicalBookContent extends StatefulWidget {
  final ScrollController? scrollController;

  const _PhysicalBookContent({required this.scrollController});

  @override
  State<_PhysicalBookContent> createState() => _PhysicalBookContentState();
}

class _PhysicalBookContentState extends State<_PhysicalBookContent> {
  String? _saveError;
  bool _saving = false;
  final _bookId = const Uuid().v4();

  final _formKey = GlobalKey<FormState>();

  // Existing controllers
  final _titleController = TextEditingController();
  final _authorController = TextEditingController();
  final _subtitleController = TextEditingController();
  final _publisherController = TextEditingController();
  final _pageCountController = TextEditingController();
  final _isbnController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _locationController = TextEditingController();

  // New controllers
  final _languageController = TextEditingController();
  final _isbn13Controller = TextEditingController();
  final _publicationDateController = TextEditingController();
  final _seriesNameController = TextEditingController();
  final _seriesNumberController = TextEditingController();
  final _lentToController = TextEditingController();
  final _lentAtController = TextEditingController();

  // New state fields
  List<String> _coAuthors = [];
  DateTime? _publicationDate;
  DateTime? _lentAt;
  Uint8List? _coverImageBytes;

  late final MetadataService _metadataService;
  bool _ownsMetadataService = false;

  @override
  void initState() {
    super.initState();
    final service = context.read<MetadataService?>();
    _ownsMetadataService = service == null;
    _metadataService = service ?? MetadataService();
  }

  _IsbnLookupState _lookupState = _IsbnLookupState.idle;
  String? _lookupMessage;
  String? _coverUrl;

  @override
  void dispose() {
    if (_ownsMetadataService) {
      _metadataService.close();
    }

    _titleController.dispose();
    _authorController.dispose();
    _subtitleController.dispose();
    _publisherController.dispose();
    _pageCountController.dispose();
    _isbnController.dispose();
    _descriptionController.dispose();
    _locationController.dispose();
    _languageController.dispose();
    _isbn13Controller.dispose();
    _publicationDateController.dispose();
    _seriesNameController.dispose();
    _seriesNumberController.dispose();
    _lentToController.dispose();
    _lentAtController.dispose();
    super.dispose();
  }

  bool get _canSave => _titleController.text.trim().isNotEmpty && _authorController.text.trim().isNotEmpty;

  Future<void> _onScanBarcode() async {
    final isbn = await IsbnScannerDialog.show(context);

    if (isbn != null && isbn.isNotEmpty && mounted) {
      _isbnController.text = isbn;
      _lookupIsbn(isbn);
    }
  }

  Future<void> _lookupIsbn(String isbn) async {
    if (isbn.trim().isEmpty) {
      return;
    }

    setState(() {
      _lookupState = _IsbnLookupState.fetching;
      _lookupMessage = null;
    });

    try {
      List<BookMetadataResult> results;

      try {
        results = (await _metadataService.searchByIsbn(isbn.trim(), MetadataSource.openLibrary)).results;
      } catch (error) {
        results = [];
      }

      // Fall back to Google Books
      if (results.isEmpty) {
        results = (await _metadataService.searchByIsbn(isbn.trim(), MetadataSource.googleBooks)).results;
      }

      if (!mounted) {
        return;
      }

      if (results.isNotEmpty) {
        final result = results.first;

        setState(() {
          if (result.title != null) {
            _titleController.text = result.title!;
          }

          if (result.primaryAuthor.isNotEmpty) {
            _authorController.text = result.primaryAuthor;
          }

          if (result.subtitle != null) {
            _subtitleController.text = result.subtitle!;
          }

          if (result.publisher != null) {
            _publisherController.text = result.publisher!;
          }

          if (result.pageCount != null) {
            _pageCountController.text = result.pageCount.toString();
          }

          if (result.description != null) {
            _descriptionController.text = result.description!;
          }

          if (result.isbn != null && _isbnController.text.isEmpty) {
            _isbnController.text = result.isbn!;
          }

          _coverUrl = result.coverUrl;

          // New fields from metadata
          _coAuthors = result.coAuthors;

          if (result.language != null) {
            _languageController.text = result.language!;
          }

          if (result.isbn13 != null) {
            _isbn13Controller.text = result.isbn13!;
          }

          if (result.publishedDate != null) {
            _publicationDate = _parsePublishedDate(result.publishedDate!);

            if (_publicationDate != null) {
              _publicationDateController.text = DateFormat.yMMMMd().format(_publicationDate!);
            }
          }

          _lookupState = _IsbnLookupState.found;
        });
      } else {
        setState(() {
          _lookupState = _IsbnLookupState.notFound;
          _lookupMessage = 'No results found for this ISBN';
        });
      }
    } catch (e) {
      if (!mounted) {
        return;
      }

      setState(() {
        _lookupState = _IsbnLookupState.error;
        _lookupMessage = 'Could not look up. Check your internet connection.';
      });
    }
  }

  DateTime? _parsePublishedDate(String dateStr) {
    // Try full date (yyyy-MM-dd)
    try {
      return DateTime.parse(dateStr);
    } catch (_) {}
    // Try year only

    final year = int.tryParse(dateStr);

    if (year != null) {
      return DateTime(year);
    }

    return null;
  }

  Future<void> _onSave() async {
    if (_saving || !validateAndFocusForm(_formKey.currentState!)) {
      return;
    }

    final dataStore = context.read<DataStore>();
    final now = DateTime.now();
    final pageCount = int.tryParse(_pageCountController.text.trim());
    final seriesNumber = double.tryParse(_seriesNumberController.text.trim());

    // Convert cover image bytes to data URI if present
    String? coverUrl = _coverUrl;

    if (_coverImageBytes != null) {
      coverUrl = bytesToDataUri(_coverImageBytes!);
    }

    final book = Book(
      id: _bookId,
      title: _titleController.text.trim(),
      author: _authorController.text.trim(),
      subtitle: _nullIfEmpty(_subtitleController.text),
      coAuthors: _coAuthors,
      publisher: _nullIfEmpty(_publisherController.text),
      language: _nullIfEmpty(_languageController.text),
      pageCount: pageCount,
      isbn: _nullIfEmpty(_isbnController.text),
      isbn13: _nullIfEmpty(_isbn13Controller.text),
      publicationDate: _publicationDate,
      description: _nullIfEmpty(_descriptionController.text),
      coverUrl: coverUrl,
      isPhysical: true,
      physicalLocation: _nullIfEmpty(_locationController.text),
      lentTo: _nullIfEmpty(_lentToController.text),
      lentAt: _lentAt,
      seriesName: _nullIfEmpty(_seriesNameController.text),
      seriesNumber: seriesNumber,
      addedAt: now,
    );

    setState(() {
      _saving = true;
      _saveError = null;
    });

    try {
      await dataStore.addBookAndWait(book);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = 'Couldn’t add the book. Try again.';
        });
      }
      return;
    }

    if (!mounted) {
      return;
    }

    // Capture the scaffold messenger before popping (context becomes invalid after pop)
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();

    messenger.showSnackBar(
      snackBarAnimationStyle: AppMotion.animationStyle(context),
      SnackBar(content: Text('Added "${book.title}" to library')),
    );
  }

  String? _nullIfEmpty(String text) {
    final trimmed = text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      onChanged: () {
        if (_saveError != null) {
          setState(() => _saveError = null);
        }
      },
      child: AddBookSheetScaffold(
        title: 'Add physical book',
        onClose: () => Navigator.of(context).pop(),
        body: ListView(
          shrinkWrap: context.findAncestorWidgetOfExactType<ExpandableBottomSheet>() != null,
          controller: widget.scrollController,
          padding: const EdgeInsets.symmetric(horizontal: Spacing.lg, vertical: Spacing.md),
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Spacing.md, Spacing.md, Spacing.md, Spacing.md + Spacing.xs),
                  child: CoverImagePicker(
                    initialUrl: _coverUrl,
                    initialBytes: _coverImageBytes,
                    onUrlChanged: (url) => setState(() => _coverUrl = url),
                    onFileChanged: (bytes) => setState(() {
                      _coverImageBytes = bytes;

                      if (bytes != null) {
                        _coverUrl = null;
                      }
                    }),
                    coverWidth: 240,
                  ),
                ),

                _buildIsbnSection(),
                _buildBasicInfoSection(),
                _buildPublicationSection(),
                _buildIdentifiersSection(),
                _buildSeriesSection(),
                _buildPhysicalBookSection(),
              ],
            ),
          ],
        ),
        footerPadding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
        footer: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_saveError != null) InlineError(_saveError!),
            BottomSheetFormActions(
              onCancel: () => Navigator.of(context).pop(),
              onSave: _canSave && !_saving ? _onSave : null,
              saveLabel: 'Add',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFormSection({required String? title, required List<Widget> children}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Spacing.md, Spacing.md, Spacing.md, Spacing.md + Spacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: Spacing.md),
          ],
          ...children,
        ],
      ),
    );
  }

  Widget _buildBasicInfoSection() {
    return _buildFormSection(
      title: 'Basic information',
      children: [
        BookTextField(controller: _titleController, label: 'Title', required: true, onChanged: (_) => setState(() {})),
        const SizedBox(height: Spacing.md),
        BookTextField(controller: _subtitleController, label: 'Subtitle'),
        const SizedBox(height: Spacing.md),
        BookTextField(
          controller: _authorController,
          label: 'Author',
          required: true,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: Spacing.md),
        CoAuthorEditor(coAuthors: _coAuthors, onChanged: (updated) => setState(() => _coAuthors = updated)),
        const SizedBox(height: Spacing.md),
        BookTextField(controller: _descriptionController, label: 'Description', maxLines: 5),
      ],
    );
  }

  Widget _buildPublicationSection() {
    return _buildFormSection(
      title: 'Publication details',
      children: [
        BookTextField(controller: _publisherController, label: 'Publisher'),
        const SizedBox(height: Spacing.md),
        BookTextField(controller: _languageController, label: 'Language'),
        const SizedBox(height: Spacing.md),
        BookDateField(
          controller: _publicationDateController,
          label: 'Publication date',
          value: _publicationDate,
          onChanged: (date) => setState(() => _publicationDate = date),
        ),
        const SizedBox(height: Spacing.md),
        BookTextField(controller: _pageCountController, label: 'Page count', keyboardType: TextInputType.number),
      ],
    );
  }

  Widget _buildIdentifiersSection() {
    return _buildFormSection(
      title: 'Identifiers',
      children: [
        BookTextField(controller: _isbnController, label: 'ISBN'),
        const SizedBox(height: Spacing.md),
        BookTextField(controller: _isbn13Controller, label: 'ISBN-13'),
      ],
    );
  }

  Widget _buildSeriesSection() {
    return _buildFormSection(
      title: 'Series',
      children: [
        BookTextField(controller: _seriesNameController, label: 'Series name'),
        const SizedBox(height: Spacing.md),
        BookTextField(
          controller: _seriesNumberController,
          label: 'Number in series',
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
        ),
      ],
    );
  }

  Widget _buildPhysicalBookSection() {
    return _buildFormSection(
      title: 'Other details',
      children: [
        BookTextField(controller: _locationController, label: 'Location'),
        const SizedBox(height: Spacing.md),
        BookTextField(controller: _lentToController, label: 'Lent to'),
        const SizedBox(height: Spacing.md),
        BookDateField(
          controller: _lentAtController,
          label: 'Lent at',
          value: _lentAt,
          onChanged: (date) => setState(() => _lentAt = date),
        ),
      ],
    );
  }

  Widget _buildIsbnSection() {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isFetching = _lookupState == _IsbnLookupState.fetching;

    return _buildFormSection(
      title: 'ISBN lookup',
      children: [
        // ISBN field with inline look-up button
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: TextFormField(
                controller: _isbnController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'ISBN',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
                ),
                onFieldSubmitted: (_) => _lookupIsbn(_isbnController.text),
              ),
            ),
            const SizedBox(width: Spacing.sm),
            IconButton(
              onPressed: isFetching ? null : () => _lookupIsbn(_isbnController.text),
              icon: isFetching
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: AppCircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.search),
            ),
          ],
        ),
        const SizedBox(height: Spacing.md),
        // Scan barcode button — full width, consistent with form
        OutlinedButton.icon(
          onPressed: isFetching ? null : _onScanBarcode,
          icon: const Icon(Icons.barcode_reader),
          label: const Text('Scan barcode'),
        ),

        // Status indicators
        if (_lookupState == _IsbnLookupState.found) ...[
          const SizedBox(height: Spacing.md),
          Row(
            children: [
              Icon(Icons.check_circle, size: 16, color: colorScheme.primary),
              const SizedBox(width: Spacing.xs),
              Text('Book details found', style: textTheme.bodySmall?.copyWith(color: colorScheme.primary)),
            ],
          ),
        ],
        if (_lookupState == _IsbnLookupState.notFound || _lookupState == _IsbnLookupState.error) ...[
          const SizedBox(height: Spacing.md),
          Row(
            children: [
              Icon(
                _lookupState == _IsbnLookupState.notFound ? Icons.info_outline : Icons.error_outline,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: Spacing.xs),
              Expanded(
                child: Text(
                  _lookupMessage ?? '',
                  style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
