import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../platform/native.dart';
import '../protocol/endpoint_info.dart';
import '../protocol/frame_io.dart';
import '../protocol/qr_code.dart';
import '../protocol/session.dart';
import 'settings.dart';
import 'transfer.dart';

class NearbyDevice {
  NearbyDevice({
    required this.serviceName,
    required this.endpointId,
    required this.name,
    required this.type,
    required this.host,
    required this.port,
    required this.addresses,
    this.viaQrCode = false,
  });

  final String serviceName;
  final String endpointId;
  final String name;
  final DeviceType type;
  final String host;
  final int port;
  final List<String> addresses;
  final bool viaQrCode;
}

class SelectedFile {
  SelectedFile(this.path, this.name, this.size, this.mimeType);
  final String path;
  final String name;
  final int size;
  final String mimeType;
}

class QuickDropController extends ChangeNotifier {
  QuickDropController(this.settings);

  final Settings settings;
  final Native _native = Native.instance;

  ServerSocket? _server;
  final String _endpointId = randomEndpointId();
  final List<Transfer> transfers = [];
  final Map<String, NearbyDevice> _devices = {};
  final List<StreamSubscription<Object?>> _subs = [];
  int _discoveryUsers = 0;
  QrCodeSession? _qr;
  int _nextId = 0;
  String? publishError;

  /// Called when an incoming transfer needs a decision and the window is in
  /// front, so the UI can present its sheet.
  void Function(Transfer t)? onIncomingRequest;

  /// Files chosen for sending while the Send sheet is open. A phone that
  /// scans the sheet's QR code gets them automatically.
  List<SelectedFile>? pendingSend;

  List<NearbyDevice> get devices =>
      _devices.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  QrCodeSession? get qrCode => _qr;

