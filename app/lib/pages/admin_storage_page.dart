import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/admin/format_bytes.dart';
import 'package:papyrus/admin/server_storage.dart';
import 'package:papyrus/pages/admin_scaffold.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/themes/color_schemes.g.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

class AdminStoragePage extends StatelessWidget {
  const AdminStoragePage({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final settings = context.watch<SyncSettingsProvider>();

    if (!settings.isOfficialServer || !auth.canAdminister(settings)) {
      return const SizedBox.shrink();
    }

    return _StorageReport(
      key: ValueKey((settings.activeProfileKey, auth.serverKey, auth.user!.userId)),
      load: auth.adminStorage,
    );
  }
}

class _StorageReport extends StatefulWidget {
  const _StorageReport({super.key, required this.load});

  final Future<ServerStorage> Function() load;

  @override
  State<_StorageReport> createState() => _StorageReportState();
}

class _StorageReportState extends State<_StorageReport> {
  late Future<ServerStorage> _request = widget.load();

  void _refresh() {
    setState(() {
      _request = widget.load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _request,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;

        return AdminScaffold(
          title: 'Server storage',
          actions: [
            IconButton(tooltip: 'Refresh', onPressed: loading ? null : _refresh, icon: const Icon(Icons.refresh)),
          ],
          body: switch (snapshot.data) {
            final storage? => _StorageOverview(storage: storage),
            null when loading => const Center(child: AppCircularProgressIndicator()),
            null => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Couldn’t load server storage.'),
                  TextButton(onPressed: _refresh, child: const Text('Retry')),
                ],
              ),
            ),
          },
        );
      },
    );
  }
}

class _StorageOverview extends StatefulWidget {
  const _StorageOverview({required this.storage});

  final ServerStorage storage;

  @override
  State<_StorageOverview> createState() => _StorageOverviewState();
}

enum _Grouping { format, size }

class _StorageOverviewState extends State<_StorageOverview> {
  _Grouping _grouping = _Grouping.format;

