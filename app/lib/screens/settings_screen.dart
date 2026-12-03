import 'package:material_ui/material_ui.dart';

import '../src/rust/api/account.dart';
import '../src/rust/api/members.dart';
import '../state/call.dart' show CallPlatform;
import '../state/files.dart';
import '../state/session.dart';
import '../widgets/about.dart';
import '../widgets/accent_picker.dart';
import '../widgets/avatar.dart';
import '../widgets/text_dialog.dart';
import '../widgets/time_format.dart';
import 'chat_list_screen.dart' show openSecurity;
import 'new_chat_screen.dart' show friendlyError, showError;
import 'security_screens.dart' show VerificationScreen;

/// Profile, sessions, this device's security and notifications, sign out.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.session});
  final SessionController session;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  UserProfile? _me;
  bool _busy = false;

  SessionController get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final c = _session.client;
    if (c == null) return;
    try {
      final me = await c.userProfile(userId: c.userId());
      _session.profile.value = me;
      if (mounted) setState(() => _me = me);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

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

  Future<void> _rename() async {
    final c = _session.client!;
    final name = await askText(
      context,
      title: 'Your name',
      label: 'Display name',
      initial: _me?.displayName ?? '',
    );
    if (name == null) return;
    await _run(() => c.setDisplayName(name: name));
  }

  Future<void> _changePicture() async {
    final c = _session.client!;
    final hasPicture = _me?.avatarUrl != null;
    final choice = hasPicture
        ? await showModalBottomSheet<String>(
            context: context,
            builder: (ctx) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.photo_outlined),
                    title: const Text('Choose a new picture'),
                    onTap: () => Navigator.pop(ctx, 'pick'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: const Text('Remove picture'),
                    onTap: () => Navigator.pop(ctx, 'remove'),
                  ),
                ],
              ),
            ),
          )
        : 'pick';
    if (choice == 'remove') return _run(c.removeAvatar);
    if (choice != 'pick') return;
    final path = await FilePlatform.pickImage();
    if (path != null) await _run(() => c.setAvatar(path: path));
  }

  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Messages on this device are removed. You can read them again after '
          'signing in, if you confirm the new session or have your recovery key.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    await _session.logout();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final client = _session.client;
    final settings = _session.settings;
    final me = _me;
    final name = me?.displayName ?? client?.userId() ?? '';
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          const SizedBox(height: 8),
          Center(
            child: Stack(
              children: [
                InitialsAvatar(
                  name: name,
                  seed: client?.userId() ?? '',
                  size: 104,
                  image: me?.avatarUrl,
                ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: IconButton.filledTonal(
                    key: const ValueKey('change-picture'),
                    tooltip: 'Change picture',
                    icon: const Icon(Icons.photo_camera_outlined, size: 20),
                    onPressed: _busy || client == null ? null : _changePicture,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton.icon(
              onPressed: _busy || client == null ? null : _rename,
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(
                name,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          if (client != null)
            Text(
              client.userId(),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 16),
          const _Section('Security'),
          ListTile(
            leading: const Icon(Icons.phonelink_lock_outlined),
            title: const Text('This device'),
            subtitle: ListenableBuilder(
              listenable: Listenable.merge([_session.security]),
              builder: (context, _) {
                final s = _session.security;
                return Text(
                  s == null || s.info == null
                      ? 'Checking…'
                      : s.needsConfirmation
                      ? 'Not confirmed yet'
                      : s.needsRecoveryKey
                      ? 'Needs your recovery key'
                      : 'Confirmed',
                );
              },
            ),
            onTap: () => openSecurity(context, _session),
          ),
          ListTile(
            leading: const Icon(Icons.devices_outlined),
            title: const Text('Sessions'),
            subtitle: const Text('Where you’re signed in'),
            onTap: client == null
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SessionsScreen(session: _session),
                    ),
                  ),
          ),
          const _Section('Appearance'),
          AppearanceSettings(appearance: _session.appearance),
          const _Section('Notifications'),
          if (settings != null)
            ListenableBuilder(
              listenable: settings,
              builder: (context, _) => SwitchListTile(
                secondary: const Icon(Icons.notifications_outlined),
                title: const Text('Notifications on this device'),
                subtitle: const Text('Which chats notify is set in each chat'),
                value: settings.notifications,
                onChanged: (on) => settings.notifications = on,
              ),
            ),
          if (_session.push != null) _PushTile(session: _session),
          const _LockScreenCallsTile(),
          const Divider(height: 24),
          ListTile(
            leading: Icon(Icons.logout, color: scheme.error),
            title: Text('Sign out', style: TextStyle(color: scheme.error)),
            onTap: _signOut,
          ),
          const AboutTile(),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Android 14+: calls ring over the lock screen only once the user allows
/// full-screen notifications. Shown while that's missing.
class _LockScreenCallsTile extends StatefulWidget {
  const _LockScreenCallsTile();

  @override
  State<_LockScreenCallsTile> createState() => _LockScreenCallsTileState();
}

class _LockScreenCallsTileState extends State<_LockScreenCallsTile> {
  bool _allowed = true;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Checked again on return from the system setting.
    _lifecycle = AppLifecycleListener(onResume: _check);
    _check();
  }

  Future<void> _check() async {
    final allowed = await CallPlatform.canRingWhenLocked();
    if (mounted && allowed != _allowed) setState(() => _allowed = allowed);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_allowed) return const SizedBox.shrink();
    return ListTile(
      key: const ValueKey('allow-lock-screen-calls'),
      leading: const Icon(Icons.ring_volume_outlined),
      title: const Text('Calls on the lock screen'),
      subtitle: const Text(
        'Off: calls only show as a notification. Tap to allow.',
      ),
      onTap: CallPlatform.allowRingWhenLocked,
    );
  }
}

/// Android: which UnifiedPush app delivers pushes, or a hint to install one.
class _PushTile extends StatefulWidget {
  const _PushTile({required this.session});
  final SessionController session;

  @override
  State<_PushTile> createState() => _PushTileState();
}

class _PushTileState extends State<_PushTile> {
  List<String> _installed = const [];
  String? _current;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final push = widget.session.push!;
    try {
      final installed = await push.installedDistributors();
      final current = await push.currentDistributor();
      if (mounted) {
        setState(() {
          _installed = installed;
          _current = current;
        });
      }
    } catch (e) {
      debugPrint('push: $e');
    }
  }

  /// `io.heckel.ntfy` → `ntfy`; other package names stay as they are.
  static String label(String distributor) =>
      distributor.contains('ntfy') ? 'ntfy' : distributor;

  Future<void> _choose() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Push service'),
        children: [
          for (final d in _installed)
            ListTile(
              leading: Icon(
                d == _current
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(label(d)),
              subtitle: label(d) == d ? null : Text(d),
              onTap: () => Navigator.pop(ctx, d),
            ),
        ],
      ),
    );
    if (picked == null || picked == _current) return;
    try {
      await widget.session.push!.useDistributor(picked);
    } catch (e) {
      if (mounted) showError(context, e);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final none = _installed.isEmpty;
    return ListTile(
      leading: const Icon(Icons.cloud_sync_outlined),
      title: const Text('Push service'),
      subtitle: Text(
        none
            ? 'None installed. Install ntfy (F-Droid or Play Store) to get messages while Tessera is closed.'
            : _current == null
            ? 'Not set up'
            : label(_current!),
      ),
      isThreeLine: none,
      onTap: none || _installed.length < 2 && _current != null ? null : _choose,
    );
  }
}

/// The account's sessions: verify, rename, sign out.
class SessionsScreen extends StatefulWidget {
  const SessionsScreen({super.key, required this.session});
  final SessionController session;

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  List<AccountSession>? _sessions;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await widget.session.client!.sessions();
      if (mounted) setState(() => _sessions = s);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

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

  static String title(AccountSession s) => s.name ?? s.deviceId;

  Future<void> _open(AccountSession s) async {
    final verifiedHere = widget.session.security?.info?.verified ?? false;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(title(s)), subtitle: Text(s.deviceId)),
            if (!s.isCurrent && !s.verified && verifiedHere)
              ListTile(
                leading: const Icon(Icons.verified_user_outlined),
                title: const Text('Verify'),
                subtitle: const Text('Compare emoji with that device'),
                onTap: () => Navigator.pop(ctx, 'verify'),
              ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            if (!s.isCurrent)
              ListTile(
                leading: Icon(
                  Icons.logout,
                  color: Theme.of(ctx).colorScheme.error,
                ),
                title: Text(
                  'Sign out',
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
                onTap: () => Navigator.pop(ctx, 'signout'),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'verify':
        await _verify(s);
      case 'rename':
        final name = await askText(
          context,
          title: 'Rename session',
          label: 'Name',
          initial: s.name ?? '',
        );
        if (name != null && name.trim().isNotEmpty) {
          await _run(
            () => widget.session.client!.renameSession(
              deviceId: s.deviceId,
              name: name,
            ),
          );
        }
      case 'signout':
        await _signOut(s);
    }
  }

  Future<void> _verify(AccountSession s) async {
    try {
      final v = await widget.session.client!.verifySession(
        deviceId: s.deviceId,
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<bool>(
          builder: (_) => VerificationScreen(verification: v),
        ),
      );
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// Asks the server; it usually wants the password, asked for (again) here.
  Future<void> _signOut(AccountSession s) async {
    final client = widget.session.client!;
    String? password;
    String? problem;
    while (true) {
      final SignOutResult result;
      setState(() => _busy = true);
      try {
        result = await client.signOutSession(
          deviceId: s.deviceId,
          password: password,
        );
      } catch (e) {
        if (mounted) showError(context, e);
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      if (!mounted) return;
      switch (result) {
        case SignOutResult.done:
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('${title(s)} is signed out')));
          await _load();
          return;
        case SignOutResult.wrongPassword:
          problem = 'That password isn’t right.';
        case SignOutResult.passwordNeeded:
          problem = null;
      }
      password = await _askPassword(s, problem);
      if (password == null) return;
    }
  }

  Future<String?> _askPassword(AccountSession s, String? problem) async =>
      (await askFields(
        context,
        title: 'Sign out ${title(s)}?',
        action: 'Sign out',
        tonal: true,
        fields: [
          DialogField(
            'Your password',
            key: const ValueKey('password'),
            obscure: true,
            error: problem,
          ),
        ],
      ))?.single;

  @override
  Widget build(BuildContext context) {
    final sessions = _sessions;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sessions'),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: _error != null && sessions == null
          ? Center(
              child: Text(
                'Could not load your sessions.\n${friendlyError(_error!)}',
                textAlign: TextAlign.center,
              ),
            )
          : sessions == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                for (final s in sessions)
                  _SessionTile(s, onTap: _busy ? null : () => _open(s)),
              ],
            ),
    );
  }
}

