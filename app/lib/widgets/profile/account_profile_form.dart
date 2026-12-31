import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/services/profile_photo.dart';
import 'package:papyrus/widgets/profile/account_email.dart';
import 'package:papyrus/widgets/profile/profile_avatar.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

class AccountProfileForm extends StatefulWidget {
  const AccountProfileForm({super.key});

  @override
  State<AccountProfileForm> createState() => _AccountProfileFormState();
}

class _AccountProfileFormState extends State<AccountProfileForm> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  bool _editing = false;
  bool _saving = false;
  String? _message;
  bool _pickingPhoto = false;
  bool _removingPhoto = false;
  Uint8List? _photoBytes;
  String? _loadedPhotoUrl;
  Uint8List? _savedPhotoBytes;
  int _photoLoadGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final auth = context.watch<AuthProvider>();
    final url = auth.user?.avatarUrl;

    if (url != _loadedPhotoUrl) {
      _loadedPhotoUrl = url;
      _savedPhotoBytes = null;
      final generation = ++_photoLoadGeneration;

      if (url != null && url.startsWith('/users/me/avatar/')) {
        unawaited(_loadSavedPhoto(auth, url, generation));
      }
    }
  }

  Future<void> _loadSavedPhoto(AuthProvider auth, String url, int generation) async {
    try {
      final bytes = await auth.downloadProfilePhoto(url);

      if (mounted && generation == _photoLoadGeneration) {
        setState(() => _savedPhotoBytes = bytes);
      }
    } catch (_) {
      // A failed download must not discard a newly saved photo or an unsaved selection.
    }
  }

  void _edit() {
    _nameController.text = context.read<AuthProvider>().profileDisplayName;
    setState(() => _editing = true);
  }

  void _cancel() {
    setState(() {
      _editing = false;
      _removingPhoto = false;
      _photoBytes = null;
      _message = null;
    });
  }

  void _removePhoto() {
    final auth = context.read<AuthProvider>();

    setState(() {
      _removingPhoto = _hasSavedPhoto(auth);
      _photoBytes = null;
      _message = null;
    });
  }

  bool _hasSavedPhoto(AuthProvider auth) =>
      auth.profilePhotoBytes != null || (auth.user?.avatarUrl?.isNotEmpty ?? false);

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final user = auth.user;
    final email = user?.email?.trim();
    final canVerify = auth.isSignedIn && user?.emailVerified == false && email != null && email.isNotEmpty;

    final address = AccountEmail(
      key: ValueKey((auth.serverKey, user?.userId, email, canVerify)),
      email: email,
      canVerify: canVerify,
    );

    final pickPhoto = _editing && auth.canEditProfile && !_saving && !_pickingPhoto ? _pickPhoto : null;
    final hasPhoto = !_removingPhoto && (_photoBytes != null || _hasSavedPhoto(auth));

    final avatar = ProfileAvatar(
      name: auth.profileDisplayName,
      url: _removingPhoto ? null : user?.avatarUrl,
      bytes: _removingPhoto ? null : _photoBytes ?? _savedPhotoBytes ?? auth.profilePhotoBytes,
      editing: _editing,
      onPickPhoto: pickPhoto,
    );

    final removePhoto = _editing && hasPhoto
        ? IconButton(
            tooltip: 'Remove photo',
            icon: const Icon(Icons.delete_outline),
            color: Theme.of(context).colorScheme.error,
            onPressed: pickPhoto == null ? null : _removePhoto,
          )
        : null;

    final titleStyle = Theme.of(context).textTheme.titleMedium;

    // Reserve the taller label's height if either wraps at larger text sizes.
    final title = IndexedStack(
      index: _editing ? 1 : 0,
      alignment: AlignmentDirectional.centerStart,
      children: [
        Text(auth.profileDisplayName, style: titleStyle),
        TextButton(
          style: TextButton.styleFrom(
            animationDuration: Duration.zero,
            padding: EdgeInsets.zero,
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: titleStyle,
          ),
          onPressed: pickPhoto,
          child: Text(_pickingPhoto ? 'Opening photo…' : 'Change photo'),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ProfileHeader(
          avatar: avatar,
          removePhoto: removePhoto,
          title: title,
          address: auth.isOfflineMode || canVerify ? null : address,
          onEdit: auth.canEditProfile ? _edit : null,
          editing: _editing,
        ),
        if (canVerify) ...[
          const SizedBox(height: Spacing.sm),
          address,
        ],
        if (_editing) ...[
          const SizedBox(height: Spacing.md),
          _buildEditor(auth),
        ],
      ],
    );
  }

  Widget _buildEditor(AuthProvider auth) {
    final hasChanges = _nameController.text.trim() != auth.profileDisplayName || _photoBytes != null || _removingPhoto;
    final busy = _saving || _pickingPhoto;
    final canSave = auth.canEditProfile && !busy && hasChanges;

    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormError(_message),
          ValidatedTextFormField(
            controller: _nameController,
            enabled: auth.canEditProfile && !_saving,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.name],
            decoration: const InputDecoration(labelText: 'Display name'),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Name cannot be empty';
              }

              if (value.trim().length > 100) {
                return 'Name is too long';
              }

              return null;
            },
            onChanged: (_) => setState(() => _message = null),
            onFieldSubmitted: (_) {
              if (canSave) {
                _save();
              }
            },
          ),
          const SizedBox(height: Spacing.md),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: Spacing.sm,
            children: [
              TextButton(onPressed: busy ? null : _cancel, child: const Text('Cancel')),
              FilledButton(
                onPressed: canSave ? _save : null,
                child: _saving
                    ? const SizedBox.square(
                        dimension: 20,
                        child: AppCircularProgressIndicator(strokeWidth: 2, semanticsLabel: 'Saving profile'),
                      )
                    : const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _pickPhoto() async {
    setState(() {
      _pickingPhoto = true;
      _message = null;
    });

    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png'],
      );

      if (file == null || !mounted) {
        return;
      }

      final size = file.lengthSync();

      if (size != null && size > maxProfilePhotoBytes) {
        throw const FormatException('Choose a photo smaller than 5 MB.');
      }

      final bytes = await prepareProfilePhoto(await file.readAsBytes());

      if (mounted) {
        setState(() {
          _photoBytes = bytes;
          _removingPhoto = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _message = error is FormatException ? error.message : 'Could not open this photo. Please try again.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _pickingPhoto = false);
      }
    }
  }

  Future<void> _save() async {
    if (!validateAndFocusForm(_formKey.currentState!)) {
      return;
    }

    setState(() {
      _saving = true;
      _message = null;
    });

    final auth = context.read<AuthProvider>();
    final name = _nameController.text.trim();
    final success = await auth.updateProfile(
      displayName: name,
      photoBytes: _photoBytes,
      removePhoto: _removingPhoto,
    );

    if (!mounted) {
      return;
    }

    setState(() {
      _saving = false;
      _message = success ? null : auth.error ?? 'Could not save your profile. Please try again.';

      if (success) {
        _editing = false;

        if (_photoBytes != null || _removingPhoto) {
          _savedPhotoBytes = _photoBytes;
          _loadedPhotoUrl = auth.user?.avatarUrl;
          _photoLoadGeneration++;
        }

        _photoBytes = null;
        _removingPhoto = false;
      }
    });
  }
}

class _ProfileHeader extends StatelessWidget {
  final Widget avatar;
  final Widget? removePhoto;
  final Widget title;
  final Widget? address;
  final VoidCallback? onEdit;
  final bool editing;

  const _ProfileHeader({
    required this.avatar,
    required this.removePhoto,
    required this.title,
    required this.address,
    required this.onEdit,
    required this.editing,
  });

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final edit = TextButton(
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: const Size.square(TouchTargets.mobileRecommended),
      ),
      onPressed: onEdit,
      child: const Text('Edit'),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth / textScale;
        final stackAction = width < 280;
        final stackAddress = stackAction || (onEdit != null && width < 344);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                avatar,
                const SizedBox(width: Spacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [title, if (!stackAddress) ?address],
                  ),
                ),
                if (!stackAction && onEdit != null) ...[
                  const SizedBox(width: Spacing.sm),
                  IndexedStack(
                    index: editing ? 1 : 0,
                    alignment: Alignment.center,
                    children: [edit, removePhoto ?? const SizedBox.shrink()],
                  ),
                ],
              ],
            ),
            if (stackAddress && address != null) ...[const SizedBox(height: Spacing.xs), address!],
            if (stackAction && onEdit != null)
              Align(alignment: AlignmentDirectional.centerEnd, child: editing ? removePhoto : edit),
          ],
        );
      },
    );
  }
}
