import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/members.dart';
import 'security_screens.dart' show VerificationScreen;
import '../widgets/avatar.dart';
import 'new_chat_screen.dart' show friendlyError, showError;

/// "Admin", "Moderator"…; null for ordinary members.
String? roleLabel(Role? role) => switch (role) {
  Role.owner => 'Owner',
  Role.admin => 'Admin',
  Role.moderator => 'Moderator',
  Role.member || null => null,
};

/// A person: picture, name, Matrix ID, and what one can do with them. Opened
/// from a chat ([roomId]) it also shows their role there and, for admins and
/// moderators, removing or banning them.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    required this.client,
    required this.userId,
    this.roomId,
    this.onOpenRoom,
  });

  final TesseraClient client;
  final String userId;
  final String? roomId;

  /// Opens a chat (the direct chat with them).
  final void Function(String roomId)? onOpenRoom;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  UserProfile? _profile;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await widget.client.userProfile(
        userId: widget.userId,
        roomId: widget.roomId,
      );
      if (mounted) setState(() => _profile = p);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Runs [action] with a progress bar; reloads the profile afterwards.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _message() async {
    final open = widget.onOpenRoom;
    if (open == null || _busy) return;
    setState(() => _busy = true);
    try {
      final roomId = await widget.client.openDirectChat(userId: widget.userId);
      if (mounted) open(roomId);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _name => _profile?.displayName ?? widget.userId;

  /// Emoji verification with them; after a changed identity, first accepts the
  /// new one as unverified.
  Future<void> _verify(UserProfile p) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (p.identityChanged) {
        await widget.client.withdrawVerification(userId: p.userId);
      }
      final v = await widget.client.verifyUser(userId: p.userId);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<bool>(
          builder: (_) => VerificationScreen(verification: v, name: _name),
        ),
      );
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleIgnore(UserProfile p) async {
    if (!p.ignored) {
      final ok = await _confirm(
        title: 'Ignore $_name?',
        body:
            'You won\'t see their messages or invitations anymore, in any chat. '
            'You can undo this here.',
        action: 'Ignore',
      );
      if (ok == null) return;
    }
    await _run(
      () => widget.client.setIgnored(userId: p.userId, ignored: !p.ignored),
    );
  }

  Future<void> _remove({required bool ban}) async {
    final reason = await _confirm(
      title: ban ? 'Ban $_name?' : 'Remove $_name?',
      body: ban
          ? 'They will be removed and can\'t join this chat again until unbanned.'
          : 'They will be removed from this chat. They can join again if invited.',
      action: ban ? 'Ban' : 'Remove',
      askReason: true,
    );
    if (reason == null) return;
    final roomId = widget.roomId!;
    final why = reason.trim().isEmpty ? null : reason.trim();
    await _run(
      () => ban
          ? widget.client.ban(
              roomId: roomId,
              userId: widget.userId,
              reason: why,
            )
          : widget.client.removeMember(
              roomId: roomId,
              userId: widget.userId,
              reason: why,
            ),
    );
  }

  /// Asks before a step that affects someone. Returns the typed reason ('' if
  /// none), or null when cancelled.
  Future<String?> _confirm({
    required String title,
    required String body,
    required String action,
    bool askReason = false,
  }) {
    final reason = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(body),
            if (askReason) ...[
              const SizedBox(height: 12),
              TextField(
                controller: reason,
                decoration: const InputDecoration(
                  labelText: 'Reason (optional)',
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(ctx, reason.text),
            child: Text(action),
          ),
        ],
      ),
    ).whenComplete(reason.dispose);
  }

  @override
  Widget build(BuildContext context) {
    final p = _profile;
    return Scaffold(
      appBar: AppBar(
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: _error != null
          ? Center(
              child: Text(
                'Could not load this profile.\n${friendlyError(_error!)}',
                textAlign: TextAlign.center,
              ),
            )
          : p == null
          ? const Center(child: CircularProgressIndicator())
          : _content(context, p),
    );
  }

  Widget _content(BuildContext context, UserProfile p) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final role = roleLabel(p.role);
    final danger = TextStyle(color: scheme.error);
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const SizedBox(height: 8),
        Center(
          child: InitialsAvatar(
            name: _name,
            seed: p.userId,
            size: 112,
            image: p.avatarUrl,
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  _name,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (p.verified) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: 'Verified',
                  child: Icon(
                    Icons.verified_user,
                    size: 22,
                    color: scheme.primary,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 4),
        Center(
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              Clipboard.setData(ClipboardData(text: p.userId));
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('Matrix ID copied')));
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Text(
                p.userId,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
        if (role != null) ...[
          const SizedBox(height: 10),
          Center(
            child: Chip(
              label: Text(role),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
        const SizedBox(height: 20),
        if (!p.isMe && widget.onOpenRoom != null)
          Center(
            child: FilledButton.icon(
              onPressed: _busy || p.ignored ? null : _message,
              icon: const Icon(Icons.chat_bubble_outline),
              label: const Text('Message'),
            ),
          ),
        const SizedBox(height: 12),
        if (p.identityChanged)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Card(
              color: scheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.gpp_maybe_outlined,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '$_name’s identity has changed since you verified them. '
                        'That happens when they reset their encryption, or if someone '
                        'else is posing as them. Verify them again to be sure.',
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (!p.isMe) ...[
          const Divider(),
          if (p.canVerify && (!p.verified || p.identityChanged))
            ListTile(
              leading: const Icon(Icons.verified_user_outlined),
              title: Text(p.identityChanged ? 'Verify again' : 'Verify'),
              subtitle: const Text(
                'Compare emoji with them, in person or on a call',
              ),
              onTap: _busy ? null : () => _verify(p),
            ),
          ListTile(
            leading: Icon(p.ignored ? Icons.visibility : Icons.block),
            title: Text(p.ignored ? 'Stop ignoring' : 'Ignore'),
            subtitle: p.ignored
                ? const Text('Their messages are hidden everywhere')
                : null,
            onTap: _busy ? null : () => _toggleIgnore(p),
          ),
          if (p.canRemove)
            ListTile(
              leading: Icon(Icons.person_remove_outlined, color: scheme.error),
              title: Text('Remove from chat', style: danger),
              onTap: _busy ? null : () => _remove(ban: false),
            ),
          if (p.canBan)
            ListTile(
              leading: Icon(Icons.gavel, color: scheme.error),
              title: Text('Ban from chat', style: danger),
              onTap: _busy ? null : () => _remove(ban: true),
            ),
        ],
      ],
    );
  }
}
