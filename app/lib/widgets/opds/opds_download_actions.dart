import 'package:flutter/material.dart';
import 'package:papyrus/opds/opds_browser.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/reader/reader_navigation.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/themes/design_tokens.dart';

Future<void> openOpdsBook(
  BuildContext context,
  OpdsDownloads downloads,
  String bookId, {
  required String? Function() currentId,
  bool closeSheet = false,
}) async {
  final library = downloads.library;
  try {
    if (library != null && !await library.verifyBook(bookId)) {
      return;
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Could not check your library. Try again.')));
    }
    return;
  }

  if (!context.mounted || currentId() != bookId) {
    return;
  }
  if (closeSheet) {
    Navigator.of(context).pop();
  }
  await openBookReader(context, bookId);
}

/// A retry may use corrected credentials, but never a different catalog URL or
/// a job removed by an account switch.
Future<void> retryOpdsDownload(BuildContext context, OpdsDownloadJob job) async {
  if (!context.mounted) {
    return;
  }

  final catalogs = context.read<OpdsCatalogs>();
  final downloads = context.read<OpdsDownloads>();
  final scope = catalogs.scope;
  final revision = catalogs.revision;

  if (!downloads.jobs.contains(job)) {
    return;
  }

  try {
    final catalog = catalogs.find(job.catalog.id);

    if (catalog == null || catalog.uri != job.catalog.uri) {
      throw const OpdsException('The catalog changed. Open the book again to choose a current download.');
    }

    final credentials = await catalogs.credentials(catalog.id);

    if (!context.mounted || catalogs.scope != scope || catalogs.revision != revision || !downloads.jobs.contains(job)) {
      return;
    }

    await downloads.start(catalog, job.publication, job.link, credentials: credentials);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(opdsErrorMessage(error))));
    }
  }
}

/// Keep the same ring mounted through download, import and commit.
class OpdsTransferProgress extends StatelessWidget {
  const OpdsTransferProgress({super.key, required this.job});

  final OpdsDownloadJob job;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: job.downloadPercent,
    builder: (context, progress, _) {
      final theme = Theme.of(context);
      final color = theme.colorScheme.primary;
      final downloading = job.status == OpdsDownloadStatus.downloading;
      final percent = downloading ? progress : null;

      return Center(
        widthFactor: 1,
        heightFactor: 1,
        child: SizedBox.square(
          dimension: TouchTargets.mobileRecommended,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.square(
                dimension: 40,
                child: AppCircularProgressIndicator(
                  value: percent == null ? null : percent / 100,
                  strokeWidth: 2.5,
                  color: color,
                  backgroundColor: color.withValues(alpha: 0.2),
                  semanticsLabel: downloading ? 'Downloading' : 'Adding to library',
                ),
              ),
              if (percent != null)
                SizedBox.square(
                  dimension: 32,
                  child: _percentage(theme, percent),
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _percentage(ThemeData theme, int percent) => ExcludeSemantics(
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        '$percent%',
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.primary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ),
  );
}
