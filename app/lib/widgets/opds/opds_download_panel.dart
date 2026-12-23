import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/opds/opds_sheet.dart';
import 'package:papyrus/widgets/opds/opds_download_actions.dart';

/// Opens transfer details without consuming space in the catalog feed.
class OpdsDownloadsButton extends StatelessWidget {
  const OpdsDownloadsButton({super.key, required this.downloads, required this.onRetry, this.compact, this.menuItems});

  final OpdsDownloads downloads;
  final ValueChanged<OpdsDownloadJob> onRetry;
  final bool? compact;
  final List<PopupMenuEntry<VoidCallback>>? menuItems;

  void _show(BuildContext context) {
    showOpdsSheet<void>(
      context,
      title: 'Downloads',
      scrollable: false,
      child: _DownloadsList(downloads: downloads, onRetry: onRetry),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: downloads,
    builder: (context, _) {
      final active = downloads.jobs.where((job) => job.isActive).length;
      final failed = downloads.jobs.any((job) => job.status == OpdsDownloadStatus.failed);
      final items = menuItems;

      if (items != null) {
        return PopupMenuButton<VoidCallback>(
          tooltip: 'Catalog options',
          popUpAnimationStyle: AppMotion.animationStyle(context),
          icon: Badge(
            isLabelVisible: active > 0 || failed,
            label: Text(active > 0 ? '$active' : '!'),
            child: const Icon(Icons.more_vert),
          ),
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(value: () => _show(context), child: const Text('Downloads')),
            ...items,
          ],
        );
      }

      final icon = Badge(
        isLabelVisible: active > 0,
        label: Text('$active'),
        child: Icon(
          failed ? Icons.error_outline : Icons.downloading_outlined,
          color: failed ? Theme.of(context).colorScheme.error : null,
        ),
      );

      if (compact ?? MediaQuery.sizeOf(context).width < 600) {
        return IconButton(tooltip: 'Downloads', onPressed: () => _show(context), icon: icon);
      }

      return Tooltip(
        message: 'Downloads',
        child: TextButton.icon(onPressed: () => _show(context), icon: icon, label: const Text('Downloads')),
      );
    },
  );
}

class _DownloadsList extends StatelessWidget {
  const _DownloadsList({required this.downloads, required this.onRetry});
  final OpdsDownloads downloads;
  final ValueChanged<OpdsDownloadJob> onRetry;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: downloads,
    builder: (context, _) {
      final jobs = downloads.jobs;

      if (jobs.isEmpty) {
        return const SingleChildScrollView(
          primary: true,
          child: EmptyState.compact(icon: Icons.downloading_outlined, title: 'No downloads yet'),
        );
      }

      return ListView.separated(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: jobs.length,
        separatorBuilder: (_, _) => const Padding(
          padding: EdgeInsets.symmetric(vertical: Spacing.sm),
          child: Divider(),
        ),
        itemBuilder: (context, index) => _job(context, jobs[index]),
      );
    },
  );

  Widget _job(BuildContext context, OpdsDownloadJob job) {
    final theme = Theme.of(context);

    final bookId = job.status == OpdsDownloadStatus.complete ? downloads.importedId(job) : null;
    final status = job.status == OpdsDownloadStatus.complete && bookId == null
        ? 'Removed from library'
        : opdsDownloadStatus(job);
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(job.publication.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
        const SizedBox(height: Spacing.xs),
        Text(status, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
      ],
    );

    final actions = job.isActive
        ? OpdsTransferProgress(job: job, downloads: downloads)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: TextButton(
                  onPressed: bookId == null
                      ? () => onRetry(job)
                      : () => openOpdsBook(
                          context,
                          downloads,
                          bookId,
                          currentId: () => downloads.importedId(job),
                          closeSheet: true,
                        ),
                  child: Text(bookId == null ? 'Retry' : 'Open book'),
                ),
              ),
              IconButton(
                tooltip: 'Dismiss download',
                onPressed: () => downloads.dismiss(job.key),
                icon: const Icon(Icons.close, size: IconSizes.small),
              ),
            ],
          );

    return Column(
      key: ValueKey(job.key),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final slot = SizedBox(
              width: 156 * scale,
              height: 48 * scale.clamp(1, 2),
              child: Align(alignment: AlignmentDirectional.centerEnd, child: actions),
            );

            if (constraints.maxWidth < 300 * scale) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  info,
                  Align(alignment: AlignmentDirectional.centerEnd, child: slot),
                ],
              );
            }

            return Row(
              children: [
                Expanded(child: info),
                const SizedBox(width: Spacing.sm),
                slot,
              ],
            );
          },
        ),
        if (job.error != null)
          Text(job.error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
      ],
    );
  }
}

String opdsDownloadStatus(OpdsDownloadJob job) => switch (job.status) {
  OpdsDownloadStatus.downloading ||
  OpdsDownloadStatus.importing ||
  OpdsDownloadStatus.committing => 'Adding to library…',
  OpdsDownloadStatus.complete => 'Added to library',
  OpdsDownloadStatus.failed => 'Download failed',
  OpdsDownloadStatus.cancelled => 'Cancelled',
};
