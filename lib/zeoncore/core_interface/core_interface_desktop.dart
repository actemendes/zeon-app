import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:grpc/grpc.dart';
import 'package:loggy/loggy.dart';
import 'package:path/path.dart' as p;
import 'package:zeon/core/model/directories.dart';
import 'package:zeon/gen/zeon_core_generated_bindings.dart';
import 'package:zeon/singbox/model/core_status.dart';
import 'package:zeon/utils/custom_loggers.dart';
import 'package:zeon/zeoncore/core_interface/core_interface.dart';
import 'package:zeon/zeoncore/core_interface/linux_core_host.dart';
import 'package:zeon/zeoncore/generated/v2/hcommon/common.pb.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore_service.pbgrpc.dart';
import 'package:zeon/zeoncore/generated/v2/hello/hello.pb.dart';
import 'package:zeon/zeoncore/generated/v2/hello/hello_service.pbgrpc.dart';

final _logger = Loggy('ZeonCoreFFI');
typedef StopFunc = Pointer<Utf8> Function();
typedef StopFuncDart = Pointer<Utf8> Function();

class CoreInterfaceDesktop extends CoreInterface with InfraLogger {
  CoreInterfaceDesktop({
    CoreClient? commandClient,
    ClientChannel Function()? lifecycleChannelFactory,
    bool? useHostProcess,
    String? hostExecutable,
  }) : _commandClient = commandClient,
       _lifecycleChannelFactory = lifecycleChannelFactory,
       _useHostProcess = useHostProcess ?? Platform.isLinux,
       _hostExecutable = hostExecutable;

  /// Linux runs the core in a separate process with file capabilities; other
  /// desktops load it into this process.
  final bool _useHostProcess;
  final String? _hostExecutable;
  LinuxCoreHost? _host;
  final StreamController<int> _unexpectedExits = StreamController<int>.broadcast();

  CoreClient? _commandClient;
  final ClientChannel Function()? _lifecycleChannelFactory;

  @override
  CoreClient get foregroundCommandClient => _commandClient ?? fgClient;

  @override
  CoreClient get backgroundCommandClient => _commandClient ?? bgClient;

  static const managementHost = "127.0.0.1";
  static const _startupValidationGuard = bool.fromEnvironment("zeon_windows_startup_validation");
  static final ZeonCoreNativeLibrary _box = _gen();

  static ZeonCoreNativeLibrary _gen() {
    String fullPath = "";
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      fullPath = "hiddify-core";
    }
    if (Platform.isWindows) {
      if (Platform.environment.containsKey('FLUTTER_TEST')) {
        fullPath = p.join(fullPath, "hiddify-core.dll");
      } else {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        final candidate = p.join(exeDir, "hiddify-core.dll");
        fullPath = File(candidate).existsSync() ? candidate : p.join(fullPath, "hiddify-core.dll");
      }
    } else if (Platform.isMacOS) {
      fullPath = p.join(fullPath, "hiddify-core.dylib");
    } else {
      fullPath = p.join(fullPath, "hiddify-core.so");
    }

    _logger.debug('zeon-core native libs path: "$fullPath"');
    final lib = DynamicLibrary.open(fullPath);
    // final stopFunc = lib.lookup<NativeFunction<StopFunc>>('stop').asFunction<StopFunc>();
    // final errPtr2 = stopFunc();
    // final err = errPtr2.cast<Utf8>().toDartString();

