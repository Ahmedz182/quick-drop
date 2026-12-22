import 'dart:async';

import 'package:flutter/services.dart';

import '../platform/native.dart';
import '../protocol/endpoint_info.dart';
import '../protocol/session.dart';
import 'controller.dart';
import 'transfer.dart';

/// Connects the controller to the native SwiftUI interface
/// (macos/Runner/QuickDropUI.swift) over the "quickdrop/ui" channel.
///
/// Dart → native: `state`, a full snapshot, sent whenever something changes
/// (at most every 100 ms).
/// Native → Dart: user actions, listed in [_onCall].
class UiBridge {
  UiBridge(this.controller);

  final QuickDropController controller;
  static const MethodChannel _channel = MethodChannel('quickdrop/ui');
  final List<StreamSubscription<Object?>> _subs = [];
  Timer? _timer;
  DateTime _last = DateTime(0);

  void start() {
    _channel.setMethodCallHandler(_onCall);
    controller.addListener(_schedule);
    controller.settings.addListener(_schedule);
    _subs.add(Native.instance.openFiles.listen((paths) => _prepareSend(paths)));
    _subs.add(Native.instance.menuAction.listen((action) {
      if (action == 'toggleVisibility') controller.setVisible(!controller.visible);
    }));
    _push();
    Native.instance.ready();
  }

  void _schedule() {
    final since = DateTime.now().difference(_last);
    if (since >= const Duration(milliseconds: 100)) {
      _push();
    } else {
      _timer ??= Timer(const Duration(milliseconds: 100) - since, () {
        _timer = null;
        _push();
      });
    }
  }

  void _push() {
    _last = DateTime.now();
    _channel.invokeMethod('state', _snapshot()).catchError((_) => null);
  }

  Map<String, Object?> _snapshot() {
    final c = controller;
    final s = c.settings;
    final pending = c.pendingSend;
    return {
      'name': s.deviceName,
      'visible': s.visible,
      'autoAccept': s.autoAccept,
      'launchAtLogin': s.launchAtLogin,
      'folderName': s.destinationName,
      'usesCustomFolder': s.usesCustomFolder,
      'devices': [
        for (final d in c.devices)
          {'id': d.serviceName, 'name': d.name, 'type': _deviceType(d.type)},
      ],
      'transfers': [for (final t in c.transfers) _transfer(t)],
      'send': pending == null
          ? null
          : {
              'count': pending.length,
              'title': pending.length == 1 ? pending.first.name : '${pending.length} Items',
              'detail': [
                if (pending.length > 1) _names(pending.map((f) => f.name).toList()),
                formatBytes(pending.fold(0, (a, f) => a + f.size)),
              ].join(' · '),
              'paths': [for (final f in pending) f.path],
              'qr': c.qrCode?.url,
            },
    };
  }

  Map<String, Object?> _transfer(Transfer t) {
    final incoming = t.direction == TransferDirection.incoming;
    final names = [...t.files.map((f) => f.name), ...t.textTitles.map((x) => x.isEmpty ? 'Text' : x)];
    final title = names.isEmpty ? t.peerName : (names.length == 1 ? names.first : '${names.first} and ${names.length - 1} more');
    final peer = incoming ? 'From ${t.peerName}' : 'To ${t.peerName}';
    final size = t.totalBytes > 0 ? ' · ${formatBytes(t.totalBytes)}' : '';
    final subtitle = switch (t.state) {
      TransferState.connecting => 'Connecting to ${t.peerName}…',
      TransferState.waitingForYou => '$peer · Waiting for you',
      TransferState.waitingForPeer => 'Waiting for ${t.peerName} to accept…',
      TransferState.transferring => '$peer · ${formatBytes(t.doneBytes)} of ${formatBytes(t.totalBytes)}',
      TransferState.completed => '$peer$size',
      _ => t.message ?? 'Didn’t finish',
    };
    return {
      'id': t.id,
      'incoming': incoming,
      'state': t.state.name,
      'active': t.isActive,
      'title': title,
      'subtitle': subtitle,
      'peer': t.peerName,
      'peerType': _deviceType(t.peerType),
      'pin': t.pin,
      'progress': t.state == TransferState.transferring ? t.progress : null,
      'mime': t.files.length == 1 ? t.files.first.mimeType : (t.files.isEmpty ? 'text/plain' : 'multiple'),
      'count': t.itemCount,
      'size': t.totalBytes > 0 ? formatBytes(t.totalBytes) : '',
      'names': names.take(4).toList(),
      'paths': t.savedFiles,
      'texts': [
        for (final x in t.texts)
          {
            'text': x.text,
            'isUrl': x.kind == TextKind.url || x.text.trim().startsWith('http://') || x.text.trim().startsWith('https://'),
          },
      ],
    };
  }

  static String _deviceType(DeviceType t) => switch (t) {
        DeviceType.phone => 'phone',
        DeviceType.tablet => 'tablet',
        DeviceType.laptop => 'laptop',
        _ => 'unknown',
      };

  static String _names(List<String> n) => n.length <= 2 ? n.join(', ') : '${n[0]}, ${n[1]} and ${n.length - 2} more';

  Transfer? _find(Object? id) {
    for (final t in controller.transfers) {
      if (t.id == id) return t;
    }
    return null;
  }

  Future<Map<String, Object?>> _prepareSend(List<String> paths) async {
    final (files, skipped) = await controller.resolveFiles(paths);
    if (files.isNotEmpty) controller.startSend(files);
    return {'count': files.length, 'skipped': skipped};
  }

  Future<Object?> _onCall(MethodCall call) async {
    final a = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    final c = controller;
    final s = c.settings;
    switch (call.method) {
      case 'refresh':
        _push();
      case 'setVisible':
        c.setVisible(a['value'] == true);
      case 'setName':
        s.deviceName = a['value'] as String? ?? '';
      case 'setAutoAccept':
        s.autoAccept = a['value'] == true;
      case 'setLaunchAtLogin':
        await s.setLaunchAtLogin(a['value'] == true);
      case 'chooseFolder':
        await s.chooseDestinationFolder();
      case 'useDownloads':
        await s.useDownloadsFolder();
      case 'prepareSend':
        return _prepareSend((a['paths'] as List).cast<String>());
      case 'cancelSend':
        c.cancelSend();
      case 'sendPending':
        return c.sendPendingTo(a['device'] as String);
      case 'sendFiles':
        final device = c.deviceById(a['device'] as String);
        if (device == null) return false;
        final (files, _) = await c.resolveFiles((a['paths'] as List).cast<String>());
        if (files.isEmpty) return false;
        c.send(files, device);
        return true;
      case 'accept':
        _find(a['id'])?.accept();
      case 'decline':
        _find(a['id'])?.decline();
      case 'cancel':
        _find(a['id'])?.cancel();
      case 'remove':
        final t = _find(a['id']);
        if (t != null) c.remove(t);
      case 'clearFinished':
        c.clearFinished();
      default:
        throw MissingPluginException(call.method);
    }
    return null;
  }
}