  @override
  Widget build(BuildContext context) {
    final storage = widget.storage;
    final colors = Theme.of(context).colorScheme;
    final groups = _grouping == _Grouping.format ? storage.byFormat : storage.bySize;
    final count = storage.bookCount;
    final bytes = storage.bookBytes;
    final padding = libraryPageHorizontalPadding(context);

    return SingleChildScrollView(
      padding: EdgeInsets.all(padding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= Breakpoints.tablet * MediaQuery.textScalerOf(context).scale(1);

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (storage.volume case final volume?)
                _Capacity(volume: volume)
              else
                const Text('Storage capacity is unavailable.'),
              Divider(height: wide ? Spacing.xl + Spacing.xs : Spacing.lg),
              if (count == 0)
                const Text('No book files have been uploaded.')
              else ...[
                _header(context, wide, count, bytes),
                const SizedBox(height: Spacing.md),
                Wrap(
                  spacing: Spacing.lg,
                  runSpacing: Spacing.xs,
                  children: [
                    _legend(context, 'Share of files', colors.primary),
                    _legend(context, 'Share of book storage', colors.tertiary),
                  ],
                ),
                const SizedBox(height: Spacing.sm),
                for (final group in groups) ...[
                  if (group != groups.first) const Divider(height: 1),
                  _Comparison(
                    group: group,
                    wide: wide,
                    fileShare: group.count / count,
                    storageShare: bytes == 0 ? 0 : group.sizeBytes / bytes,
                  ),
                ],
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _header(BuildContext context, bool wide, int count, int bytes) {
    final theme = Theme.of(context);
    final title = _grouping == _Grouping.format ? 'Book files by format' : 'Book files by size';

    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: Spacing.xs),
        Text(
          '${_fileCount(count)} totaling ${formatAdminBytes(bytes)}',
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );

    final selector = SegmentedButton<_Grouping>(
      segments: const [
        ButtonSegment(value: _Grouping.format, label: Text('Format')),
        ButtonSegment(value: _Grouping.size, label: Text('File size')),
      ],
      showSelectedIcon: false,
      style: theme.colorScheme == einkColorScheme
          ? SegmentedButton.styleFrom(
              selectedBackgroundColor: theme.colorScheme.primary,
              selectedForegroundColor: theme.colorScheme.onPrimary,
            )
          : null,
      selected: {_grouping},
      onSelectionChanged: (selected) => setState(() => _grouping = selected.single),
    );

    if (wide) {
      return Row(
        children: [
          Expanded(child: heading),
          selector,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading,
        const SizedBox(height: Spacing.sm),
        selector,
      ],
    );
  }

  Widget _legend(BuildContext context, String label, Color color) {
    final theme = Theme.of(context);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(width: 14, height: 7, child: ColoredBox(color: color)),
        const SizedBox(width: Spacing.sm),
        Flexible(
          child: Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ),
      ],
    );
  }
}

String _fileCount(int count) => count == 1 ? '1 file' : '${NumberFormat.decimalPattern().format(count)} files';

class _Capacity extends StatelessWidget {
  const _Capacity({required this.volume});

  final MediaVolume volume;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fraction = volume.totalBytes == 0 ? 0.0 : volume.usedBytes / volume.totalBytes;
    final used = formatAdminBytes(volume.usedBytes);
    final total = formatAdminBytes(volume.totalBytes);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${formatAdminBytes(volume.availableBytes)} available',
          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: Spacing.sm),
        LinearProgressIndicator(value: fraction, minHeight: 6, borderRadius: BorderRadius.circular(2)),
        const SizedBox(height: Spacing.sm),
        Text(
          '$used of $total used (${NumberFormat.percentPattern().format(fraction)})',
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _Comparison extends StatelessWidget {
  const _Comparison({required this.group, required this.wide, required this.fileShare, required this.storageShare});

  final BookFileGroup group;
  final bool wide;
  final double fileShare;
  final double storageShare;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final label = Text(group.label, style: wide ? theme.textTheme.titleMedium : theme.textTheme.titleSmall);

    final bars = Column(
      children: [
        _bar(context, fileShare, _fileCount(group.count), theme.colorScheme.primary, scale),
        const SizedBox(height: 3),
        _bar(context, storageShare, formatAdminBytes(group.sizeBytes), theme.colorScheme.tertiary, scale),
      ],
    );

    return Padding(
      padding: EdgeInsets.symmetric(vertical: wide ? Spacing.listItemPaddingVertical : Spacing.sm),
      child: wide
          ? Row(
              children: [
                SizedBox(width: 160 * scale, child: label),
                const SizedBox(width: Spacing.md),
                Expanded(child: bars),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label,
                const SizedBox(height: Spacing.xs),
                bars,
              ],
            ),
    );
  }

  Widget _bar(BuildContext context, double share, String amount, Color color, double scale) {
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(fontFeatures: [const FontFeature.tabularFigures()]);
    final percent = share > 0 && share < 0.001 ? '<0.1%' : NumberFormat('0.#%').format(share);

    final bar = Align(
      alignment: AlignmentDirectional.centerStart,
      child: FractionallySizedBox(
        widthFactor: share,
        child: SizedBox(
          height: wide ? 17 : 14,
          child: ColoredBox(color: color),
        ),
      ),
    );

    final percentage = Text(
      percent,
      style: style?.copyWith(fontWeight: FontWeight.w600),
      textAlign: TextAlign.end,
    );
    final value = Text(amount, style: style, textAlign: TextAlign.end);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 240 * scale) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(alignment: WrapAlignment.spaceBetween, spacing: Spacing.sm, children: [percentage, value]),
              bar,
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: bar),
            SizedBox(width: 60 * scale, child: percentage),
            SizedBox(width: (wide ? 100 : 86) * scale, child: value),
          ],
        );
      },
    );
  }
}
