import 'package:material_ui/material_ui.dart';

import '../state/session.dart';

/// Deliberately minimal: username + password, the server tucked away.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.session, this.onCancel});

  final SessionController session;

  /// Adding another account: a way back to the chats.
  final VoidCallback? onCancel;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  static const _defaultServer = 'matrix.org';

  final _user = TextEditingController();
  final _password = TextEditingController();
  final _server = TextEditingController(text: _defaultServer);
  bool _busy = false;
  bool _showServer = false;
  String? _error;

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    _server.dispose();
    super.dispose();
  }

  /// `@alice:example.org` selects the server automatically.
  String get _effectiveServer {
    final id = _user.text.trim();
    final colon = id.indexOf(':');
    if (id.startsWith('@') && colon > 0) return id.substring(colon + 1);
    return _server.text.trim();
  }

  Future<void> _submit() async {
    if (_busy || _user.text.trim().isEmpty || _password.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.session.login(
        server: _effectiveServer,
        user: _user.text.trim(),
        password: _password.text,
      );
    } catch (e) {
      if (mounted) setState(() => _error = _friendly(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendly(Object e) {
    final msg = e.toString();
    if (msg.contains('M_FORBIDDEN')) return 'Wrong username or password.';
    if (msg.contains('could not reach')) {
      return 'Could not reach $_effectiveServer.';
    }
    if (msg.contains('sliding sync')) {
      return '$_effectiveServer is too old for Tessera (no sliding sync).';
    }
    return msg;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final adding = widget.onCancel != null;
    return Scaffold(
      appBar: adding
          ? AppBar(
              leading: CloseButton(onPressed: _busy ? null : widget.onCancel),
            )
          : null,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      Icons.forum_rounded,
                      size: 64,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      adding ? 'Add an account' : 'Welcome to Tessera',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      adding
                          ? 'Sign in with another Matrix account. All of them '
                                'stay signed in and notify you.'
                          : 'Private, open chat. Sign in with your Matrix account.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 32),
                    TextField(
                      controller: _user,
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Username',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _password,
                      obscureText: true,
                      autofillHints: const [AutofillHints.password],
                      textInputAction: TextInputAction.go,
                      decoration: const InputDecoration(
                        labelText: 'Password',
                        prefixIcon: Icon(Icons.lock_outline),
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () =>
                            setState(() => _showServer = !_showServer),
                        icon: const Icon(Icons.dns_outlined, size: 18),
                        label: Text('Server: $_effectiveServer'),
                      ),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 200),
                      child: _showServer
                          ? Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: TextField(
                                controller: _server,
                                keyboardType: TextInputType.url,
                                decoration: const InputDecoration(
                                  labelText: 'Server',
                                  hintText: 'example.org',
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          _error!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    const SizedBox(height: 8),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox.square(
                              dimension: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                              ),
                            )
                          : const Text('Sign in'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
