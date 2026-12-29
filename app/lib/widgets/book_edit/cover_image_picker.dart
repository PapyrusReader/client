import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/themes/card_shadow.dart';
import 'package:papyrus/utils/image_utils.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book/cover_loading_placeholder.dart';
import 'package:papyrus/widgets/book/private_book_cover.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Widget for picking book cover images from file or URL.
class CoverImagePicker extends StatefulWidget {
  final String? bookId;
  final String? mediaId;
  final String? initialUrl;
  final Uint8List? initialBytes;
  final void Function(String? url) onUrlChanged;
  final void Function(Uint8List? bytes) onFileChanged;
  final bool isDesktop;
  final double? coverWidth;

  /// Standard book cover aspect ratio (width / height).
  static const double coverAspectRatio = 2 / 3;

  const CoverImagePicker({
    super.key,
    this.bookId,
    this.mediaId,
    this.initialUrl,
    this.initialBytes,
    required this.onUrlChanged,
    required this.onFileChanged,
    this.isDesktop = false,
    this.coverWidth,
  });

  @override
  State<CoverImagePicker> createState() => _CoverImagePickerState();
}

class _CoverImagePickerState extends State<CoverImagePicker> {
  Uint8List? _imageBytes;
  String? _imageUrl;
  bool _showUrlInput = false;
  bool _isLoading = false;
  String? _error;

  final _urlController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _imageUrl = widget.initialUrl;
    _imageBytes = widget.initialBytes;
    _urlController.text = widget.initialUrl ?? '';

