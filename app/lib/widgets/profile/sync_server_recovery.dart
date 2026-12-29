import 'package:flutter/material.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/themes/app_theme.dart';

/// Resolve a saved HTTP address before creating any authenticated clients.
class SyncServerRecovery extends StatefulWidget {
  const SyncServerRecovery({
    super.key,
    required this.settings,
    required this.server,
    required this.eink,
    required this.child,
  });

  final SyncSettingsProvider settings;
  final CustomSyncServer server;
  final bool eink;
  final Widget child;

  @override
  State<SyncServerRecovery> createState() => _SyncServerRecoveryState();
}

class _SyncServerRecoveryState extends State<SyncServerRecovery> {
  bool _ready = false;
  bool _checking = false;
  bool _failed = false;

  Future<void> _upgrade() async {
    setState(() => _checking = true);

    try {
      await widget.settings.updateCustomServer(widget.server.id, widget.server.secureUri.toString());

      if (mounted) {
        setState(() => _ready = true);
      }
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
  void dispose() {
    widget.settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) {
      return widget.child;
    }

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: widget.eink ? AppTheme.eink : AppTheme.light,
      darkTheme: widget.eink ? AppTheme.eink : AppTheme.dark,
      home: Scaffold(
        body: Center(
          child: AlertDialog(
            scrollable: true,
            title: const Text('Reconnect your server'),
            content: Text(
              _failed
                  ? 'Could not connect securely. Check that the server supports HTTPS. Your saved library stays on this device.'
                  : 'Papyrus now requires HTTPS for ${widget.server.secureUri.host}. Sign in again to sync your library and pending changes.',
            ),
            actions: [
              TextButton(
                onPressed: _checking
                    ? null
                    : () {
                        widget.settings.selectServer(SyncSettingsProvider.officialServerId);
                        setState(() => _ready = true);
                      },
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
