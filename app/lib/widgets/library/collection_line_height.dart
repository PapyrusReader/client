import 'package:flutter/material.dart';

double collectionLineHeight(BuildContext context, TextStyle? style) {
  final painter = TextPainter(
    text: TextSpan(text: ' ', style: DefaultTextStyle.of(context).style.merge(style)),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  );

  final height = painter.preferredLineHeight;
  painter.dispose();
  return height;
}
