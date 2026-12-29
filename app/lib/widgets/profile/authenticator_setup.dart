import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:qr_flutter/qr_flutter.dart';

class AuthenticatorPairing extends StatefulWidget {
  final AuthenticatorSetup setup;
  const AuthenticatorPairing({super.key, required this.setup});

  @override
  State<AuthenticatorPairing> createState() => _AuthenticatorPairingState();
}

class _AuthenticatorPairingState extends State<AuthenticatorPairing> {
  bool _manual = false;

  String get _displayKey => RegExp('.{1,16}')
      .allMatches(widget.setup.key)
      .map((row) => RegExp('.{1,4}').allMatches(row[0]!).map((group) => group[0]).join(' '))
      .join('\n');

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _manual ? 'Enter this key in your authenticator app.' : 'Scan with your authenticator app.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: Spacing.md),
        if (_manual) ...[
          SelectableText(
            _displayKey,
            textAlign: TextAlign.center,
            style: const TextStyle(fontFamily: 'monospace', height: 1.6),
          ),
          const SizedBox(height: Spacing.md),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: Spacing.md,
            runSpacing: Spacing.sm,
            children: [
              _CopyButton(value: widget.setup.key, label: 'Copy setup key'),
              OutlinedButton.icon(
                onPressed: () => setState(() => _manual = false),
                style: _codeActionStyle,
                icon: const Icon(Icons.qr_code, size: IconSizes.small),
                label: const Text('Show QR code'),
              ),
            ],
          ),
        ] else ...[
          Center(
            child: SizedBox.square(
              dimension: 216,
              child: QrImageView(
                data: widget.setup.uri,
                padding: const EdgeInsets.all(Spacing.lg),
                backgroundColor: Colors.white,
                errorCorrectionLevel: QrErrorCorrectLevel.M,
                semanticsLabel: 'Authenticator setup QR code',
              ),
            ),
          ),
          const SizedBox(height: Spacing.sm),
          Center(
            child: TextButton(
              onPressed: () => setState(() => _manual = true),
              child: const Text('Enter a setup key instead'),
            ),
          ),
        ],
        const SizedBox(height: Spacing.md),
      ],
    );
  }
}

final _codeActionStyle = OutlinedButton.styleFrom(
  minimumSize: const Size(120, ComponentSizes.buttonHeightMobile),
  padding: const EdgeInsets.symmetric(horizontal: Spacing.sm, vertical: Spacing.buttonPaddingVertical),
);

class _CopyButton extends StatefulWidget {
  final String value;
  final String label;
  const _CopyButton({required this.value, required this.label});

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  Timer? _reset;
  bool? _copied;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    bool copied;
    try {
      await Clipboard.setData(ClipboardData(text: widget.value));
      copied = true;
    } catch (_) {
      copied = false;
    }

    if (!mounted) return;
    _reset?.cancel();
    setState(() => _copied = copied);
    _reset = Timer(const Duration(seconds: 2), () => setState(() => _copied = null));
  }

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: _copy,
      style: _codeActionStyle,
      icon: Icon(_copied == true ? Icons.check : Icons.copy_outlined, size: IconSizes.small),
      label: IndexedStack(
        alignment: Alignment.center,
        index: _copied == null ? 0 : 1,
        children: [
          Text(widget.label),
          if (_copied != null) Text(_copied! ? 'Copied' : 'Retry copy'),
        ],
      ),
    );
  }
}

class SaveRecoveryCodes extends StatefulWidget {
  final List<String> codes;
  const SaveRecoveryCodes({super.key, required this.codes});

  @override
  State<SaveRecoveryCodes> createState() => _SaveRecoveryCodesState();
}

class _SaveRecoveryCodesState extends State<SaveRecoveryCodes> {
  bool _failed = false;
  String get _contents => widget.codes.join('\n');

  Future<void> _download() async {
    if (_failed) setState(() => _failed = false);

    try {
      await FilePicker.saveFile(
        fileName: 'papyrus-recovery-codes.txt',
        mimeType: 'text/plain',
        bytes: utf8.encode(_contents),
      );
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final middle = (widget.codes.length + 1) ~/ 2;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Store these codes somewhere safe. Each can be used once.'),
        const SizedBox(height: Spacing.lg),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: Spacing.xl,
          children: [
            for (final column in [widget.codes.take(middle), widget.codes.skip(middle)])
              if (column.isNotEmpty)
                SelectableText(column.join('\n'), style: const TextStyle(fontFamily: 'monospace', height: 1.8)),
          ],
        ),
        const SizedBox(height: Spacing.md),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: Spacing.md,
          runSpacing: Spacing.sm,
          children: [
            _CopyButton(value: _contents, label: 'Copy'),
            OutlinedButton.icon(
              onPressed: _download,
              style: _codeActionStyle,
              icon: const Icon(Icons.download_outlined, size: IconSizes.small),
              label: const Text('Download'),
            ),
          ],
        ),
        if (_failed)
          Text(
            'Couldn’t save the file. Try copying the codes.',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }
}
