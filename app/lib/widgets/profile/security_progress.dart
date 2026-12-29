import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Reserve the original space and only show progress if the request takes time.
class SecurityProgress extends StatefulWidget {
  final String? label;
  final Color? color;

  const SecurityProgress({super.key, this.label, this.color});

  @override
  State<SecurityProgress> createState() => _SecurityProgressState();
}

class _SecurityProgressState extends State<SecurityProgress> {
  late final Timer _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 300), () => setState(() => _visible = true));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.label;
    return Stack(
      alignment: Alignment.center,
      children: [
        if (label == null)
          const SizedBox(height: 32, width: double.infinity)
        else
          Opacity(opacity: _visible ? 0 : 1, child: Text(label)),
        if (_visible)
          SizedBox.square(
            dimension: 18,
            child: AppCircularProgressIndicator(strokeWidth: 2, color: widget.color, semanticsLabel: label),
          ),
      ],
    );
  }
}
