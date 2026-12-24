import 'package:flutter/material.dart';
import 'package:papyrus/widgets/book_details/book_details_action_style.dart';
import 'package:papyrus/widgets/library/acquisition_status_text.dart' show formatBytes;
import 'package:papyrus/widgets/opds/opds_publication_information.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/opds/opds_download_actions.dart';
import 'package:papyrus/widgets/opds/opds_publication_tile.dart';

/// Library ownership is established only by import.
class OpdsPublicationDetails extends StatelessWidget {
  const OpdsPublicationDetails({
    super.key,
    required this.catalog,
    required this.publication,
    required this.httpClient,
    required this.downloads,
    required this.onDownload,
    required this.onNavigate,
    this.credentials,
  });

  final OpdsCatalog catalog;
  final OpdsPublication publication;
  final OpdsHttpClient httpClient;
  final OpdsDownloads downloads;
  final OpdsCredentials? credentials;
  final ValueChanged<OpdsLink> onDownload;
  final ValueChanged<Uri> onNavigate;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final desktop = constraints.maxWidth >= Breakpoints.desktopSmall;
      final theme = Theme.of(context);
      final cover = ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: OpdsCover(
          thumbnail: false,
          catalog: catalog,
          uri: publication.coverLink?.uri,
          httpClient: httpClient,
          credentials: credentials,
          width: desktop ? 240 : 180,
          height: desktop ? 360 : 270,
        ),
      );

      final metadata = Column(
        crossAxisAlignment: desktop ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          Text(
            publication.title,
            textAlign: desktop ? TextAlign.start : TextAlign.center,
            style: (desktop ? theme.textTheme.displaySmall : theme.textTheme.headlineMedium)?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          if (publication.authors.isNotEmpty) ...[
            const SizedBox(height: Spacing.sm),
            Text(
              publication.authors.join(', '),
              textAlign: desktop ? TextAlign.start : TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: Spacing.md),
          _PublicationActions(
            key: ObjectKey(publication),
            catalog: catalog,
            publication: publication,
            downloads: downloads,
            onDownload: onDownload,
            onNavigate: onNavigate,
          ),
        ],
      );

      return SingleChildScrollView(
        key: PageStorageKey('publication/${catalog.id}/${publication.id}'),
        padding: desktop ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (desktop)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  cover,
                  const SizedBox(width: Spacing.xl),
                  Expanded(child: metadata),
                ],
              )
            else ...[
              Center(child: cover),
              const SizedBox(height: Spacing.md),
              metadata,
            ],
            const SizedBox(height: Spacing.md),
            OpdsPublicationInformation(catalog: catalog, publication: publication, onNavigate: onNavigate),
            const SizedBox(height: Spacing.xl),
          ],
        ),
      );
    },
  );
}

class _PublicationActions extends StatefulWidget {
  const _PublicationActions({
    super.key,
    required this.catalog,
    required this.publication,
    required this.downloads,
    required this.onDownload,
    required this.onNavigate,
  });

  final OpdsCatalog catalog;
  final OpdsPublication publication;
  final OpdsDownloads downloads;
  final ValueChanged<OpdsLink> onDownload;
  final ValueChanged<Uri> onNavigate;

  @override
  State<_PublicationActions> createState() => _PublicationActionsState();
}

class _PublicationActionsState extends State<_PublicationActions> {
  OpdsLink? _selected;

  OpdsDownloadJob? _job(OpdsLink link) => widget.downloads.jobFor(widget.catalog, widget.publication, link);

  String? _bookId([OpdsLink? link]) => widget.downloads.libraryBookId(widget.catalog, widget.publication, link: link);

