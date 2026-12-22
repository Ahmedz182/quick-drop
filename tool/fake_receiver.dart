// Developer tool: behaves like an Android phone with Quick Share open, so
// sending from the Mac app can be exercised without a phone. It advertises
// itself on the local network (via `dns-sd`), accepts every transfer and
// saves the files to <folder>.
//
//   dart run tool/fake_receiver.dart <folder> [--name="Test Phone"]
import 'dart:io';

import 'package:quick_drop/src/protocol/endpoint_info.dart';
import 'package:quick_drop/src/protocol/frame_io.dart';
import 'package:quick_drop/src/protocol/session.dart';

Future<void> main(List<String> args) async {
  final positional = args.where((a) => !a.startsWith('--')).toList();
  if (positional.isEmpty) {
    stderr.writeln('usage: fake_receiver <folder> [--name=<name>]');
    exit(64);
  }
  final folder = positional.first;
  Directory(folder).createSync(recursive: true);
  final nameArg = args.where((a) => a.startsWith('--name=')).firstOrNull;
  final name = nameArg?.substring('--name='.length) ?? 'Test Phone';

  final server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
  final instance = serviceInstanceName(randomEndpointId());
  final txt = base64UrlNoPad(EndpointInfo(deviceType: DeviceType.phone, name: name).encode());
  final ad = await Process.start('dns-sd', ['-R', instance, serviceType, 'local.', '${server.port}', 'n=$txt']);
  ProcessSignal.sigint.watch().listen((_) {
    ad.kill();
    exit(0);
  });
  ProcessSignal.sigterm.watch().listen((_) {
    ad.kill();
    exit(0);
  });
  print('ADVERTISING "$name" on port ${server.port}');

  await for (final socket in server) {
    final session = InboundSession(
      FrameConnection(socket),
      destinationDirectory: () => folder,
      askUser: (req) async {
        print('REQUEST from ${req.senderName}: ${req.files.map((f) => f.name).join(', ')} (PIN ${req.pin})');
        return true;
      },
      onProgress: (done, total) => stdout.write('PROGRESS $done/$total\r'),
    );
    final result = await session.run();
    print('\nRESULT ${result.outcome} ${result.savedFiles.join(', ')}');
  }
}
