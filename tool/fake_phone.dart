// Developer tool: behaves like an Android phone sending files to Quick Drop over
// Quick Share, so the Mac app can be exercised without a phone.
//
//   dart run tool/fake_phone.dart <host> <port> <file>... [--cancel-after=<seconds>]
import 'dart:async';
import 'dart:io';

import 'package:quick_drop/src/protocol/endpoint_info.dart';
import 'package:quick_drop/src/protocol/frame_io.dart';
import 'package:quick_drop/src/protocol/session.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final cancelArg = args.where((a) => a.startsWith('--cancel-after=')).firstOrNull;
  final positional = args.where((a) => !a.startsWith('--')).toList();
  if (positional.length < 3) {
    stderr.writeln('usage: fake_phone <host> <port> <file>... [--cancel-after=<seconds>]');
    exit(64);
  }
  final files = [
    for (final path in positional.skip(2))
      OutgoingFile(path: path, name: p.basename(path), size: File(path).lengthSync(), mimeType: 'application/octet-stream'),
  ];
  final socket = await Socket.connect(positional[0], int.parse(positional[1]));
  late final OutboundSession session;
  session = OutboundSession(
    FrameConnection(socket),
    localInfo: EndpointInfo(deviceType: DeviceType.phone, name: 'Fake Phone'),
    localEndpointId: randomEndpointId(),
    files: files,
    onPin: (pin) => print('PIN $pin'),
    onAwaitingAcceptance: () {
      print('WAITING_FOR_ACCEPT');
      if (cancelArg != null) {
        Timer(Duration(seconds: int.parse(cancelArg.split('=').last)), () {
          print('CANCELING');
          session.cancel();
        });
      }
    },
    onProgress: (d, t) => stdout.write('\rPROGRESS $d/$t'),
  );
  final result = await session.run();
  print('\nRESULT ${result.outcome} ${result.error ?? ''}');
  exit(0);
}