class _SessionTile extends StatelessWidget {
  const _SessionTile(this.session, {required this.onTap});
  final AccountSession session;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final scheme = Theme.of(context).colorScheme;
    final seen = s.lastSeen == null
        ? null
        : shortStamp(DateTime.fromMillisecondsSinceEpoch(s.lastSeen!));
    final details = [
      if (s.isCurrent) 'This device' else if (seen != null) 'Active $seen',
      if (s.lastSeenIp != null) s.lastSeenIp!,
    ].join(' · ');
    return ListTile(
      leading: Icon(_icon(s.name ?? ''), size: 28),
      title: Text(
        _SessionsScreenState.title(s),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: details.isEmpty ? null : Text(details),
      trailing: s.verified
          ? Tooltip(
              message: 'Verified',
              child: Icon(Icons.verified_user, color: scheme.primary),
            )
          : Tooltip(
              message: 'Not verified',
              child: Icon(Icons.gpp_maybe_outlined, color: scheme.error),
            ),
      onTap: onTap,
    );
  }

  static IconData _icon(String name) {
    final n = name.toLowerCase();
    if (n.contains('android') || n.contains('ios') || n.contains('phone')) {
      return Icons.smartphone_outlined;
    }
    if (n.contains('web') || n.contains('firefox') || n.contains('chrome')) {
      return Icons.language;
    }
    return Icons.devices_outlined;
  }
}
