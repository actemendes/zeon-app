import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:zeon/core/model/directories.dart';
import 'package:zeon/utils/custom_loggers.dart';

/// Owns the `zeon-core` process on Linux.
///
/// File capabilities let that process create TUN while this one stays an
/// ordinary desktop application. The core exits when its stdin closes, so it
/// releases TUN, routes and the system proxy even if the application is killed.
class LinuxCoreHost with InfraLogger {
  LinuxCoreHost._(this._process, this.socketPath);

  static const _startTimeout = Duration(seconds: 20);

  /// `sockaddr_un.sun_path` holds 108 bytes including the terminator.
  static const _maxSocketPathBytes = 107;
  static int _sequence = 0;

  final Process _process;
  final String socketPath;
  final Completer<bool> _ready = Completer<bool>();
  bool _running = true;

  bool get isRunning => _running;

  /// Whether the process may create TUN. False when the binary was copied
  /// without its file capabilities, for example out of the package.
  late final bool canCreateTun;

  InternetAddress get address => InternetAddress(socketPath, type: InternetAddressType.unix);

  static String get defaultExecutable => p.join(File(Platform.resolvedExecutable).parent.path, 'lib', 'zeon-core');

  static Future<LinuxCoreHost> start(
    Directories directories, {
    required bool debug,
    required void Function(LinuxCoreHost host, int exitCode) onExit,
    String? executable,
  }) async {
    final socketPath = await _allocateSocketPath(directories);
    final process = await Process.start(executable ?? defaultExecutable, [
      '--base',
      directories.baseDir.absolute.path,
      '--working',
      directories.workingDir.absolute.path,
      '--temp',
      directories.tempDir.absolute.path,
      '--socket',
      socketPath,
      if (debug) '--debug',
    ]);
    final host = LinuxCoreHost._(process, socketPath);
    host._listen(onExit);
    try {
      host.canCreateTun = await host._ready.future.timeout(_startTimeout);
    } catch (_) {
      process.kill();
      rethrow;
    }
    return host;
  }

  void _listen(void Function(LinuxCoreHost host, int exitCode) onExit) {
    const decoder = Utf8Decoder(allowMalformed: true);
    _process.stdout.transform(decoder).transform(const LineSplitter()).listen(_handleOutput, onError: (_) {});
    _process.stderr
        .transform(decoder)
        .transform(const LineSplitter())
        .listen((line) => loggy.debug('zeon-core: $line'), onError: (_) {});
    // A write into a dead core's stdin is reported on `done`, not thrown.
    unawaited(_process.stdin.done.then((_) {}, onError: (_) {}));
    unawaited(
      _process.exitCode.then((code) {
        _running = false;
        if (!_ready.isCompleted) {
          _ready.completeError(StateError('zeon-core exited with code $code before it was ready'));
          return;
        }
        onExit(this, code);
      }),
    );
  }

  void _handleOutput(String line) {
    // Only the handshake is protocol. Later lines are ordinary core output.
    if (_ready.isCompleted) return;
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (message is! Map<String, dynamic>) return;
    switch (message['event']) {
      case 'ready':
        _ready.complete(message['tun'] == true);
      case 'error':
        _ready.completeError(StateError('zeon-core: ${message['message']}'));
    }
  }

  static Future<String> _allocateSocketPath(Directories directories) async {
    final name = 'zeon-core-$pid-${_sequence++}.sock';
    // XDG_RUNTIME_DIR is private to the user and cleared at logout.
    final runtime = Platform.environment['XDG_RUNTIME_DIR'] ?? '';
    for (final directory in [if (runtime.isNotEmpty) runtime, directories.tempDir.absolute.path]) {
      final path = p.join(directory, name);
      if (utf8.encode(path).length > _maxSocketPathBytes || !Directory(directory).existsSync()) continue;
      final stale = File(path);
      if (FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound) await stale.delete();
      return path;
    }
    throw StateError('no directory is suitable for the core management socket');
  }
}
