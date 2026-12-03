import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/security.dart';
import '../state/security.dart';

/// Shared frame: centred, readable width, scrolls on small screens.
class _Page extends StatelessWidget {
  const _Page({required this.title, required this.children, this.icon});
  final String title;
  final IconData? icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (icon != null)
                    Icon(icon, size: 56, color: theme.colorScheme.primary),
                  const SizedBox(height: 16),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Explainer extends StatelessWidget {
  const _Explainer(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      textAlign: TextAlign.center,
      style: theme.textTheme.bodyLarge?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// "Confirm it's you": the ways to unlock older messages on this session.
class ConfirmIdentityScreen extends StatefulWidget {
  const ConfirmIdentityScreen({
    super.key,
    required this.client,
    required this.security,
  });
  final TesseraClient client;
  final SecurityController security;

  @override
  State<ConfirmIdentityScreen> createState() => _ConfirmIdentityScreenState();
}

class _ConfirmIdentityScreenState extends State<ConfirmIdentityScreen> {
  bool? _otherSessions;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    widget.client.hasOtherSessions().then(
      (v) => mounted ? setState(() => _otherSessions = v) : null,
      onError: (Object _) =>
          mounted ? setState(() => _otherSessions = true) : null,
    );
    widget.security.addListener(_onSecurity);
  }

  @override
  void dispose() {
    widget.security.removeListener(_onSecurity);
    super.dispose();
  }

  /// Confirmed some other way (e.g. accepted on the other device): close.
  void _onSecurity() {
    if (!widget.security.needsConfirmation && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _useOtherSession() async {
    setState(() => _starting = true);
    try {
      final v = await widget.client.verifyWithOtherSession();
      if (!mounted) return;
      final done = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => VerificationScreen(verification: v)),
      );
      if (done == true && mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not start: $e')));
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _useRecoveryKey() async {
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => RecoveryKeyScreen(client: widget.client),
      ),
    );
    if (done == true && mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final recovery = widget.security.info?.recovery;
    final hasKey =
        recovery == RecoveryState.needsKey || recovery == RecoveryState.ready;
    final others = _otherSessions;
    return _Page(
      icon: Icons.verified_user_outlined,
      title: 'Confirm it’s you',
      children: [
        const _Explainer(
          'Your messages are end-to-end encrypted. To read your older messages here, '
          'confirm this device with one of your other devices or your recovery key.',
        ),
        const SizedBox(height: 28),
        if (others == null)
          const Center(child: CircularProgressIndicator())
        else ...[
          if (others)
            _Option(
              icon: Icons.devices_outlined,
              title: 'Use another device',
              subtitle:
                  'Compare emoji with a device where you’re already signed in.',
              busy: _starting,
              onTap: _useOtherSession,
            ),
          if (hasKey)
            _Option(
              icon: Icons.key_outlined,
              title: 'Enter recovery key',
              subtitle:
                  'The key or passphrase you saved when you set up recovery.',
              onTap: _useRecoveryKey,
            ),
          if (!others && !hasKey)
            const _Explainer(
              'There’s no other device or recovery key to confirm with. '
              'New messages will work; older ones can’t be unlocked on this device.',
            ),
        ],
        const SizedBox(height: 12),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Not now'),
        ),
      ],
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.busy = false,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 8,
          ),
          leading: Icon(icon, color: scheme.primary),
          title: Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Text(subtitle),
          trailing: busy
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                )
              : const Icon(Icons.chevron_right),
          onTap: busy ? null : onTap,
        ),
      ),
    );
  }
}

/// Enter the recovery key or passphrase.
class RecoveryKeyScreen extends StatefulWidget {
  const RecoveryKeyScreen({super.key, required this.client});
  final TesseraClient client;

  @override
  State<RecoveryKeyScreen> createState() => _RecoveryKeyScreenState();
}

class _RecoveryKeyScreenState extends State<RecoveryKeyScreen> {
  final _key = TextEditingController();
  bool _busy = false;
  bool _hidden = true;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _key.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.client.recover(key: _key.text);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = _friendly(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Rust words these errors for users; only the first line matters.
  static String _friendly(Object e) {
    final text = e is Exception ? e.toString() : '$e';
    final msg = text
        .replaceFirst(RegExp(r'^AnyhowException\('), '')
        .replaceFirst(RegExp(r'\)$'), '');
    return msg.split('\n').first;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _Page(
      icon: Icons.key_outlined,
      title: 'Enter your recovery key',
      children: [
        const _Explainer(
          'It looks like “EsTc 3yST y93F …”. A recovery passphrase works too.',
        ),
        const SizedBox(height: 24),
        TextField(
          controller: _key,
          autofocus: true,
          obscureText: _hidden,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontFamily: 'monospace', letterSpacing: 0.5),
          decoration: InputDecoration(
            labelText: 'Recovery key or passphrase',
            errorText: _error,
            suffixIcon: IconButton(
              tooltip: _hidden ? 'Show' : 'Hide',
              icon: Icon(
                _hidden
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: () => setState(() => _hidden = !_hidden),
            ),
          ),
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: scheme.onPrimary,
                  ),
                )
              : const Text('Continue'),
        ),
      ],
    );
  }
}