    _showUrlInput =
        widget.initialUrl?.isNotEmpty == true &&
        widget.initialBytes == null &&
        !(widget.initialUrl?.startsWith('data:') ?? false);
  }

  @override
  void didUpdateWidget(CoverImagePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Sync URL when parent provides a new one (e.g., from metadata fetch)

    if (widget.initialUrl != oldWidget.initialUrl) {
      setState(() {
        _imageUrl = widget.initialUrl;

        if (widget.initialUrl != null && !widget.initialUrl!.startsWith('data:')) {
          _urlController.text = widget.initialUrl!;
        } else {
          _urlController.clear();
        }
        // Clear bytes if URL changed from external source

        if (widget.initialUrl != null && widget.initialUrl!.isNotEmpty) {
          _imageBytes = null;
        }
      });
    }
    // Sync bytes when parent provides new ones

    if (widget.initialBytes != oldWidget.initialBytes) {
      setState(() {
        _imageBytes = widget.initialBytes;

        if (widget.initialBytes != null) {
          _imageUrl = null;
          _urlController.clear();
        }
      });
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Cover preview
        _buildCoverPreview(context),
        SizedBox(height: widget.isDesktop ? Spacing.md : Spacing.lg),

        // Action buttons
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _pickImage,
                icon: const Icon(Icons.upload, size: 18),
                label: const Text('Upload'),
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
              ),
            ),
            const SizedBox(width: Spacing.md),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => setState(() => _showUrlInput = !_showUrlInput),
                icon: const Icon(Icons.link, size: 18),
                label: const Text('URL'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  backgroundColor: _showUrlInput ? colorScheme.secondaryContainer : null,
                ),
              ),
            ),
          ],
        ),

        // URL input
        if (_showUrlInput) ...[
          const SizedBox(height: Spacing.md),
          TextField(
            controller: _urlController,
            decoration: InputDecoration(
              labelText: 'Image URL',
              hintText: 'https://...',
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
              suffixIcon: _urlController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 20),
                      onPressed: () {
                        _urlController.clear();
                        _onUrlChanged('');
                      },
                      tooltip: 'Clear URL',
                    )
                  : null,
            ),
            keyboardType: TextInputType.url,
            style: Theme.of(context).textTheme.bodySmall,
            onChanged: _onUrlChanged,
            onSubmitted: (_) => _applyUrl(),
          ),
        ],

        // Error message
        if (_error != null) ...[
          const SizedBox(height: Spacing.sm),
          Text(
            _error!,
            style: TextStyle(color: colorScheme.error, fontSize: 12),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }

  Widget _buildCoverPreview(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    final cover = AspectRatio(
      aspectRatio: CoverImagePicker.coverAspectRatio,
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          // Desktop previews occupy the same image bounds as Book details.
          border: widget.isDesktop ? null : Border.all(color: colorScheme.outlineVariant),
          boxShadow: CardShadow.shadows(context),
        ),
        child: ClipRRect(borderRadius: BorderRadius.circular(AppRadius.lg), child: _buildCoverImage(context)),
      ),
    );

    if (widget.coverWidth != null) {
      return Semantics(
        button: true,
        label: 'Choose cover image',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: _pickImage,
            child: Center(
              child: SizedBox(width: widget.coverWidth, child: cover),
            ),
          ),
        ),
      );
    }

    return Semantics(
      button: true,
      label: 'Choose cover image',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(onTap: _pickImage, child: cover),
      ),
    );
  }

  Widget _buildCoverImage(BuildContext context) {
    if (_isLoading) {
      return const Center(child: AppCircularProgressIndicator());
    }

    if (_imageBytes != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            _imageBytes!,
            fit: BoxFit.cover,
            frameBuilder: CoverLoadingPlaceholder.untilFirstFrame,
            errorBuilder: (_, e, s) => _buildPlaceholder(context),
          ),
          Positioned(top: 8, right: 8, child: _buildRemoveButton(context)),
        ],
      );
    }

    if (_imageUrl != null && _imageUrl!.isNotEmpty) {
      return Stack(
        fit: StackFit.expand,
        children: [
          CoverImage(
            imageUrl: _imageUrl!,
            fit: BoxFit.cover,
            placeholder: _buildPlaceholder(context),
          ),
          Positioned(top: 8, right: 8, child: _buildRemoveButton(context)),
        ],
      );
    }

    if (widget.bookId?.isNotEmpty == true || widget.mediaId?.isNotEmpty == true) {
      return CoverImage(
        bookId: widget.bookId,
        mediaId: widget.mediaId,
        fit: BoxFit.cover,
        placeholder: _buildPlaceholder(context),
      );
    }

    return _buildPlaceholder(context);
  }

  Widget _buildRemoveButton(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return IconButton.filled(
      tooltip: 'Remove cover image',
      onPressed: _clearImage,
      style: IconButton.styleFrom(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        minimumSize: const Size(48, 48),
      ),
      icon: const Icon(Icons.close, size: 20),
    );
  }

  Widget _buildPlaceholder(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Center(
      child: SingleChildScrollView(
        primary: false,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add_photo_alternate_outlined,
              size: widget.isDesktop ? 56 : 40,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: Spacing.sm),
            Text(
              'No cover image',
              style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: widget.isDesktop ? 14 : 12),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickImage() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final file = await FilePicker.pickFile(type: FileType.image);

      if (file == null) {
        if (mounted) {
          setState(() => _isLoading = false);
        }

        return;
      }

      const tooLarge = FormatException('Choose an image up to 5 MB.');

      if ((file.lengthSync() ?? 0) > maxCoverBytes) {
        throw tooLarge;
      }

      final builder = BytesBuilder(copy: false);

      await for (final chunk in file.readAsByteStream()) {
        if (builder.length + chunk.length > maxCoverBytes) {
          throw tooLarge;
        }

        builder.add(chunk);
      }

      final bytes = builder.takeBytes();
      await validateCoverImage(bytes);

      if (!mounted) {
        return;
      }

      setState(() {
        _imageBytes = bytes;
        _imageUrl = null;
        _showUrlInput = false;
        _isLoading = false;
      });

      widget.onFileChanged(bytes);
      widget.onUrlChanged(null);
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _error = error is FormatException ? error.message : 'Could not open this image. Choose a different cover.';
        _isLoading = false;
      });
    }
  }

  void _onUrlChanged(String value) {
    final url = value.trim();

    setState(() {
      _imageUrl = url.isEmpty ? null : url;

      if (url.isNotEmpty) {
        _imageBytes = null;
      }
    });

    widget.onUrlChanged(url.isEmpty ? null : url);

    if (url.isNotEmpty) {
      widget.onFileChanged(null);
    }
  }

  void _applyUrl() {
    final url = _urlController.text.trim();

    if (url.isEmpty) {
      return;
    }

    setState(() {
      _imageUrl = url;
      _imageBytes = null;
    });

    widget.onUrlChanged(url);
    widget.onFileChanged(null);
  }

  void _clearImage() {
    setState(() {
      _imageUrl = null;
      _imageBytes = null;
      _urlController.clear();
    });

    widget.onUrlChanged(null);
    widget.onFileChanged(null);
  }
}
