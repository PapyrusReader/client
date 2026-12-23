import 'package:flutter/material.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_publication_content.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book_details/book_details_sections.dart';

class OpdsPublicationInformation extends StatelessWidget {
  const OpdsPublicationInformation({super.key, required this.catalog, required this.publication, this.onNavigate});
  final OpdsCatalog catalog;
  final OpdsPublication publication;
  final ValueChanged<Uri>? onNavigate;

  @override
  Widget build(BuildContext context) {
    final content = OpdsPublicationContent.from(catalog, publication);
    final theme = Theme.of(context);

    final related = publication.links.where(
      (link) =>
          link.hasRel('related') &&
          const {'application/atom+xml', 'application/opds+json'}.contains(link.type?.split(';').first.trim()) &&
          link.title != null &&
          isOpdsUri(link.uri),
    );
    final subjects = <String, Uri?>{for (final subject in content.subjects) subject: null};
    final more = <String, Uri>{};

    for (final link in related) {
      final label = link.title!.replaceFirst(RegExp(r'…$'), '');
      final subject = label.replaceFirst(RegExp(r'^On '), '');

      if (subjects.containsKey(subject)) {
        subjects[subject] = link.uri;
      } else {
        more[label] = link.uri;
      }
    }

    Widget linkRow(String text, Uri? uri) {
      if (uri == null || onNavigate == null) {
        return Padding(
          padding: const EdgeInsets.only(bottom: Spacing.xs),
          child: Text(text),
        );
      }

      return TextButton.icon(
        style: TextButton.styleFrom(alignment: AlignmentDirectional.centerStart, padding: EdgeInsets.zero),
        onPressed: () => onNavigate!(uri),
        label: Text(text),
        iconAlignment: IconAlignment.end,
        icon: const Icon(Icons.chevron_right, size: IconSizes.small),
      );
    }

    final description = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (content.description?.isNotEmpty == true) ...[
          const BookDetailsSectionTitle('Description'),
          const SizedBox(height: Spacing.sm),
          Text(
            content.description!,
            key: const Key('opds-description'),
            style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
          ),
        ],
      ],
    );

    final additionalDetails = <Widget>[
      if (content.subjects.isNotEmpty) ...[
        const SizedBox(height: Spacing.lg),
        const BookDetailsSectionTitle('Subjects'),
        const SizedBox(height: Spacing.sm),
        for (final subject in subjects.entries) linkRow(subject.key, subject.value),
      ],
      if (more.isNotEmpty && onNavigate != null) ...[
        const SizedBox(height: Spacing.lg),
        const BookDetailsSectionTitle('Related collections'),
        for (final link in more.entries) linkRow(link.key, link.value),
      ],
    ];

    final information = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const BookDetailsSectionTitle('Information'),
        const SizedBox(height: Spacing.sm),
        BookMetadataRows(entries: content.information.entries.map((entry) => (entry.key, entry.value)).toList()),
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.md),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (content.information.isEmpty) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [description, ...additionalDetails],
            );
          }

          if (content.description?.isNotEmpty != true && additionalDetails.isEmpty) {
            return information;
          }

          if (constraints.maxWidth >= 700 * MediaQuery.textScalerOf(context).scale(1)) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [description, ...additionalDetails],
                  ),
                ),
                const SizedBox(width: Spacing.xxl),
                Expanded(flex: 4, child: information),
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              description,
              if (content.description?.isNotEmpty == true) const SizedBox(height: Spacing.lg),
              information,
              ...additionalDetails,
            ],
          );
        },
      ),
    );
  }
}
