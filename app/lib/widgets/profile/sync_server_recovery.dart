import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/themes/app_theme.dart';

/// Resolve a saved HTTP address before creating any authenticated clients.
class SyncServerRecovery extends StatefulWidget {
  const SyncServerRecovery({
    super.key,
    required this.settings,
    required this.server,
    required this.eink,
    required this.onContinueOffline,
  });

  final SyncSettingsProvider settings;
  final CustomSyncServer server;
  final bool eink;
  final VoidCallback onContinueOffline;

  @override
  State<SyncServerRecovery> createState() => _SyncServerRecoveryState();
}

class _SyncServerRecoveryState extends State<SyncServerRecovery> {
  bool _checking = false;
  bool _failed = false;

  Future<void> _upgrade() async {
    setState(() {
      _failed = false;
      _checking = true;
    });

    try {
      await widget.settings.updateCustomServer(widget.server.id, widget.server.secureUri.toString());
    } catch (_) {
      if (mounted) {
        setState(() {
          _checking = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: widget.eink ? AppTheme.eink : AppTheme.light,
      darkTheme: widget.eink ? AppTheme.eink : AppTheme.dark,
      home: Scaffold(
        body: Center(
          child: AlertDialog(
            scrollable: true,
            title: const Text('Reconnect your server'),
            content: _failed
                ? const InlineError(
                    'Could not connect securely. Check that the server supports HTTPS. Your saved library stays on this device.',
                  )
                : Text(
                    'Papyrus now requires HTTPS for ${widget.server.secureUri.host}. Sign in again to sync your library and pending changes.',
                  ),
            actions: [
              TextButton(
                onPressed: _checking ? null : widget.onContinueOffline,
                child: const Text('Continue offline'),
              ),
              TextButton(
                onPressed: _checking ? null : () => widget.settings.selectServer(SyncSettingsProvider.officialServerId),
                child: const Text('Use official server'),
              ),
              FilledButton(
                onPressed: _checking ? null : _upgrade,
                child: Text(_checking ? 'Connecting…' : 'Reconnect with HTTPS'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
