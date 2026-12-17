import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/powersync/storage_sync_controller.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/color_schemes.g.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/acquisition_status_text.dart' show formatBytes;
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

class FileStorageUsage extends StatefulWidget {
  const FileStorageUsage({super.key, required this.controller, required this.isDesktop});

  final StorageSyncController controller;
  final bool isDesktop;

  @override
  State<FileStorageUsage> createState() => _FileStorageUsageState();
}

class _FileStorageUsageState extends State<FileStorageUsage> {
  Future<int>? _measurement;
  bool _waitingForLibrary = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.controller.isAuthenticated || _measurement != null) {
      return;
    }

    final store = context.watch<DataStore>();
    final files = context.watch<BookImportService?>();
    _waitingForLibrary = files != null && !store.isLoaded && store.libraryLoadError == null;

    if (files != null && store.isLoaded && store.libraryLoadError == null) {
      _measurement = _measureOnce(store, files);
    }
  }

  Future<int> _measureOnce(DataStore store, BookImportService files) async {
    // Paint the settings and server quota before building the list of local candidates.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) {
      return 0;
    }

    return files.localBookFileBytes({
      for (final book in store.books)
        if (!book.isPhysical) book.id,
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final controller = widget.controller;
    final fraction = controller.fileStorageFraction;
    final colors = theme.colorScheme;
    final deviceColor = colors == einkColorScheme
        ? colors.secondary
        : Color.lerp(colors.primary, colors.onPrimary, 0.35)!;

    return FutureBuilder<int>(
      future: _measurement,
      builder: (context, snapshot) {
        final loading = _waitingForLibrary || snapshot.connectionState == ConnectionState.waiting;
        final bytes = snapshot.data;
        final localFraction = bytes == null ? null : controller.localFileStorageFraction(bytes);
        final localLabel = switch (bytes) {
          null when loading => 'Calculating local usage…',
          null => 'Device usage unavailable',
          _ => '${formatBytes(bytes)} on this device',
        };

        return Padding(
          padding: EdgeInsets.fromLTRB(Spacing.sm, widget.isDesktop ? Spacing.xs : Spacing.sm, Spacing.sm, Spacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!widget.isDesktop) ...[
                Text('File storage', style: theme.textTheme.bodyLarge),
                const SizedBox(height: Spacing.sm),
              ],
              if (fraction != null) ...[
                Stack(
                  children: [
                    LinearProgressIndicator(
                      value: fraction,
                      minHeight: Spacing.sm,
                      color: colors.primary,
                      backgroundColor: colors.surfaceContainerHighest,
                      semanticsLabel: 'Server file storage',
                    ),
                    if (localFraction != null && localFraction > 0)
                      Positioned.fill(
                        child: FractionallySizedBox(
                          alignment: AlignmentDirectional.centerStart,
                          widthFactor: localFraction,
                          child: ColoredBox(color: deviceColor),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: Spacing.sm),
              ],
              Wrap(
                spacing: Spacing.lg,
                runSpacing: Spacing.sm,
                children: [
                  _UsageLabel(
                    icon: Icon(
                      Icons.cloud_outlined,
                      size: IconSizes.small,
                      color: colors.primary,
                      semanticLabel: 'Server storage',
                    ),
                    text: controller.fileStorageLabel,
                  ),
                  if (controller.isAuthenticated)
                    _UsageLabel(
                      icon: loading && !AppMotion.disabled(context)
                          ? SizedBox.square(
                              dimension: IconSizes.small,
                              child: AppCircularProgressIndicator(strokeWidth: 2, color: deviceColor),
                            )
                          : Icon(
                              Icons.devices_outlined,
                              size: IconSizes.small,
                              color: deviceColor,
                              semanticLabel: 'Book files on this device',
                            ),
                      text: localLabel,
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _UsageLabel extends StatelessWidget {
  const _UsageLabel({required this.icon, required this.text});

  final Widget icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        icon,
        const SizedBox(width: Spacing.sm),
        Flexible(
          child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ),
      ],
    );
  }
}