/// The emoji comparison with another session or another person, for both
/// directions.
class VerificationScreen extends StatefulWidget {
  const VerificationScreen({super.key, required this.verification, this.name});
  final SessionVerification verification;

  /// The other person's display name, when known (else their Matrix ID shows).
  final String? name;

  @override
  State<VerificationScreen> createState() => _VerificationScreenState();
}

class _VerificationScreenState extends State<VerificationScreen> {
  late final StreamSubscription<VerificationUpdate> _sub;
  VerificationUpdate? _update;
  bool _busy = false;

  /// The other side hasn't moved on for a while: [_stuckHint] shows.
  bool _slow = false;
  Timer? _slowTimer;

  @override
  void initState() {
    super.initState();
    _restartSlowTimer();
    _sub = widget.verification.watch().listen((u) {
      if (u.stage != _update?.stage) _restartSlowTimer();
      setState(() => _update = u);
    });
  }

  void _restartSlowTimer() {
    _slow = false;
    _slowTimer?.cancel();
    _slowTimer = Timer(_slowAfter, () {
      if (mounted) setState(() => _slow = true);
    });
  }

  static const _slowAfter = Duration(seconds: 40);

  /// Shown while waiting on the other side for longer than [_slowAfter].
  Widget _stuckHint(String other) => _slow
      ? Padding(
          padding: const EdgeInsets.only(top: 24),
          child: _Explainer(
            'Still nothing from $other. Check that the request shows there and that both apps are online. '
            'If the other app keeps loading, close the request on both sides and start again from Tessera.',
          ),
        )
      : const SizedBox.shrink();

  @override
  void dispose() {
    _slowTimer?.cancel();
    _sub.cancel();
    final stage = _update?.stage;
    // Leaving mid-way cancels, so the other device doesn't keep waiting.
    if (stage != VerificationStage.done &&
        stage != VerificationStage.cancelled) {
      widget.verification.cancel().ignore();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final other = widget.verification.otherUserId();
    if (other != null) return _person(context, widget.name ?? other, other);
    final u = _update;
    final v = widget.verification;
    return switch (u?.stage) {
      null || VerificationStage.waiting => _Page(
        icon: Icons.devices_outlined,
        title: 'Check your other device',
        children: [
          const _Explainer(
            'Open Tessera (or another Matrix app) on a device where you’re signed in and accept the request.',
          ),
          const SizedBox(height: 28),
          const Center(child: CircularProgressIndicator()),
          _stuckHint('your other device'),
        ],
      ),
      VerificationStage.incoming => _Page(
        icon: Icons.devices_outlined,
        title: 'Confirm your other device?',
        children: [
          const _Explainer(
            'One of your devices wants to confirm it’s you. Only accept if you just asked for this.',
          ),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: _busy ? null : () => _run(v.accept),
            child: const Text('Accept'),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Decline'),
          ),
        ],
      ),
      VerificationStage.compare => _Page(
        title: 'Do these emoji match?',
        children: [
          const _Explainer(
            'Compare with your other device. They must be the same, in the same order.',
          ),
          const SizedBox(height: 24),
          _EmojiGrid(u!.emojis),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: _busy ? null : () => _run(v.confirm),
            child: const Text('They match'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => _run(v.mismatch),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            child: const Text('They don’t match'),
          ),
        ],
      ),
      VerificationStage.confirmed => _Page(
        icon: Icons.hourglass_top,
        title: 'Almost there',
        children: [
          const _Explainer('Confirm on your other device too.'),
          const SizedBox(height: 28),
          const Center(child: CircularProgressIndicator()),
          _stuckHint('your other device'),
        ],
      ),
      VerificationStage.done => _Page(
        icon: Icons.check_circle_outline,
        title: 'Device confirmed',
        children: [
          const _Explainer(
            'Your older messages will appear here as they’re unlocked.',
          ),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Done'),
          ),
        ],
      ),
      VerificationStage.cancelled => _Page(
        icon: Icons.cancel_outlined,
        title: 'Not confirmed',
        children: [
          _Explainer(u!.reason ?? 'The confirmation was stopped.'),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Close'),
          ),
        ],
      ),
    };
  }

  /// The same steps, worded for verifying someone else.
  Widget _person(BuildContext context, String who, String userId) {
    final u = _update;
    final v = widget.verification;
    return switch (u?.stage) {
      null || VerificationStage.waiting => _Page(
        icon: Icons.people_outline,
        title: 'Waiting for $who',
        children: [
          const _Explainer(
            'Ask them to accept the request in their Matrix app. It works best together, in person or on a call.',
          ),
          const SizedBox(height: 28),
          const Center(child: CircularProgressIndicator()),
          _stuckHint(who),
          const SizedBox(height: 20),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
        ],
      ),
      VerificationStage.incoming => _Page(
        icon: Icons.people_outline,
        title: 'Verify $who?',
        children: [
          _Explainer(
            '$userId wants you both to confirm you’re really talking to each other. Accept if you’re in touch with them right now, in person or on a call.',
          ),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: _busy ? null : () => _run(v.accept),
            child: const Text('Accept'),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Decline'),
          ),
        ],
      ),
      VerificationStage.compare => _Page(
        title: 'Do these emoji match?',
        children: [
          _Explainer(
            'Compare with what $who sees. They must be the same, in the same order.',
          ),
          const SizedBox(height: 24),
          _EmojiGrid(u!.emojis),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: _busy ? null : () => _run(v.confirm),
            child: const Text('They match'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => _run(v.mismatch),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            child: const Text('They don’t match'),
          ),
        ],
      ),
      VerificationStage.confirmed => _Page(
        icon: Icons.hourglass_top,
        title: 'Almost there',
        children: [
          _Explainer('Waiting for $who to confirm too.'),
          const SizedBox(height: 28),
          const Center(child: CircularProgressIndicator()),
          _stuckHint(who),
        ],
      ),
      VerificationStage.done => _Page(
        icon: Icons.verified_user_outlined,
        title: '$who is verified',
        children: [
          const _Explainer(
            'Their profile shows a shield now. If their identity ever changes, Tessera will warn you.',
          ),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Done'),
          ),
        ],
      ),
      VerificationStage.cancelled => _Page(
        icon: Icons.cancel_outlined,
        title: 'Not verified',
        children: [
          _Explainer(u!.reason ?? 'The verification was stopped.'),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Close'),
          ),
        ],
      ),
    };
  }
}