  void _download(OpdsLink link) {
    _selected = link;
    widget.onDownload(link);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.downloads,
    builder: (context, _) {
      final options = OpdsDownloads.options(widget.publication);
      final recommended = options.where((link) => !link.isSample).firstOrNull;
      final bookId = _bookId();
      final hasPrimary = bookId != null || recommended != null;
      final hasMenu = hasPrimary ? options.length > 1 : options.isNotEmpty;
      final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
      final size = Size(174 * scale + (hasMenu ? 50 : 0), 48 * scale.clamp(1, 2));
      final active = options.map(_job).whereType<OpdsDownloadJob>().where((job) => job.isActive).firstOrNull;
      if (active != null) {
        return SizedBox(
          height: size.height,
          child: OpdsTransferProgress(job: active, downloads: widget.downloads),
        );
      }

      final selected = _selected ?? recommended;
      final error = selected == null ? null : _job(selected)?.error;
      final primary = _primaryButton(
        context,
        bookId: bookId,
        link: error != null && recommended != null ? selected : recommended,
        retry: error != null,
        split: hasMenu,
      );
      return Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Spacing.sm,
        runSpacing: Spacing.sm,
        children: [
          if (!hasPrimary && widget.publication.detailLink != null)
            OutlinedButton(
              onPressed: () => widget.onNavigate(widget.publication.detailLink!.uri),
              child: const Text('Full catalog details'),
            )
          else if (!hasPrimary && options.isEmpty)
            const Text('No direct download available'),
          if (hasMenu)
            _menu(context, size, primary, [for (final link in options) _format(context, link)])
          else if (primary != null)
            SizedBox.fromSize(size: size, child: primary),
          if (error != null)
            Text(
              error,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error),
            ),
        ],
      );
    },
  );

  Widget? _primaryButton(
    BuildContext context, {
    required String? bookId,
    required OpdsLink? link,
    required bool retry,
    required bool split,
  }) {
    final style = _buttonStyle(context, split: split);
    if (bookId != null) {
      return FilledButton.icon(
        style: style,
        onPressed: () => openOpdsBook(context, widget.downloads, bookId, currentId: _bookId),
        icon: const Icon(Icons.menu_book_outlined),
        label: const Text('Open book'),
      );
    }
    if (link == null) {
      return null;
    }
    return FilledButton.icon(
      style: style,
      onPressed: () => _download(link),
      icon: Icon(retry ? Icons.refresh : Icons.add),
      label: Text(retry ? 'Retry' : 'Add to library'),
    );
  }

  Widget _menu(BuildContext context, Size size, Widget? primary, List<Widget> items) {
    final popup = Theme.of(context).popupMenuTheme;
    final shape = popup.shape;
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < Breakpoints.desktopSmall;
    final menuWidth = (width - 2 * Spacing.md).clamp(0.0, 320.0);
    return MenuAnchor(
      consumeOutsideTap: true,
      crossAxisUnconstrained: false,
      reservedPadding: const EdgeInsets.all(Spacing.md),
      alignmentOffset: Offset(compact ? -menuWidth / 2 : 0, Spacing.sm),
      style: MenuStyle(
        alignment: compact ? AlignmentDirectional.bottomCenter : AlignmentDirectional.bottomStart,
        fixedSize: WidgetStatePropertyAll(Size.fromWidth(menuWidth)),
        backgroundColor: WidgetStatePropertyAll(popup.color),
        elevation: WidgetStatePropertyAll(popup.elevation),
        shape: shape is OutlinedBorder ? WidgetStatePropertyAll(shape) : null,
      ),
      menuChildren: items,
      builder: (context, controller, _) {
        void toggle() => controller.isOpen ? controller.close() : controller.open();
        final arrow = Icon(
          controller.isOpen ? Icons.arrow_drop_up : Icons.arrow_drop_down,
          semanticLabel: primary == null ? null : 'Choose format',
        );
        if (primary == null) {
          return OutlinedButton.icon(
            style: bookDetailsActionStyle(context),
            onPressed: toggle,
            iconAlignment: IconAlignment.end,
            icon: arrow,
            label: const Text('Download options'),
          );
        }
        return SizedBox.fromSize(
          size: size,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: primary),
              const SizedBox(width: 2),
              TooltipVisibility(
                visible: !controller.isOpen && TooltipVisibility.of(context),
                child: Tooltip(
                  message: 'Choose format',
                  excludeFromSemantics: true,
                  child: FilledButton(
                    style: _buttonStyle(context, split: true, arrow: true),
                    onPressed: toggle,
                    child: arrow,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  ButtonStyle _buttonStyle(BuildContext context, {required bool split, bool arrow = false}) {
    final style = bookDetailsActionStyle(context, iconOnly: arrow);
    if (!split) {
      return style;
    }
    final outer = Radius.circular(24 * (MediaQuery.textScalerOf(context).scale(15) / 15).clamp(1, 2));
    const inner = Radius.circular(AppRadius.sm);
    return style.copyWith(
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadiusDirectional.horizontal(start: arrow ? inner : outer, end: arrow ? outer : inner),
        ),
      ),
    );
  }

  Widget _format(BuildContext context, OpdsLink link) {
    final theme = Theme.of(context);
    final job = _job(link);
    final bookId = _bookId(link);
    final format = link.isEpub3 ? 'EPUB 3' : link.format!;
    final secondary = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final (status, icon) = switch ((bookId, job?.error)) {
      (String(), _) => (null, Icons.menu_book_outlined),
      (_, String()) => ('Retry', Icons.refresh),
      _ => (null, Icons.add),
    };
    final detail = [
      if (link.isSample) 'Sample',
      if (widget.publication.editionFeed != null)
        link.withoutImages ? 'Without images' : 'With images'
      else if (link.title != null && link.title!.toUpperCase() != format)
        link.title!,
    ].join(', ');
    return MenuItemButton(
      key: ValueKey(OpdsDownloads.jobKey(widget.catalog, widget.publication, link)),
      onPressed: () {
        if (!mounted) {
          return;
        }
        if (bookId != null) {
          openOpdsBook(context, widget.downloads, bookId, currentId: () => _bookId(link));
        } else {
          _download(link);
        }
      },
      trailingIcon: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if ((link.length ?? 0) > 0) ...[
            Text(formatBytes(link.length), style: secondary),
            const SizedBox(width: Spacing.md),
          ],
          Icon(icon, semanticLabel: bookId == null ? null : 'Open book'),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: Spacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(format, style: theme.textTheme.titleSmall),
                if (status != null)
                  Text(status, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
              ],
            ),
            if (detail.isNotEmpty) Text(detail, style: secondary),
          ],
        ),
      ),
    );
  }
}