    return ZeonCoreNativeLibrary(lib);
  }

  Future<bool> isMusl() async {
    try {
      final result = await Process.run('ldd', ['--version']);
      return result.stdout.toString().toLowerCase().contains('musl');
    } catch (_) {
      return false;
    }
  }

  ({Object host, int port})? _endpoint;
  Future<String>? _setupOperation;
  int _sessionGeneration = 0;
  int? _confirmedStoppedGeneration;
  static String generateRandomPassword(int length) {
    const characters = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final random = Random();
    return List.generate(length, (_) => characters[random.nextInt(characters.length)]).join();
  }

  static final String secret = generateRandomPassword(100);

  @override
  Future<String> setup(Directories directories, bool debug, int mode) async {
    final existing = _setupOperation;
    if (existing != null) return existing;
    final operation = _setupOnce(directories, debug, mode);
    _setupOperation = operation;
    try {
      return await operation;
    } catch (_) {
      _setupOperation = null;
      rethrow;
    }
  }

  Future<String> _setupOnce(Directories directories, bool debug, int mode) async {
    if (_useHostProcess) {
      final host = await LinuxCoreHost.start(
        directories,
        debug: debug,
        executable: _hostExecutable,
        onExit: _handleHostExit,
      );
      _host = host;
      _endpoint = (host: host.address, port: 0);
      return _connectManagementClients();
    }

    // A fixed desktop port can attach ZEON to an unrelated Hiddify-derived
    // process. Allocate a process-owned loopback endpoint instead.
    final port = await _allocateLoopbackPort();
    _endpoint = (host: managementHost, port: port);

    final err = using((arena) {
      final errPtr = _box.setup(
        directories.baseDir.path.toNativeUtf8(allocator: arena).cast(),
        directories.workingDir.path.toNativeUtf8(allocator: arena).cast(),
        directories.tempDir.path.toNativeUtf8(allocator: arena).cast(),
        SetupMode.GRPC_NORMAL_INSECURE.value,
        "$managementHost:$port".toNativeUtf8(allocator: arena).cast(),
        secret.toNativeUtf8(allocator: arena).cast(),
        0,
        debug ? 1 : 0,
      );
      try {
        return errPtr.cast<Utf8>().toDartString();
      } finally {
        _box.freeString(errPtr);
      }
    });
    if (err.isNotEmpty) {
      _endpoint = null;
      return err;
    }
    return _connectManagementClients();
  }

  ClientChannel _openChannel() {
    final endpoint = _endpoint!;
    return ClientChannel(
      endpoint.host,
      port: endpoint.port,
      options: ChannelOptions(
        // The default authority is derived from the host, and a socket path is
        // not a valid HTTP/2 authority.
        credentials: endpoint.host is InternetAddress
            ? const ChannelCredentials.insecure(authority: 'localhost')
            : const ChannelCredentials.insecure(),
      ),
    );
  }

  Future<String> _connectManagementClients() async {
    final helloChannel = _openChannel();
    final HelloResponse res;
    try {
      res = await _sayHelloWhenReady(HelloClient(helloChannel));
    } finally {
      unawaited(helloChannel.shutdown().catchError((_) {}));
    }
    loggy.info("desktop core management endpoint ready: ${res.message.isNotEmpty}");

    bgClient = fgClient = CoreClient(_openChannel());

    // A stalled telemetry connection must not hold Start/Stop or terminal
    // confirmation behind its streams. This endpoint still belongs to the
    // same native process; only its HTTP/2 transport is independent.
    _commandClient = CoreClient(_openChannel());

    return "";
  }

  void _handleHostExit(LinuxCoreHost host, int exitCode) {
    if (!identical(host, _host)) return;
    loggy.error("zeon-core exited with code $exitCode");
    // The next setup starts a new process instead of reusing dead channels.
    _endpoint = null;
    _setupOperation = null;
    _confirmedStoppedGeneration = _sessionGeneration;
    _unexpectedExits.add(exitCode);
  }

  bool get _hostExited => _host != null && !_host!.isRunning;

  @override
  bool get canCreateTun => _host?.canCreateTun ?? true;

  @override
  Stream<int> watchUnexpectedCoreExits() => _unexpectedExits.stream;

  Future<int> _allocateLoopbackPort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      return socket.port;
    } finally {
      await socket.close();
    }
  }

  Future<HelloResponse> _sayHelloWhenReady(HelloClient client) async {
    Object? lastError;
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        return await client.sayHello(
          HelloRequest(name: "zeon-management-readiness"),
          options: CallOptions(timeout: const Duration(milliseconds: 500)),
        );
      } catch (error) {
        lastError = error;
        await Future<void>.delayed(Duration(milliseconds: 50 + attempt * 25));
      }
    }
    throw StateError("desktop core management endpoint failed: ${lastError.runtimeType}");
  }

  @override
  Future<BackgroundSetupResult> setupBackground(String path, String name, {int generation = 0}) async {
    await setSessionGeneration(generation);
    _confirmedStoppedGeneration = null;
    if (_startupValidationGuard) {
      loggy.warning("Windows startup validation guard blocked an explicit VPN start");
      return BackgroundSetupResult(
        generation: generation,
        status: const CoreStatus.stopped(message: "VPN disabled by startup validation artifact"),
      );
    }
    if (!isInitialized() || _endpoint == null) {
      return BackgroundSetupResult(
        generation: generation,
        status: const CoreStatus.stopped(message: "desktop core management endpoint is unavailable"),
      );
    }
    return BackgroundSetupResult(generation: generation, status: const CoreStarting());
  }

  @override
  Future<void> setSessionGeneration(int generation) async {
    if (generation <= 0 || generation == _sessionGeneration) return;
    if (generation < _sessionGeneration) {
      throw StateError("stale desktop VPN generation");
    }
    _sessionGeneration = generation;
    _confirmedStoppedGeneration = null;
  }

  @override
  Future<void> markCoreStarted(int generation) async {
    if (generation != _sessionGeneration) {
      throw StateError("cannot mark stale desktop VPN generation ready");
    }
    _confirmedStoppedGeneration = null;
  }

  @override
  Future<bool> restart(String path, String name) async {
    return false;
  }

  @override
  Future<bool> stop({int generation = 0}) async {
    if (generation > 0) await setSessionGeneration(generation);
    final stopGeneration = _sessionGeneration;
    if (_hostExited) {
      // TUN and routes belonged to the process and are gone with it.
      _confirmedStoppedGeneration = stopGeneration;
      return true;
    }
    // A timed-out Stop RPC is not terminal proof. The idempotent native call
    // acknowledges only after the cancelled startup and its resources drain.
    final result = await _withLifecycleClient(
      (client) => client.stop(Empty(), options: CallOptions(timeout: const Duration(seconds: 14))),
    );
    if (stopGeneration == _sessionGeneration) {
      _confirmedStoppedGeneration = result.coreState == CoreStates.STOPPED ? stopGeneration : null;
    }
    return result.coreState == CoreStates.STOPPED;
  }

  Future<T> _withLifecycleClient<T>(Future<T> Function(CoreClient) operation) async {
    final factory = _lifecycleChannelFactory;
    if (_endpoint == null && factory == null) return operation(backgroundCommandClient);
    // A pooled HTTP/2 connection may fail while native Stop is already draining
    // resources. Deliver/confirm lifecycle commands on their own connection to
    // the same process-owned daemon, without inheriting that connection's ACK
    // failure or terminating another session's telemetry/configuration calls.
    final channel = factory?.call() ?? _openChannel();
    try {
      return await operation(CoreClient(channel));
    } finally {
      // The native acknowledgement is already authoritative. Closing its
      // HTTP/2 socket must not consume the caller's readiness/stop budget.
      unawaited(
        channel.terminate().catchError((Object error, StackTrace stackTrace) {
          loggy.debug('lifecycle transport shutdown failed', error, stackTrace);
        }),
      );
    }
  }

  @override
  Future<CoreStatus?> resyncSessionStatus() async {
    if (!isInitialized()) return null;
    // This is an acknowledged native Stop, not an optimistic local status.
    // A new generation/start invalidates it before resources can be created.
    // Requiring another network round trip here can discard the user's retry
    // despite the previous generation already being fully drained.
    if (_hostExited || _confirmedStoppedGeneration == _sessionGeneration) return const CoreStatus.stopped();
    try {
      // Desktop resource ownership stays in the native core. A local start
      // acknowledgement cannot describe an in-flight start or a later stop.
      final state = await _withLifecycleClient(
        (client) => client.coreInfoListener(Empty(), options: CallOptions(timeout: const Duration(seconds: 2))).first,
      );
      return CoreStatus.fromCoreInfo(state);
    } catch (error) {
      // An unavailable management endpoint is not proof of either terminal state.
      loggy.warning('desktop native state unavailable: $error');
      return null;
    }
  }

  @override
  Future<bool> isActiveFg() async {
    final endpoint = _endpoint;
    return endpoint != null && await isPortOpen(endpoint.host, endpoint.port);
  }

  @override
  Future<bool> isActiveBg({PortProbeObserver? onPortProbe}) => isActiveFg();

  @override
  Future<bool> isBgClientAvailable() => isActiveBg();

  Future<bool> isPortOpen(Object host, int port) async {
    try {
      final socket = await Socket.connect(host, port, timeout: const Duration(milliseconds: 300));
      await socket.close();
      return true;
    } catch (_) {
      return false;
    }
  }
}
