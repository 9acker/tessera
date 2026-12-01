import 'dart:async';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/notifications.dart';
import 'settings.dart';

/// Shows and removes system notifications. Tests replace [instance].
abstract class NotificationPlatform {
  static NotificationPlatform instance = SystemNotifications();

  /// [onOpen] gets the room ID of a clicked notification.
  Future<void> init(void Function(String roomId) onOpen);

  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String roomId,
    required bool sound,
  });

  Future<void> cancel(int id);
}

/// Notifications through the OS (D-Bus on Linux, the notification centre on
/// macOS/iOS/Windows, channels on Android).
class SystemNotifications implements NotificationPlatform {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  @override
  Future<void> init(void Function(String roomId) onOpen) async {
    try {
      _ready =
          await _plugin.initialize(
            settings: const InitializationSettings(
              linux: LinuxInitializationSettings(defaultActionName: 'Open'),
              macOS: DarwinInitializationSettings(),
              iOS: DarwinInitializationSettings(),
              android: AndroidInitializationSettings('@mipmap/ic_launcher'),
              windows: WindowsInitializationSettings(
                appName: 'Tessera',
                appUserModelId: 'Tessera.Tessera',
                guid: '6f2b9d4e-2a7c-4c1e-9b8a-3d5e7f1a2c4b',
              ),
            ),
            onDidReceiveNotificationResponse: (r) {
              final room = r.payload;
              if (room != null && room.isNotEmpty) onOpen(room);
            },
          ) ??
          false;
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
    required bool sound,
  }) async {
    if (!_ready) return;
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      payload: roomId,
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
          groupKey: roomId,
          category: AndroidNotificationCategory.message,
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
  }) : _platform = platform ?? NotificationPlatform.instance {
    _start();
  }

  final TesseraClient _client;
  final NotificationPlatform _platform;

  /// Notifications can be switched off for this device.
  final DeviceSettings? settings;
  StreamSubscription<NewNotification>? _sub;
  late final AppLifecycleListener _lifecycle;

  /// A clicked notification's room; the chat list opens it.
  final openRequests = ValueNotifier<String?>(null);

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
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    await _platform.init((room) => openRequests.value = room);
    _sub = _client.watchNotifications().listen(
      _show,
      onError: (Object e) => debugPrint('notifications: $e'),
    );
  }

  /// A stable notification ID per chat, so new messages replace the old ones.
  static int idFor(String roomId) {
    var h = 0;
    for (final c in roomId.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return h;
  }

  /// Event IDs shown already: a message can come both by sync and by push.
  final _seen = <String>{};

  /// A notification that came by push rather than through sync.
  void showPush(NewNotification n) => _show(n);

  void _show(NewNotification n) {
    if (settings?.notifications == false) return;
    if (_focused && n.roomId == _visibleRoom) return;
    // A call ringing while the app is open: its card rings, no second alert.
    if (_focused && n.isCall) return;
    final id = n.eventId;
    if (id != null) {
      if (!_seen.add(id)) return;
      if (_seen.length > 500) _seen.remove(_seen.first);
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
    _platform.show(
      id: idFor(n.roomId),
      title: title,
      body: lines.join('\n'),
      roomId: n.roomId,
      sound: n.isNoisy || n.isMention,
    );
  }

  /// Removes the chat's notification (it was opened or read).
  void clear(String roomId) {
    if (_lines.remove(roomId) != null) _platform.cancel(idFor(roomId));
  }

  void dispose() {
    _sub?.cancel();
    _lifecycle.dispose();
    for (final room in _lines.keys) {
      _platform.cancel(idFor(room));
    }
    _lines.clear();
    openRequests.dispose();
  }
}