class _EmojiGrid extends StatelessWidget {
  const _EmojiGrid(this.emojis);
  final List<VerificationEmoji> emojis;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 12,
      runSpacing: 16,
      children: [
        for (final e in emojis)
          SizedBox(
            width: 76,
            child: Column(
              children: [
                Text(e.symbol, style: const TextStyle(fontSize: 40)),
                const SizedBox(height: 4),
                Text(
                  e.name,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Creates a recovery key for accounts that have none, and makes sure it's saved.
class SetUpRecoveryScreen extends StatefulWidget {
  const SetUpRecoveryScreen({super.key, required this.client});
  final TesseraClient client;

  @override
  State<SetUpRecoveryScreen> createState() => _SetUpRecoveryScreenState();
}

class _SetUpRecoveryScreenState extends State<SetUpRecoveryScreen> {
  String? _key;
  bool _busy = false;
  bool _saved = false;
  String? _error;

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final key = await widget.client.enableRecovery();
      if (mounted) setState(() => _key = key);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not set up recovery: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final key = _key;
    final scheme = Theme.of(context).colorScheme;
    if (key == null) {
      return _Page(
        icon: Icons.shield_outlined,
        title: 'Never lose your messages',
        children: [
          const _Explainer(
            'A recovery key lets you read your messages on a new device, even if you lose all your others. '
            'Only you have it.',
          ),
          const SizedBox(height: 28),
          if (_error != null) ...[
            Text(_error!, style: TextStyle(color: scheme.error)),
            const SizedBox(height: 12),
          ],
          FilledButton(
            onPressed: _busy ? null : _create,
            child: _busy
                ? SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: scheme.onPrimary,
                    ),
                  )
                : const Text('Create recovery key'),
          ),
        ],
      );
    }
    return _Page(
      icon: Icons.key_outlined,
      title: 'Save your recovery key',
      children: [
        const _Explainer(
          'Keep it somewhere safe, like a password manager. You’ll only see it this once.',
        ),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(14),
          ),
          child: SelectableText(
            key,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 18,
              height: 1.6,
              letterSpacing: 1,
            ),
          ),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: key));
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Recovery key copied')),
            );
          },
          icon: const Icon(Icons.copy_outlined),
          label: const Text('Copy'),
        ),
        CheckboxListTile(
          value: _saved,
          onChanged: (v) => setState(() => _saved = v ?? false),
          title: const Text('I’ve saved my recovery key'),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: _saved ? () => Navigator.of(context).pop(true) : null,
          child: const Text('Done'),
        ),
      ],
    );
  }
}