  bool get visible => settings.visible;

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.anyIPv6, 0, v6Only: false);
    _server!.listen(_onIncomingSocket);
    _subs.add(_native.serviceFound.listen(_onServiceFound));
    _subs.add(_native.serviceLost.listen((name) {
      if (_devices.remove(name) != null) notifyListeners();
    }));
    _subs.add(_native.notificationAction.listen(_onNotificationAction));
    settings.addListener(_onSettingsChanged);
    await _applyVisibility();
    // Like AirDrop, keep an up-to-date list of nearby devices while running.
    beginDiscovery();
  }

  /// Opens a send: remembers the files and makes a fresh QR code for them.
  void startSend(List<SelectedFile> files) {
    pendingSend = files;
    _qr = QrCodeSession.generate();
    notifyListeners();
  }

  void cancelSend() {
    if (pendingSend == null) return;
    pendingSend = null;
    notifyListeners();
  }

  /// Sends the pending files to a nearby device. Returns false if it's gone.
  bool sendPendingTo(String deviceId) {
    final files = pendingSend;
    final device = _devices[deviceId];
    if (files == null || device == null) return false;
    pendingSend = null;
    send(files, device);
    return true;
  }

  NearbyDevice? deviceById(String id) => _devices[id];

  String _lastPublishedName = '';
  bool _lastPublishedVisible = false;

  void _onSettingsChanged() {
    if (settings.deviceName != _lastPublishedName || settings.visible != _lastPublishedVisible) {
      _applyVisibility();
    }
  }

  Future<void> _applyVisibility() async {
    _lastPublishedName = settings.deviceName;
    _lastPublishedVisible = settings.visible;
    if (settings.visible && _server != null) {
      final info = EndpointInfo(deviceType: DeviceType.laptop, name: settings.deviceName);
      await _native.publish(
        name: serviceInstanceName(_endpointId),
        port: _server!.port,
        txt: {'n': base64UrlNoPad(info.encode())},
      );
    } else {
      await _native.unpublish();
    }
    _updateStatusItem();
    notifyListeners();
  }

  void setVisible(bool v) => settings.visible = v;

  Timer? _statusTimer;
  DateTime _lastStatus = DateTime(0);

  /// Updates the menu bar item, at most a few times per second.
  void _updateStatusItem() {
    final since = DateTime.now().difference(_lastStatus);
    if (since < const Duration(milliseconds: 250)) {
      _statusTimer ??= Timer(const Duration(milliseconds: 250) - since, () {
        _statusTimer = null;
        _updateStatusItem();
      });
      return;
    }
    _lastStatus = DateTime.now();
    final active = transfers.where((t) => t.state == TransferState.transferring).toList();
    double? progress;
    if (active.isNotEmpty) {
      final total = active.fold<int>(0, (a, t) => a + t.totalBytes);
      final done = active.fold<int>(0, (a, t) => a + t.doneBytes);
      progress = total > 0 ? done / total : 0;
    } else if (transfers.any((t) => t.isActive && t.state != TransferState.waitingForYou)) {
      progress = 0;
    }
    _native.updateStatusItem(
      visible: settings.visible,
      progress: progress,
      transfers: [
        for (final t in transfers.take(5))
          {
            'title': _menuTitle(t),
            'detail': _menuDetail(t),
            'incoming': t.direction == TransferDirection.incoming,
            'paths': t.savedFiles,
            'progress': t.state == TransferState.transferring ? t.progress : null,
          },
      ],
    );
  }

  String _menuTitle(Transfer t) {
    final names = [...t.files.map((f) => f.name), ...t.textTitles];
    if (names.isEmpty) return t.peerName;
    return names.length == 1 ? names.first : '${names.first} and ${names.length - 1} more';
  }

  String _menuDetail(Transfer t) {
    final peer = t.direction == TransferDirection.incoming ? 'From ${t.peerName}' : 'To ${t.peerName}';
    return switch (t.state) {
      TransferState.transferring =>
        '$peer · ${t.progress == null ? '' : '${(t.progress! * 100).round()}%'}',
      TransferState.completed => t.direction == TransferDirection.incoming ? '$peer · Received' : '$peer · Sent',
      TransferState.waitingForYou => '$peer · Waiting for you',
      TransferState.connecting || TransferState.waitingForPeer => '$peer · Waiting…',
      _ => '$peer · ${t.message ?? 'Didn’t finish'}',
    };
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _server?.close();
    _native.unpublish();
    settings.removeListener(_onSettingsChanged);
    super.dispose();
  }

  Transfer _addTransfer(TransferDirection dir, String peer) {
    final t = Transfer(id: 'qd-${DateTime.now().millisecondsSinceEpoch}-${_nextId++}', direction: dir, peerName: peer);
    t.addListener(() {
      _updateStatusItem();
      notifyListeners();
    });
    transfers.insert(0, t);
    notifyListeners();
    return t;
  }

  void clearFinished() {
    transfers.removeWhere((t) => !t.isActive);
    _updateStatusItem();
    notifyListeners();
  }

  void remove(Transfer t) {
    if (t.isActive) return;
    transfers.remove(t);
    _updateStatusItem();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Receiving
  // ---------------------------------------------------------------------------

  Future<void> _onIncomingSocket(Socket socket) async {
    if (!settings.visible) {
      socket.destroy();
      return;
    }
    final t = _addTransfer(TransferDirection.incoming, 'Android device');
    final session = InboundSession(
      FrameConnection(socket),
      destinationDirectory: () => settings.destinationFolder,
      onConnected: (name, type) => t.update((t) {
        t.peerName = name;
        t.peerType = type;
      }),
      onRequest: (req) => t.update((t) {
        t.files = req.files;
        t.textTitles = req.textTitles;
        t.pin = req.pin;
        t.totalBytes = req.totalBytes;
      }),
      askUser: (req) => _ask(t, req),
      onProgress: (done, total) => t.update((t) {
        t.state = TransferState.transferring;
        t.doneBytes = done;
        t.totalBytes = total;
      }),
    );
    t.cancelHandler = session.cancel;
    final result = await session.run();
    _native.removeNotification(t.id);
    // A connection that never got as far as an introduction (for example the
    // phone probing us) is not worth showing.
    if (t.pin == null && result.outcome != TransferOutcome.completed) {
      transfers.remove(t);
      notifyListeners();
      return;
    }
    t.finish(result);
    if (result.outcome == TransferOutcome.completed && !await _native.isAppActive()) {
      _native.showNotification(
        id: '${t.id}-done',
        title: 'Received from ${t.peerName}',
        body: _summary(t.files.map((f) => f.name).toList(), t.textTitles),
      );
    }
  }

  Future<bool> _ask(Transfer t, IncomingRequest req) async {
    if (settings.autoAccept) {
      t.update((t) => t.state = TransferState.transferring);
      return true;
    }
    final decision = t.waitForDecision();
    onIncomingRequest?.call(t);
    if (!await _native.isAppActive()) {
      _native.bounceDock();
      _native.showNotification(
        id: t.id,
        title: '${req.senderName} wants to send you ${_countLabel(req.files.length + req.textTitles.length)}',
        body: _summary(req.files.map((f) => f.name).toList(), req.textTitles),
        askAcceptance: true,
      );
    }
    final accepted = await decision;
    _native.removeNotification(t.id);
    return accepted;
  }

  void _onNotificationAction((String, String) event) {
    final (id, action) = event;
    for (final t in transfers) {
      if (t.id != id) continue;
      if (action == 'accept') t.accept();
      if (action == 'decline') t.decline();
    }
  }

  // ---------------------------------------------------------------------------
  // Discovery and QR codes
  // ---------------------------------------------------------------------------

  void beginDiscovery() {
    _discoveryUsers++;
    if (_discoveryUsers == 1) {
      _qr = QrCodeSession.generate();
      _devices.clear();
      // No notifyListeners here: callers start discovery from initState, and
      // read the new state directly when they build.
      _native.startBrowse();
    }
  }

  void endDiscovery() {
    _discoveryUsers = (_discoveryUsers - 1).clamp(0, 1 << 30);
    if (_discoveryUsers == 0) {
      _native.stopBrowse();
      _devices.clear();
      _qr = null;
    }
  }

  void _onServiceFound(DiscoveredService s) {
    if (_discoveryUsers == 0) return;
    final endpointId = endpointIdFromServiceName(s.name);
    if (endpointId == null || endpointId == _endpointId) return;
    if (s.txtN == null) return;
    EndpointInfo info;
    try {
      info = EndpointInfo.decode(base64UrlDecodeLenient(s.txtN!));
    } catch (_) {
      return;
    }
    final qrName = _qr?.match(info);
    final name = qrName ?? info.name;
    if (name == null) return; // hidden device we can't identify
    final device = NearbyDevice(
      serviceName: s.name,
      endpointId: endpointId,
      name: name,
      type: info.deviceType,
      host: s.host,
      port: s.port,
      addresses: s.addresses,
      viaQrCode: qrName != null,
    );
    final isNew = !_devices.containsKey(s.name) || (!_devices[s.name]!.viaQrCode && device.viaQrCode);
    _devices[s.name] = device;
    notifyListeners();
    if (device.viaQrCode && isNew && pendingSend != null) sendPendingTo(s.name);
  }

  // ---------------------------------------------------------------------------
  // Sending
  // ---------------------------------------------------------------------------

  /// Turns dropped or chosen paths into sendable files. Folders and unreadable
  /// items are returned separately so the UI can explain.
  Future<(List<SelectedFile>, List<String>)> resolveFiles(List<String> paths) async {
    final ok = <SelectedFile>[];
    final skipped = <String>[];
    for (final path in paths) {
      final type = await FileSystemEntity.type(path);
      if (type != FileSystemEntityType.file) {
        skipped.add(p.basename(path));
        continue;
      }
      try {
        final size = await File(path).length();
        ok.add(SelectedFile(path, p.basename(path), size, lookupMimeType(path) ?? 'application/octet-stream'));
      } catch (_) {
        skipped.add(p.basename(path));
      }
    }
    return (ok, skipped);
  }

  Transfer send(List<SelectedFile> files, NearbyDevice device) {
    final t = _addTransfer(TransferDirection.outgoing, device.name);
    t.update((t) {
      t.peerType = device.type;
      t.files = files.map((f) => AttachmentInfo(name: f.name, size: f.size, mimeType: f.mimeType)).toList();
      t.totalBytes = files.fold(0, (a, f) => a + f.size);
    });
    final qr = device.viaQrCode ? _qr : null;
    () async {
      Socket? socket;
      var canceled = false;
      t.cancelHandler = () {
        canceled = true;
        socket?.destroy();
        t.finish(SessionResult(TransferOutcome.canceledByUser));
      };
      final candidates = [...device.addresses.where((a) => !a.contains(':')), device.host,
          ...device.addresses.where((a) => a.contains(':'))];
      Object? lastError;
      for (final host in candidates) {
        if (canceled) return;
        try {
          socket = await Socket.connect(host, device.port, timeout: const Duration(seconds: 5));
          break;
        } catch (e) {
          lastError = e;
        }
      }
      if (canceled) {
        socket?.destroy();
        return;
      }
      if (socket == null) {
        t.fail(describeError(lastError ?? 'Connection refused'));
        return;
      }
      final info = EndpointInfo(deviceType: DeviceType.laptop, name: settings.deviceName);
      final session = OutboundSession(
        FrameConnection(socket),
        localInfo: info,
        localEndpointId: _endpointId,
        files: files
            .map((f) => OutgoingFile(path: f.path, name: f.name, size: f.size, mimeType: f.mimeType))
            .toList(),
        qr: qr,
        onPin: (pin) => t.update((t) => t.pin = pin),
        onAwaitingAcceptance: () => t.update((t) => t.state = TransferState.waitingForPeer),
        onProgress: (done, total) => t.update((t) {
          t.state = TransferState.transferring;
          t.doneBytes = done;
          t.totalBytes = total;
        }),
      );
      t.cancelHandler = session.cancel;
      final result = await session.run();
      t.finish(result);
    }();
    return t;
  }
}

String _countLabel(int n) => n == 1 ? '1 item' : '$n items';

String _summary(List<String> files, List<String> texts) {
  final all = [...files, ...texts];
  if (all.isEmpty) return '';
  if (all.length == 1) return all.first;
  if (all.length == 2) return '${all[0]} and ${all[1]}';
  return '${all[0]} and ${all.length - 1} more';
}

String formatBytes(int bytes) {
  if (bytes < 1000) return '$bytes bytes';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes / 1000;
  var i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return '${v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1)} ${units[i]}';
}
