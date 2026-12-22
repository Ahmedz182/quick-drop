import 'dart:async';

import 'package:flutter/foundation.dart';

import '../protocol/endpoint_info.dart';
import '../protocol/session.dart';

enum TransferDirection { incoming, outgoing }

enum TransferState {
  connecting,
  waitingForYou,
  waitingForPeer,
  transferring,
  completed,
  declined,
  canceled,
  failed,
}

class Transfer extends ChangeNotifier {
  Transfer({
    required this.id,
    required this.direction,
    required this.peerName,
    this.peerType = DeviceType.phone,
    List<AttachmentInfo>? files,
  }) : files = files ?? [];

  final String id;
  final TransferDirection direction;
  String peerName;
  DeviceType peerType;
  List<AttachmentInfo> files;
  List<String> textTitles = [];
  String? pin;
  TransferState state = TransferState.connecting;
  int doneBytes = 0;
  int totalBytes = 0;
  String? message;
  List<String> savedFiles = [];
  List<ReceivedText> texts = [];
  final DateTime started = DateTime.now();

  Completer<bool>? _decision;
  void Function()? _cancel;

  bool get isActive => switch (state) {
        TransferState.connecting ||
        TransferState.waitingForYou ||
        TransferState.waitingForPeer ||
        TransferState.transferring =>
          true,
        _ => false,
      };

  double? get progress => totalBytes > 0 ? doneBytes / totalBytes : null;

  int get itemCount => files.length + textTitles.length;

  // -- used by the controller --------------------------------------------------

  void update(void Function(Transfer t) change) {
    change(this);
    notifyListeners();
  }

  Future<bool> waitForDecision() {
    _decision = Completer<bool>();
    update((t) => t.state = TransferState.waitingForYou);
    return _decision!.future;
  }

  set cancelHandler(void Function() f) => _cancel = f;

  void finish(SessionResult result) {
    final (s, msg) = switch (result.outcome) {
      TransferOutcome.completed => (TransferState.completed, null),
      TransferOutcome.declinedByUser => (TransferState.declined, 'You declined'),
      TransferOutcome.rejectedByPeer => (TransferState.declined, 'Declined on $peerName'),
      TransferOutcome.canceledByUser => (TransferState.canceled, 'Canceled'),
      TransferOutcome.canceledByPeer => (TransferState.canceled, 'Canceled on $peerName'),
      TransferOutcome.notEnoughSpace => (TransferState.failed, 'Not enough space on $peerName'),
      TransferOutcome.unsupported => (TransferState.failed, 'This kind of item isn’t supported'),
      TransferOutcome.timedOut => (TransferState.failed, 'No response from $peerName'),
      TransferOutcome.failed => (TransferState.failed, describeError(result.error)),
    };
    if (_decision != null && !_decision!.isCompleted) _decision!.complete(false);
    update((t) {
      t.state = s;
      t.message = msg;
      t.savedFiles = result.savedFiles;
      t.texts = result.texts;
      if (s == TransferState.completed) t.doneBytes = t.totalBytes;
    });
  }

  void fail(String msg) {
    if (_decision != null && !_decision!.isCompleted) _decision!.complete(false);
    update((t) {
      t.state = TransferState.failed;
      t.message = msg;
    });
  }

  // -- user actions ------------------------------------------------------------

  void accept() {
    if (_decision != null && !_decision!.isCompleted) {
      _decision!.complete(true);
      update((t) => t.state = TransferState.transferring);
    }
  }

  void decline() {
    if (_decision != null && !_decision!.isCompleted) _decision!.complete(false);
  }

  void cancel() {
    if (state == TransferState.waitingForYou) {
      decline();
      return;
    }
    _cancel?.call();
  }
}

String describeError(Object? e) {
  final s = e?.toString() ?? '';
  if (s.contains('Connection refused') || s.contains('No route to host')) {
    return 'Couldn’t reach the device. Make sure it’s on the same Wi-Fi network.';
  }
  if (s.contains('Connection reset') || s.contains('Broken pipe') || s.contains('Connection closed')) {
    return 'The connection was lost';
  }
  if (s.contains('Timed out') || s.contains('TimeoutException')) {
    return 'The other device stopped responding';
  }
  if (s.contains('No space') || s.contains('errno = 28')) {
    return 'Your Mac doesn’t have enough free space';
  }
  if (s.contains('Operation not permitted') || s.contains('Permission denied')) {
    return 'Quick Drop can’t write to the destination folder. Choose another in Settings.';
  }
  return 'Something went wrong';
}
