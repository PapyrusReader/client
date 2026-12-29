import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/shared/destructive_confirmation.dart';

class ActiveSessions extends StatefulWidget {
  final AccountSecurity security;
  final List<AccountSession> sessions;
  final bool refreshFailed;
  final Future<SecurityStatus> Function() onChanged;

  const ActiveSessions({
    super.key,
    required this.security,
    required this.sessions,
    this.refreshFailed = false,
    required this.onChanged,
  });

  @override
  State<ActiveSessions> createState() => _ActiveSessionsState();
}

class _ActiveSessionsState extends State<ActiveSessions> {
  bool _busy = false;
  bool _failed = false;

  bool get _needsRefresh => widget.refreshFailed || _failed;

  (String, IconData) _platform(AccountSession session) => switch (session.deviceLabel) {
    'flutter-android' => ('Android', Icons.android),
    'flutter-iOS' => ('iOS', Icons.phone_iphone_outlined),
    'flutter-macOS' => ('macOS', Icons.desktop_mac_outlined),
    'flutter-windows' => ('Windows', Icons.window_outlined),
    'flutter-linux' => ('Linux', Icons.computer_outlined),
    _ => switch (session.clientType) {
      'web' => ('Web', Icons.language_outlined),
      'mobile' => ('Mobile', Icons.smartphone_outlined),
      'desktop' => ('Desktop', Icons.desktop_windows_outlined),
      _ => ('Unknown device', Icons.devices_outlined),
    },
  };

  String _signedIn(AccountSession session) {
    final date = session.created;
    final now = DateTime.now();
    final day = DateUtils.isSameDay(now, date)
        ? 'today'
        : (date.year == now.year ? DateFormat.MMMd() : DateFormat.yMMMd()).format(date);
    final minute = date.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute;
    final sameMinute = widget.sessions.any(
      (other) =>
          other.id != session.id &&
          other.created.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute == minute &&
          _platform(other) == _platform(session),
    );
    final time = sameMinute ? DateFormat.jms() : DateFormat.jm();
    return 'Signed in $day at ${time.format(date)}';
  }

  String _logoutTitle(AccountSession session) {
    final name = _platform(session).$1;
    if (name == 'Unknown device') return 'Log out of this session?';

    final platform = switch (name) {
      'Web' || 'Mobile' || 'Desktop' => name.toLowerCase(),
      _ => name,
    };
    return 'Log out of this $platform\u00a0session?';
  }

  Future<void> _confirm([AccountSession? session]) async {
    final confirmed = await showDestructiveConfirmation(
      context: context,
      title: session == null ? 'Log out all other sessions?' : _logoutTitle(session),
      message: session == null ? null : _signedIn(session),
      actionLabel: 'Log out',
    );

    if (mounted && confirmed) {
      await _update(revoke: true, session: session);
    }
  }

  Future<void> _update({bool revoke = false, AccountSession? session}) async {
    if (_busy) {
      return;
    }

    setState(() => _busy = true);

    try {
      if (revoke) {
        await widget.security.revoke(session);
      }

      if (!mounted) {
        return;
      }

      await widget.onChanged();
      _failed = false;
    } catch (_) {
      if (mounted) {
        setState(() => _failed = true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _row(AccountSession session) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final (name, icon) = _platform(session);
      final colors = theme.colorScheme;
      final trailing = session.current
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: Spacing.sm),
              child: Text('This session', style: theme.textTheme.labelLarge?.copyWith(color: colors.primary)),
            )
          : _button('Log out', () => _confirm(session));
      final stack = constraints.maxWidth < 300 * MediaQuery.textScalerOf(context).scale(1);
      final row = SettingsRow(
        leading: Icon(
          icon,
          size: IconSizes.listItem,
          color: session.current ? colors.primary : colors.onSurfaceVariant,
        ),
        label: name,
        labelStyle: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        value: _signedIn(session),
        padding: const EdgeInsets.symmetric(vertical: Spacing.listItemPaddingVertical),
        showChevron: false,
        trailing: stack ? const SizedBox.shrink() : trailing,
      );

      if (!stack) return row;
      return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [row, trailing]);
    },
  );

  Widget _button(String title, VoidCallback action) => TextButton(
    style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
    onPressed: _busy || _needsRefresh ? null : action,
    child: Text(title, textAlign: TextAlign.end),
  );

  @override
  Widget build(BuildContext context) {
    final others = widget.sessions.where((item) => !item.current);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final session in widget.sessions.where((item) => item.current)) _row(session),
        for (final session in others) _row(session),
        if (others.length > 1) ...[
          const Divider(height: Spacing.md),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _button('Log out all other sessions', _confirm),
          ),
        ],
        if (_needsRefresh)
          InlineError(
            'Couldn’t update sessions.',
            action: TextButton(onPressed: _busy ? null : () => _update(), child: const Text('Refresh')),
          ),
      ],
    );
  }
}
