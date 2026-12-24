import 'package:flutter/widgets.dart';
import 'package:papyrus/media/local_cover_image_provider.dart';

/// Share a small set of decoded image sizes across list rows and grid cards.
class CoverThumbnail extends StatelessWidget {
  const CoverThumbnail({super.key, required this.builder});

  final Widget Function(BuildContext context, CoverDecodeSize size) builder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth * MediaQuery.devicePixelRatioOf(context);
      return builder(context, CoverDecodeSize.thumbnail(width));
    },
  );
}
