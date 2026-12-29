import 'package:flutter/material.dart';
import 'package:papyrus/platform/startup_screen_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/platform/startup_screen_web.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/auth/auth_branding.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Continues the web launch screen while Papyrus restores a session or signs in.
class AppLoadingScreen extends StatefulWidget {
  final String semanticsLabel;

  const AppLoadingScreen({super.key, this.semanticsLabel = 'Loading Papyrus'});

  @override
  State<AppLoadingScreen> createState() => _AppLoadingScreenState();
}

class _AppLoadingScreenState extends State<AppLoadingScreen> {
  final _releaseStartup = retainStartupScreen();

  @override
  void dispose() {
    final release = _releaseStartup;
    if (release != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => release());
    }

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_releaseStartup != null) return const SizedBox.expand();

    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      body: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ExcludeSemantics(child: AuthBranding()),
              const SizedBox(height: Spacing.lg),
              SizedBox(
                width: 192,
                child: AppLinearProgressIndicator(
                  color: colors.primary,
                  backgroundColor: colors.surfaceContainerHighest,
                  minHeight: Spacing.xs,
                  semanticsLabel: widget.semanticsLabel,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
