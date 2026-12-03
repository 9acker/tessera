import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/notifications.dart';
import 'settings.dart';

/// An incoming call's notification, or what the user did with it.
@immutable
class CallNotice {
  const CallNotice({
    required this.roomId,
    required this.eventId,
    required this.roomName,
    required this.senderId,
    required this.senderName,
    required this.video,
    required this.expiresAt,
    this.action = CallNoticeAction.open,
    this.account,
  });

  /// The called account's user ID (`null` from before there were several).
  final String? account;

  final String roomId;

  /// The ring (`m.rtc.notification`), what a decline refers to.
  final String eventId;
  final String roomName;
  final String senderId;
  final String senderName;
  final bool video;

  /// Stops ringing then (ms since the epoch).
  final int expiresAt;
  final CallNoticeAction action;

  CallNotice withAction(CallNoticeAction a) => CallNotice(
    roomId: roomId,
    eventId: eventId,
    roomName: roomName,
    senderId: senderId,
    senderName: senderName,
    video: video,
    expiresAt: expiresAt,
    action: a,
    account: account,
  );

  static const _prefix = 'call|';

  /// As a notification payload (the Android side only looks at the prefix).
  String toPayload() =>
      _prefix +
      jsonEncode({
        'room': roomId,
        'event': eventId,
        'roomName': roomName,
        'sender': senderId,
        'senderName': senderName,
        'video': video,
        'expires': expiresAt,
        'account': ?account,
      });

  static CallNotice? fromPayload(String? payload, String? actionId) {
    if (payload == null || !payload.startsWith(_prefix)) return null;
    try {
      final m = jsonDecode(payload.substring(_prefix.length)) as Map;
      return CallNotice(
        roomId: m['room'] as String,
        eventId: m['event'] as String,
        roomName: m['roomName'] as String,
        senderId: m['sender'] as String,
        senderName: m['senderName'] as String,
        video: m['video'] as bool,
        expiresAt: m['expires'] as int,
        action: switch (actionId) {
          'answer' => CallNoticeAction.answer,
          'decline' => CallNoticeAction.decline,
          _ => CallNoticeAction.open,
        },
        account: m['account'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

enum CallNoticeAction { open, answer, decline }

/// Shows and removes system notifications. Tests replace [instance].
abstract class NotificationPlatform {
  static NotificationPlatform instance = SystemNotifications();

  /// [onOpen] gets the account and room of a clicked notification (account
  /// `null`: shown before there were several), [onCall] what the user did
  /// with a call's (also when that started the app).
  Future<void> init(
    void Function(String? account, String roomId) onOpen, {
    void Function(CallNotice call)? onCall,
  });

  /// An incoming call: rings (on Android with the ringtone until answered,
  /// over the lock screen) with Answer and Decline.
  Future<void> showCall({required int id, required CallNotice call});

  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String roomId,
    required String account,
    required bool sound,
  });

  Future<void> cancel(int id);
}

/// A message notification's payload: `room|<account>|<room ID>`. Before
/// there were several accounts it was just the room ID.
String roomPayload(String account, String roomId) => 'room|$account|$roomId';

({String? account, String roomId})? parseRoomPayload(String? payload) {
  if (payload == null || payload.isEmpty) return null;
  if (payload.startsWith('room|')) {
    final parts = payload.split('|');
    if (parts.length != 3) return null;
    return (account: parts[1], roomId: parts[2]);
  }
  if (payload.startsWith('!')) return (account: null, roomId: payload);
  return null;
}

/// Notifications through the OS (D-Bus on Linux, the notification centre on
/// macOS/iOS/Windows, channels on Android).
class SystemNotifications implements NotificationPlatform {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  @override
  Future<void> init(
    void Function(String? account, String roomId) onOpen, {
    void Function(CallNotice call)? onCall,
  }) async {
    void respond(NotificationResponse r) {
      final call = CallNotice.fromPayload(r.payload, r.actionId);
      if (call != null) {
        onCall?.call(call);
        return;
      }
      if (parseRoomPayload(r.payload) case final room?) {
        onOpen(room.account, room.roomId);
      }
    }

    try {
      _ready =
          await _plugin.initialize(
            settings: const InitializationSettings(
              linux: LinuxInitializationSettings(defaultActionName: 'Open'),
              macOS: DarwinInitializationSettings(),
              iOS: DarwinInitializationSettings(),
              android: AndroidInitializationSettings(
                '@drawable/ic_stat_tessera',
              ),
              windows: WindowsInitializationSettings(
                appName: 'Tessera',
                appUserModelId: 'Tessera.Tessera',
                guid: '6f2b9d4e-2a7c-4c1e-9b8a-3d5e7f1a2c4b',
              ),
            ),
            onDidReceiveNotificationResponse: respond,
          ) ??
          false;
      // Started by tapping a notification (or by a call's full-screen intent).
      // Not on Linux and Windows: their plugins don't implement it.
      if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        final launch = await _plugin.getNotificationAppLaunchDetails();
        final response = launch?.notificationResponse;
        if (launch?.didNotificationLaunchApp == true && response != null) {
          respond(response);
        }
      }
      if (Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.requestNotificationsPermission();
      }
    } catch (e) {
      debugPrint('notifications unavailable: $e');
    }
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String roomId,
    required String account,
    required bool sound,
  }) async {
    if (!_ready) return;
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      payload: roomPayload(account, roomId),
      notificationDetails: NotificationDetails(
        linux: LinuxNotificationDetails(
          category: LinuxNotificationCategory.imReceived,
          suppressSound: !sound,
          defaultActionName: 'Open',
        ),
        macOS: DarwinNotificationDetails(
          presentSound: sound,
          threadIdentifier: roomId,
        ),
        iOS: DarwinNotificationDetails(
          presentSound: sound,
          threadIdentifier: roomId,
        ),
        android: AndroidNotificationDetails(
          'messages',
          'Messages',
          importance: Importance.high,
          priority: Priority.high,
          playSound: sound,
          groupKey: '$account|$roomId',
          category: AndroidNotificationCategory.message,
        ),
      ),
    );
  }

