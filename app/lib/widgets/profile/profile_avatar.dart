import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';

class ProfileAvatar extends StatelessWidget {
  final String name;
  final String? url;
  final Uint8List? bytes;
  final bool editing;
  final VoidCallback? onPickPhoto;

  const ProfileAvatar({
    super.key,
    required this.name,
    required this.url,
    required this.bytes,
    required this.editing,
    required this.onPickPhoto,
  });

  String get _initials {
    final parts = name.trim().split(RegExp(r'\s+'));

    if (parts.first.isEmpty) return '';

    final first = parts.first.characters.first;
    final last = parts.length > 1 ? parts.last.characters.first : '';
    return '$first$last'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final initials = _initials;
    final color = theme.colorScheme.onPrimaryContainer;

    final fallback = initials.isEmpty
        ? Icon(Icons.person_outline, color: color)
        : Padding(
            padding: const EdgeInsets.all(Spacing.sm),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(initials, style: theme.textTheme.titleMedium?.copyWith(color: color)),
            ),
          );

    final avatar = ClipOval(
      child: SizedBox.square(
        dimension: TouchTargets.mobileRecommended,
        child: ColoredBox(
          color: theme.colorScheme.primaryContainer,
          child: _photo(ExcludeSemantics(child: fallback)),
        ),
      ),
    );

    if (!editing) return avatar;

    return MouseRegion(
      cursor: onPickPhoto == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(onTap: onPickPhoto, excludeFromSemantics: true, child: avatar),
    );
  }

  ImageProvider? get _image {
    if (bytes != null) return MemoryImage(bytes!);

    final avatar = url == null ? null : Uri.tryParse(url!);

    if (avatar != null && avatar.isScheme('https') && avatar.host.isNotEmpty && avatar.userInfo.isEmpty) {
      return NetworkImage(avatar.toString());
    }

    return null;
  }

  Widget _photo(Widget fallback) {
    final image = _image;

    if (image == null) return fallback;

    return Image(
      image: image,
      fit: BoxFit.cover,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => fallback,
      frameBuilder: (context, child, frame, _) {
        if (frame == null) return fallback;
        if (editing) return child;

        return IconButton(
          tooltip: 'Preview photo',
          padding: EdgeInsets.zero,
          mouseCursor: SystemMouseCursors.click,
          onPressed: () => _preview(context, image),
          icon: SizedBox.expand(child: child),
        );
      },
    );
  }

  void _preview(BuildContext context, ImageProvider image) {
    showDialog<void>(
      context: context,
      animationStyle: AppMotion.animationStyle(context),
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.all(Spacing.md),
        constraints: const BoxConstraints(maxWidth: ComponentSizes.dialogMaxWidth),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            InteractiveViewer(
              child: Image(
                image: image,
                fit: BoxFit.contain,
                width: double.infinity,
                semanticLabel: 'Profile photo',
              ),
            ),
            PositionedDirectional(
              top: Spacing.sm,
              end: Spacing.sm,
              child: CloseButton(
                style: IconButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.surface,
                  foregroundColor: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
