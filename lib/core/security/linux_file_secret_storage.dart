import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Keeps application secrets in an owner-only file on Linux.
///
/// The plugin's libsecret backend blocks the GTK thread until the keyring is
/// unlocked. After an automatic login that leaves a black window behind a
/// password prompt, and desktops without a Secret Service cannot start at all.
/// The keyring would add little: it is open to every process of the user, and
/// the core needs a plaintext runtime configuration next to this file anyway.
class LinuxFileSecretStorage extends FlutterSecureStoragePlatform {
  LinuxFileSecretStorage({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  static const fileName = 'secrets.json';

  final Future<Directory> Function() _directory;
  Future<void> _tail = Future<void>.value();

  static void register() => FlutterSecureStoragePlatform.instance = LinuxFileSecretStorage();

  Future<File> _file() async => File(p.join((await _directory()).path, fileName));

  /// Every write replaces the whole file, so operations must not interleave.
  Future<T> _exclusive<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<Map<String, String>> _load() async {
    final file = await _file();
    if (!await file.exists()) return {};
    return (jsonDecode(await file.readAsString()) as Map<String, dynamic>).cast<String, String>();
  }

  Future<void> _save(Map<String, String> values) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    // Restrict the file while it is still empty.
    await temporary.writeAsString('', flush: true);
    final result = await Process.run('chmod', ['600', temporary.path]);
    if (result.exitCode != 0) {
      await temporary.delete();
      throw FileSystemException('cannot restrict access to the secret storage', temporary.path);
    }
    await temporary.writeAsString(jsonEncode(values), flush: true);
    await temporary.rename(file.path);
  }

  Future<void> _update(void Function(Map<String, String> values) change) => _exclusive(() async {
    final values = await _load();
    change(values);
    await _save(values);
  });

  @override
  Future<String?> read({required String key, required Map<String, String> options}) =>
      _exclusive(() async => (await _load())[key]);

  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) => _exclusive(_load);

  @override
  Future<bool> containsKey({required String key, required Map<String, String> options}) =>
      _exclusive(() async => (await _load()).containsKey(key));

  @override
  Future<void> write({required String key, required String value, required Map<String, String> options}) =>
      _update((values) => values[key] = value);

  @override
  Future<void> delete({required String key, required Map<String, String> options}) =>
      _update((values) => values.remove(key));

  @override
  Future<void> deleteAll({required Map<String, String> options}) => _update((values) => values.clear());
}
