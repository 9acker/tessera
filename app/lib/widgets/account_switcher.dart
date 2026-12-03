import 'package:material_ui/material_ui.dart';

import '../state/accounts.dart';
import '../state/session.dart';
import 'avatar.dart';

/// The active account's picture in the chat list's corner: opens the list of
/// accounts. A dot tells about news on the other accounts.
class AccountButton extends StatelessWidget {
  const AccountButton({super.key, required this.accounts});

  final Accounts accounts;

  @override
  Widget build(BuildContext context) {
    final active = accounts.active;
    final others = [
      for (final s in accounts.all)
        if (s != active) s.news,
    ];
    return IconButton(
      key: const ValueKey('accounts'),
      tooltip: 'Accounts',
      onPressed: () =>
          showAccounts(context, accounts, onPick: accounts.activate),
      icon: ListenableBuilder(
        listenable: Listenable.merge([active.profile, ...others]),
        builder: (context, _) => Badge(
          isLabelVisible: others.any((n) => n.value > 0),
          smallSize: 10,
          child: _Avatar(session: active, size: 32),
        ),
      ),
    );
  }
}

/// The active account's picture, to pick one of the accounts (no adding):
/// e.g. which one sends something shared.
class AccountPickerButton extends StatelessWidget {
  const AccountPickerButton({
    super.key,
    required this.accounts,
    required this.onPick,
  });

  final Accounts accounts;
  final void Function(SessionController) onPick;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('pick-account'),
    tooltip: 'Send from another account',
    onPressed: () =>
        showAccounts(context, accounts, onPick: onPick, canAdd: false),
    icon: _Avatar(session: accounts.active, size: 32),
  );
}

/// Lists the accounts: tap one for [onPick], or add another ([canAdd]).
Future<void> showAccounts(
  BuildContext context,
  Accounts accounts, {
  required void Function(SessionController) onPick,
  bool canAdd = true,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (ctx) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final s in accounts.all)
          _AccountTile(
            session: s,
            active: s == accounts.active,
            onTap: () {
              Navigator.of(ctx).pop();
              onPick(s);
            },
          ),
        if (canAdd)
          ListTile(
            key: const ValueKey('add-account'),
            leading: const SizedBox(
              width: 40,
              child: Icon(Icons.person_add_alt_1_outlined),
            ),
            title: const Text('Add account'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            onTap: () {
              Navigator.of(ctx).pop();
              accounts.add();
            },
          ),
        const SizedBox(height: 8),
      ],
    ),
  ),
);

class _AccountTile extends StatelessWidget {
  const _AccountTile({
    required this.session,
    required this.active,
    required this.onTap,
  });

  final SessionController session;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final userId = session.client?.userId() ?? '';
    return ListenableBuilder(
      listenable: Listenable.merge([session.profile, session.news]),
      builder: (context, _) {
        final name = session.profile.value?.displayName;
        final news = session.news.value;
        return ListTile(
          selected: active,
          leading: _Avatar(session: session, size: 40),
          title: Text(
            name == null || name.isEmpty ? userId : name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: name == null || name.isEmpty
              ? null
              : Text(userId, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: active
              ? Icon(Icons.check, color: scheme.primary)
              : news > 0
              ? Badge(
                  label: Text(news > 99 ? '99+' : '$news'),
                  backgroundColor: scheme.primary,
                  textColor: scheme.onPrimary,
                )
              : null,
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          onTap: onTap,
        );
      },
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.session, required this.size});

  final SessionController session;
  final double size;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: session.profile,
    builder: (context, me, _) {
      final userId = session.client?.userId() ?? '';
      final name = me?.displayName;
      return InitialsAvatar(
        name: name == null || name.isEmpty ? userId : name,
        seed: userId,
        size: size,
        image: me?.avatarUrl,
      );
    },
  );
}