  @override
  Future<void> showCall({required int id, required CallNotice call}) async {
    if (!_ready) return;
    final what = call.video ? 'Video call' : 'Voice call';
    final body = call.roomName.isEmpty || call.roomName == call.senderName
        ? what
        : '$what · ${call.roomName}';
    final left = call.expiresAt - DateTime.now().millisecondsSinceEpoch;
    if (left <= 0) return;
    await _plugin.show(
      id: id,
      title: call.senderName,
      body: body,
      payload: call.toPayload(),
      notificationDetails: NotificationDetails(
        linux: const LinuxNotificationDetails(
          category: LinuxNotificationCategory.imReceived,
          urgency: LinuxNotificationUrgency.critical,
          defaultActionName: 'Open',
        ),
        macOS: DarwinNotificationDetails(threadIdentifier: call.roomId),
        iOS: DarwinNotificationDetails(threadIdentifier: call.roomId),
        android: AndroidNotificationDetails(
          'incoming_calls',
          'Incoming calls',
          channelDescription: 'Rings with your ringtone when someone calls',
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.call,
          // Over the lock screen, waking it; the app then shows its own
          // ringing page (never the chats) before it appears there.
          fullScreenIntent: true,
          ongoing: true,
          autoCancel: false,
          timeoutAfter: left,
          sound: const UriAndroidNotificationSound(
            'content://settings/system/ringtone',
          ),
          audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
          enableVibration: true,
          vibrationPattern: Int64List.fromList([0, 1000, 1000]),
          // FLAG_INSISTENT: the sound repeats until answered or cancelled.
          additionalFlags: Int32List.fromList([4]),
          actions: const [
            AndroidNotificationAction(
              'decline',
              'Decline',
              showsUserInterface: true,
              cancelNotification: true,
            ),
            AndroidNotificationAction(
              'answer',
              'Answer',
              showsUserInterface: true,
              cancelNotification: true,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Future<void> cancel(int id) async {
    if (_ready) await _plugin.cancel(id: id);
  }
}

/// Turns the account's new notifications into system notifications: one per
/// chat, with its latest messages, none for the chat being looked at.
class NotificationController {
  NotificationController(
    this._client, {
    NotificationPlatform? platform,
    this.settings,
    this.headless = false,
  }) : _platform = platform ?? NotificationPlatform.instance {
    _account = _client.userId();
    _started = _start();
  }

  /// Own user ID: notifications carry it, so a click reaches its account.
  late final String _account;

  /// The running controllers by account, for clicks on notifications.
  static final _live = <String, NotificationController>{};

  /// The platform [_live] belongs to, and its `init` (once per process).
  static NotificationPlatform? _platformInUse;
  static Future<void>? _platformReady;

  /// Clicks for an account not running yet (it is still being restored).
  static final _waiting =
      <String?, List<void Function(NotificationController)>>{};

  /// Event IDs shown already, by any account: a message can come both by
  /// sync and by push, and a chat shared by two own accounts notifies once.
  static final _seen = <String>{};

  static void _route(
    String? account,
    void Function(NotificationController) deliver,
  ) {
    final target = account == null ? _live.values.firstOrNull : _live[account];
    if (target != null) {
      deliver(target);
    } else {
      _waiting.putIfAbsent(account, () => []).add(deliver);
    }
  }

  /// Showing waits for this: a push that started the app comes at once.
  late final Future<void> _started;

  /// Running for a push without UI: nothing is on screen.
  final bool headless;

  final TesseraClient _client;
  final NotificationPlatform _platform;

  /// Notifications can be switched off for this device.
  final DeviceSettings? settings;
  StreamSubscription<NewNotification>? _sub;
  StreamSubscription<String>? _readsSub;
  late final AppLifecycleListener _lifecycle;

  /// A clicked notification's room; the chat list opens it.
  final openRequests = ValueNotifier<String?>(null);

  /// What the user did with a call's notification; incoming calls handle it.
  final callRequests = ValueNotifier<CallNotice?>(null);

  /// Lines shown per chat (newest last), until the chat is opened.
  final _lines = <String, List<String>>{};
  static const maxLines = 4;

  bool _focused = true;
  String? _visibleRoom;

  /// The chat on screen right now, if any. Its notifications are removed, and
  /// it gets none while the window has focus.
  set visibleRoom(String? roomId) {
    if (roomId == _visibleRoom) return;
    _visibleRoom = roomId;
    if (roomId != null && _focused) clear(roomId);
  }

  Future<void> _start() async {
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _focused = state == AppLifecycleState.resumed;
        final room = _visibleRoom;
        if (_focused && room != null) clear(room);
      },
    );
    _focused =
        !headless &&
        (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed);
    if (_platformInUse != _platform) {
      // Tests swap the platform; nothing from the previous one carries over.
      _platformInUse = _platform;
      _live.clear();
      _waiting.clear();
      _seen.clear();
      _platformReady = _platform.init(
        (account, room) => _route(account, (c) => c.openRequests.value = room),
        onCall: (call) =>
            _route(call.account, (c) => c.callRequests.value = call),
      );
    }
    _live[_account] = this;
    await _platformReady;
    for (final key in [_account, null]) {
      for (final deliver in _waiting.remove(key) ?? const []) {
        deliver(this);
      }
    }
    _sub = _client.watchNotifications().listen(
      _show,
      onError: (Object e) => debugPrint('notifications: $e'),
    );
    // Read on another device (or answered): the notification goes.
    _readsSub = _client.watchReads().listen(
      clear,
      onError: (Object e) => debugPrint('notifications: $e'),
    );
  }

  /// A stable notification ID per account and chat, so new messages replace
  /// the old ones.
  static int idFor(String account, String roomId) {
    var h = 0;
    for (final c in '$account|$roomId'.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return h;
  }

  /// The call notification's ID per chat (apart from its messages').
  static int callIdFor(String account, String roomId) =>
      idFor(account, 'call:$roomId');

  /// A notification that came by push rather than through sync.
  Future<void> showPush(NewNotification n) => _show(n);

  Future<void> _show(NewNotification n) async {
    try {
      await _showNow(n);
    } catch (e) {
      debugPrint('notifications: showing failed: $e');
    }
  }

  Future<void> _showNow(NewNotification n) async {
    await _started;
    if (settings?.notifications == false) return;
    if (_focused && n.roomId == _visibleRoom) return;
    // Written by another of the user's own accounts.
    if (_live.containsKey(n.senderId)) return;
    final id = n.eventId;
    if (id != null) {
      if (!_seen.add(id)) return;
      if (_seen.length > 500) _seen.remove(_seen.first);
    }
    if (n.isCall) {
      // While the app is open its card rings; no second alert.
      if (_focused || id == null) return;
      await _platform.showCall(
        id: callIdFor(_account, n.roomId),
        call: CallNotice(
          account: _account,
          roomId: n.roomId,
          eventId: id,
          roomName: n.roomName,
          senderId: n.senderId,
          senderName: n.senderName,
          video: n.callVideo,
          expiresAt: n.callExpiresAt.toInt(),
        ),
      );
      return;
    }
    final String title;
    final String line;
    if (n.isInvite) {
      title = n.isDirect ? n.senderName : n.roomName;
      line = n.isDirect
          ? 'wants to chat with you'
          : '${n.senderName} ${n.body}';
    } else if (n.isDirect) {
      title = n.senderName;
      line = n.body;
    } else {
      title = n.roomName;
      line = '${n.senderName}: ${n.body}';
    }
    final lines = _lines.putIfAbsent(n.roomId, () => [])..add(line);
    if (lines.length > maxLines) lines.removeAt(0);
    await _platform.show(
      id: idFor(_account, n.roomId),
      title: title,
      body: lines.join('\n'),
      roomId: n.roomId,
      account: _account,
      sound: n.isNoisy || n.isMention,
    );
  }

  /// Removes the chat's call notification (the ring is over, or rings in the
  /// app now).
  void clearCall(String roomId) =>
      _platform.cancel(callIdFor(_account, roomId));

  /// Removes the chat's notification (it was opened or read). Also one this
  /// controller didn't show itself (a push while the app was closed).
  void clear(String roomId) {
    _lines.remove(roomId);
    _platform.cancel(idFor(_account, roomId));
  }

  void dispose() {
    _sub?.cancel();
    _readsSub?.cancel();
    _lifecycle.dispose();
    if (_live[_account] == this) _live.remove(_account);
    for (final room in _lines.keys) {
      _platform.cancel(idFor(_account, room));
    }
    _lines.clear();
    openRequests.dispose();
    callRequests.dispose();
  }
}
