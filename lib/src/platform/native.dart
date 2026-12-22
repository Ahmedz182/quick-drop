import 'dart:async';

import 'package:flutter/services.dart';

class DiscoveredService {
  DiscoveredService({
    required this.name,
    required this.host,
    required this.port,
    required this.addresses,
    required this.txtN,
  });
  final String name;
  final String host;
  final int port;
  final List<String> addresses;
  final String? txtN;
}

/// Bridge to macos/Runner/NativeServices.swift.
class Native {
  Native._() {
    _channel.setMethodCallHandler(_onCall);
  }
  static final Native instance = Native._();

  static const MethodChannel _channel = MethodChannel('quickdrop/native');

  final _serviceFound = StreamController<DiscoveredService>.broadcast();
  final _serviceLost = StreamController<String>.broadcast();
  final _menuAction = StreamController<String>.broadcast();
  final _openFiles = StreamController<List<String>>.broadcast();

  Stream<DiscoveredService> get serviceFound => _serviceFound.stream;
  Stream<String> get serviceLost => _serviceLost.stream;
  Stream<String> get menuAction => _menuAction.stream;
  Stream<List<String>> get openFiles => _openFiles.stream;

  Future<dynamic> _onCall(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? const {};
    switch (call.method) {
      case 'serviceFound':
        _serviceFound.add(DiscoveredService(
          name: args['name'] as String,
          host: args['host'] as String,
          port: args['port'] as int,
          addresses: (args['addresses'] as List?)?.cast<String>() ?? const [],
          txtN: args['n'] as String?,
        ));
      case 'serviceLost':
        _serviceLost.add(args['name'] as String);
      case 'menuAction':
        _menuAction.add(args['action'] as String);
      case 'openFiles':
        _openFiles.add((args['paths'] as List).cast<String>());
    }
    return null;
  }

  Future<T?> _invoke<T>(String method, [Map<String, dynamic>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> ready() => _invoke('ready');
  Future<String> computerName() async => await _invoke<String>('computerName') ?? 'Mac';
  Future<String?> downloadsDirectory() => _invoke<String>('downloadsDirectory');

  Future<void> publish({required String name, required int port, required Map<String, String> txt}) =>
      _invoke('publish', {'name': name, 'port': port, 'txt': txt});
  Future<void> unpublish() => _invoke('unpublish');
  Future<void> startBrowse() => _invoke('startBrowse');
  Future<void> stopBrowse() => _invoke('stopBrowse');

  Future<void> updateStatusItem(
          {required bool visible,
          bool pending = false,
          double? progress,
          List<Map<String, Object?>> transfers = const []}) =>
      _invoke('updateStatusItem',
          {'visible': visible, 'pending': pending, 'progress': progress, 'transfers': transfers});


  Future<bool> isAppActive() async => await _invoke<bool>('isAppActive') ?? true;
  Future<void> showWindow() => _invoke('showWindow');
  Future<void> closeWindow() => _invoke('closeWindow');
  Future<void> bounceDock() => _invoke('bounceDock');
  Future<void> revealInFinder(List<String> paths) => _invoke('revealInFinder', {'paths': paths});
  Future<void> openPath(String path) => _invoke('openPath', {'path': path});
  Future<void> openURL(String url) => _invoke('openURL', {'url': url});

  Future<String?> chooseFolder() => _invoke<String>('chooseFolder');
  Future<String?> savedFolder() => _invoke<String>('savedFolder');
  Future<void> clearSavedFolder() => _invoke('clearSavedFolder');

  Future<bool> launchAtLogin() async => await _invoke<bool>('launchAtLogin') ?? false;
  Future<bool> setLaunchAtLogin(bool enabled) async =>
      await _invoke<bool>('setLaunchAtLogin', {'enabled': enabled}) ?? false;
}
