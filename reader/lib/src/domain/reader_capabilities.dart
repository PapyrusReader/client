import 'reader_types.dart';

final class ReaderCapabilities {
  const ReaderCapabilities({
    this.supportsPagination = false,
    this.supportsScrolling = false,
    this.supportsTextCustomization = false,
    this.supportsPublisherFonts = false,
    this.supportsColumnMode = false,
    this.supportsPageTurnAnimation = false,
    this.supportsLinkHighlighting = false,
    this.supportsPageAppearance = true,
    this.supportsColumnsInScroll = true,
  });

  /// Controls available before a document is opened with a built-in engine.
  factory ReaderCapabilities.forFormat(
    ReaderFormat format, {
    bool linkTools = true,
    bool publisherFonts = true,
    bool pageTurnAnimation = true,
  }) => ReaderCapabilities(
    supportsPagination: true,
    supportsScrolling: true,
    supportsTextCustomization: format.isReflowable,
    supportsPublisherFonts: publisherFonts && format == ReaderFormat.epub,
    supportsColumnMode: true,
    supportsColumnsInScroll: !format.isReflowable,
    supportsPageTurnAnimation: pageTurnAnimation,
    supportsLinkHighlighting: format == ReaderFormat.pdf && linkTools,
    supportsPageAppearance: format.isReflowable || format == ReaderFormat.pdf,
  );

  final bool supportsPageAppearance;
  final bool supportsColumnsInScroll;
  final bool supportsPagination;
  final bool supportsScrolling;
  final bool supportsTextCustomization;
  final bool supportsPublisherFonts;
  final bool supportsColumnMode;
  final bool supportsPageTurnAnimation;
  final bool supportsLinkHighlighting;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderCapabilities &&
          supportsPageAppearance == other.supportsPageAppearance &&
          supportsColumnsInScroll == other.supportsColumnsInScroll &&
          supportsPagination == other.supportsPagination &&
          supportsScrolling == other.supportsScrolling &&
          supportsTextCustomization == other.supportsTextCustomization &&
          supportsPublisherFonts == other.supportsPublisherFonts &&
          supportsColumnMode == other.supportsColumnMode &&
          supportsPageTurnAnimation == other.supportsPageTurnAnimation &&
          supportsLinkHighlighting == other.supportsLinkHighlighting;

  @override
  int get hashCode => Object.hash(
    supportsPageAppearance,
    supportsColumnsInScroll,
    supportsPagination,
    supportsScrolling,
    supportsTextCustomization,
    supportsPublisherFonts,
    supportsColumnMode,
    supportsPageTurnAnimation,
    supportsLinkHighlighting,
  );
}
