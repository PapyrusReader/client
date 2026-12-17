import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_accessibility.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus_reader/papyrus_reader.dart';

class ReadingPreview extends StatefulWidget {
  const ReadingPreview({super.key, required this.format, required this.preferences, required this.isDesktop});

  final ReaderFormat format;
  final ReaderPreferences preferences;
  final bool isDesktop;

  @override
  State<ReadingPreview> createState() => _ReadingPreviewState();
}

class _ReadingPreviewState extends State<ReadingPreview> {
  bool? _desktop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final desktop = _desktop ?? widget.isDesktop;
    final size = desktop ? const Size(1280, 800) : const Size(390, 844);
    final preview = ReaderPagePreview(format: widget.format, preferences: widget.preferences, size: size);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Spacing.sm,
          runSpacing: Spacing.sm,
          children: [
            Text('Preview', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, icon: Icon(Icons.phone_iphone_outlined), tooltip: 'Phone preview'),
                    ButtonSegment(value: true, icon: Icon(Icons.desktop_windows_outlined), tooltip: 'Desktop preview'),
                  ],
                  selected: {desktop},
                  onSelectionChanged: (selection) => setState(() => _desktop = selection.single),
                ),
                const SizedBox(width: Spacing.sm),
                IconButton(
                  tooltip: 'Expand preview',
                  icon: const Icon(Icons.fullscreen),
                  onPressed: () => _expand(context, preview),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: Spacing.sm),
        LayoutBuilder(
          builder: (context, bounds) {
            final height = (MediaQuery.sizeOf(context).height / 3).clamp(120.0, 352.0);
            final frame = _frame(preview, Size(bounds.maxWidth, height), inline: true);
            return Center(
              child: Container(
                width: frame.width,
                height: frame.height,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                ),
                child: ExcludeSemantics(child: _sample(preview)),
              ),
            );
          },
        ),
      ],
    );
  }

  // Fit the printed page itself. A scrolling sample also shows the next page.
  Size _frame(ReaderPagePreview preview, Size bounds, {required bool inline}) {
    final spread = preview.spreadSize;
    if (preview.format.isReflowable) {
      if (!inline) return applyBoxFit(BoxFit.scaleDown, spread, bounds).destination;
      final width = bounds.width.clamp(0.0, spread.width);
      return Size(width, (width / spread.aspectRatio).clamp(0.0, bounds.height));
    }

    final stacked = preview.contentSize.height > spread.height;
    final visible = stacked ? Size(spread.width, spread.height * 1.2) : spread;
    if (!inline && preview.preferences.layoutMode == ReaderLayoutMode.scroll) {
      final width = stacked ? bounds.width.clamp(0.0, bounds.height * spread.aspectRatio) : bounds.width;
      return Size(width, width / preview.contentSize.aspectRatio);
    }
    return applyBoxFit(BoxFit.contain, visible, bounds).destination;
  }

  Widget _sample(ReaderPagePreview preview) => FittedBox(
    alignment: Alignment.topCenter,
    fit: BoxFit.fitWidth,
    clipBehavior: Clip.hardEdge,
    child: ReaderSystemTextScope(child: preview),
  );

  void _expand(BuildContext context, ReaderPagePreview preview) {
    showDialog<void>(
      context: context,
      animationStyle: AnimationStyle.noAnimation,
      builder: (context) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(title: const Text('Preview'), leading: const CloseButton()),
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, bounds) {
                final frame = _frame(preview, bounds.biggest, inline: false);
                return InteractiveViewer(
                  maxScale: 6,
                  constrained: false,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: bounds.maxWidth, minHeight: bounds.maxHeight),
                    child: Center(
                      child: SizedBox.fromSize(size: frame, child: _sample(preview)),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
