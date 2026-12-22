import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/native.dart';

class Settings extends ChangeNotifier {
  Settings._(this._prefs, this._computerName, this._downloads, this._customFolder, this._launchAtLogin);

  static Future<Settings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final native = Native.instance;
    final name = await native.computerName();
    final downloads = await native.downloadsDirectory() ??
        p.join(const String.fromEnvironment('HOME', defaultValue: '/tmp'), 'Downloads');
    final custom = await native.savedFolder();
    final login = await native.launchAtLogin();
    return Settings._(prefs, name, downloads, custom, login);
  }

  final SharedPreferences _prefs;
  final String _computerName;
  final String _downloads;
  String? _customFolder;
  bool _launchAtLogin;

  String get deviceName {
    final saved = _prefs.getString('deviceName')?.trim();
    return (saved == null || saved.isEmpty) ? _computerName : saved;
  }

  set deviceName(String value) {
    final v = value.trim();
    if (v.isEmpty || v == _computerName) {
      _prefs.remove('deviceName');
    } else {
      _prefs.setString('deviceName', v);
    }
    notifyListeners();
  }

  bool get visible => _prefs.getBool('visible') ?? true;
  set visible(bool v) {
    _prefs.setBool('visible', v);
    notifyListeners();
  }

  bool get autoAccept => _prefs.getBool('autoAccept') ?? false;
  set autoAccept(bool v) {
    _prefs.setBool('autoAccept', v);
    notifyListeners();
  }

  String get downloadsFolder => _downloads;
  String get destinationFolder => _customFolder ?? _downloads;
  bool get usesCustomFolder => _customFolder != null;
  String get destinationName => usesCustomFolder ? p.basename(_customFolder!) : 'Downloads';

  Future<void> chooseDestinationFolder() async {
    final path = await Native.instance.chooseFolder();
    if (path != null) {
      _customFolder = path;
      notifyListeners();
    }
  }

  Future<void> useDownloadsFolder() async {
    await Native.instance.clearSavedFolder();
    _customFolder = null;
    notifyListeners();
  }

  bool get launchAtLogin => _launchAtLogin;
  Future<void> setLaunchAtLogin(bool enabled) async {
    _launchAtLogin = await Native.instance.setLaunchAtLogin(enabled);
    notifyListeners();
  }

  bool get hasSeenWelcome => _prefs.getBool('seenWelcome') ?? false;
  set hasSeenWelcome(bool v) {
    _prefs.setBool('seenWelcome', v);
    notifyListeners();
  }
}
