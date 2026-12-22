import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:installed_apps/app_info.dart';
import 'package:path/path.dart' as p;

/// Processes that belong to one selected application.
typedef LinuxAppProcesses = ({List<String> paths, List<String> names});

@immutable
class LinuxDesktopEntry {
  const LinuxDesktopEntry({
    required this.name,
    required this.exec,
    required this.icon,
    required this.isSystemApp,
    this.flatpakId,
  });

  final String name;
  final List<String> exec;
  final String? icon;
  final bool isSystemApp;
  final String? flatpakId;
}

/// Lists desktop applications and resolves them to process paths, because the
/// core matches `/proc/<pid>/exe` and not the launcher named in the menu entry.
///
/// An application is identified by an absolute path: the real executable, a
/// `/snap/bin` launcher, or the installation directory of a Flatpak.
class LinuxInstalledAppsService {
  LinuxInstalledAppsService({Map<String, String>? environment, String root = '/', String? languageCode})
    : _environment = environment ?? Platform.environment,
      _root = root,
      _languageCode = languageCode ?? Platform.localeName.split(RegExp('[_.@-]')).first;

  final Map<String, String> _environment;

  /// Tests point this at a fixture tree.
  final String _root;
  final String _languageCode;

  static final Map<String, Uint8List> _iconCache = <String, Uint8List>{};
  static final Map<String, String> _nameCache = <String, String>{};

  static const _maxProcessesPerApp = 256;
  static const _iconSizes = <int>[128, 96, 64, 256, 48, 512];

  /// Directories shared by unrelated programs: neighbours are not companions.
  static const _sharedDirectories = <String>{
    '/', '/bin', '/sbin', '/usr/bin', '/usr/sbin', '/usr/games', '/usr/lib', '/usr/libexec', '/usr/local/bin',
    '/usr/local/sbin', '/usr/local/games', '/usr/lib/x86_64-linux-gnu', '/usr/lib/aarch64-linux-gnu', '/tmp', '/opt', //
  };

  /// Helpers with the same name are bundled by many unrelated applications.
  static final _helperPattern = RegExp('crash|sandbox|updater?|uninstall', caseSensitive: false);

  static bool isIdentifier(String value) => value.startsWith('/');

  static Uint8List? cachedIcon(String identifier) => _iconCache[identifier];

  static String friendlyName(String identifier) {
    final known = _nameCache[identifier];
    if (known != null) return known;
    final base = p.basename(identifier);
    if (base.isEmpty) return identifier;
    return base
        .split(RegExp('[-_ ]+'))
        .where((word) => word.isNotEmpty)
        .map((word) => '${word[0].toUpperCase()}${word.substring(1)}')
        .join(' ');
  }

  String _host(String path) => _root == '/' ? path : p.join(_root, path.substring(1));

  String _guest(String path) => _root == '/' ? path : '/${p.relative(path, from: _root)}';

  List<String> get _dataDirectories {
    final home = _environment['HOME'] ?? '';
    final dataHome = _environment['XDG_DATA_HOME'] ?? '';
    final dataDirs = _environment['XDG_DATA_DIRS'] ?? '';
    return <String>{
      if (dataHome.isNotEmpty) dataHome else if (home.isNotEmpty) '$home/.local/share',
      ...(dataDirs.isEmpty ? '/usr/local/share:/usr/share' : dataDirs).split(':').where((dir) => dir.startsWith('/')),
      '/usr/local/share',
      '/usr/share',
      if (home.isNotEmpty) '$home/.local/share/flatpak/exports/share',
      '/var/lib/flatpak/exports/share',
      '/var/lib/snapd/desktop',
    }.map((dir) => dir.length > 1 && dir.endsWith('/') ? dir.substring(0, dir.length - 1) : dir).toSet().toList();
  }

  Future<List<AppInfo>> getInstalledApps({bool hideSystem = true}) async {
    final apps = <String, AppInfo>{};
    final seenEntries = <String>{};
    for (final dataDirectory in _dataDirectories) {
      final directory = Directory(_host('$dataDirectory/applications'));
      if (!directory.existsSync()) continue;
      await for (final file in directory.list(recursive: true).handleError((_) {})) {
        if (!file.path.endsWith('.desktop')) continue;
        // An entry in an earlier directory overrides one with the same ID.
        if (!seenEntries.add(p.relative(file.path, from: directory.path))) continue;
        final LinuxDesktopEntry? entry;
        try {
          entry = parseDesktopEntry(await File(file.path).readAsString());
        } on Object {
          continue;
        }
        if (entry == null || (hideSystem && entry.isSystemApp)) continue;
        final identifier = resolveIdentifier(entry);
        if (identifier == null || apps.containsKey(identifier)) continue;
        final icon = await _loadIcon(entry.icon);
        if (icon != null) _iconCache[identifier] = icon;
        _nameCache[identifier] = entry.name;
        apps[identifier] = AppInfo(
          name: entry.name,
          icon: icon,
          packageName: identifier,
          versionName: p.basename(identifier),
          versionCode: 1,
          builtWith: BuiltWith.native_or_others,
          installedTimestamp: 0,
        );
      }
    }
    return apps.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  LinuxDesktopEntry? parseDesktopEntry(String content) {
    final values = <String, String>{};
    var inEntry = false;
    for (final rawLine in content.split('\n')) {
      final line = rawLine.trim();
      if (line.startsWith('[')) {
        if (inEntry) break;
        inEntry = line == '[Desktop Entry]';
        continue;
      }
      if (!inEntry || line.isEmpty || line.startsWith('#')) continue;
      final separator = line.indexOf('=');
      if (separator <= 0) continue;
      values[line.substring(0, separator).trim()] = line.substring(separator + 1).trim();
    }
    if (values['Type'] != 'Application' || values['NoDisplay'] == 'true' || values['Hidden'] == 'true') return null;
    final name = values['Name[$_languageCode]'] ?? values['Name'] ?? '';
    final exec = _splitExec(values['Exec'] ?? '');
    if (name.isEmpty || exec.isEmpty) return null;
    final categories = (values['Categories'] ?? '').split(';');
    return LinuxDesktopEntry(
      name: name,
      exec: exec,
      icon: values['Icon'],
      isSystemApp: categories.any((category) => category == 'System' || category == 'Settings'),
      flatpakId: values['X-Flatpak'],
    );
  }

  static List<String> _splitExec(String exec) {
    final tokens = RegExp(r'"((?:[^"\\]|\\.)*)"|(\S+)')
        .allMatches(exec)
        .map((match) => match.group(1)?.replaceAll(RegExp(r'\\(?=.)'), '') ?? match.group(2)!)
        .where((token) => !RegExp(r'^%[a-zA-Z]$').hasMatch(token))
        .toList();
    // `env NAME=value program` starts the program, not env.
    if (tokens.isNotEmpty && p.basename(tokens.first) == 'env') {
      tokens.removeAt(0);
      while (tokens.isNotEmpty && RegExp(r'^\w+=').hasMatch(tokens.first)) {
        tokens.removeAt(0);
      }
    }
    return tokens;
  }

  String? resolveIdentifier(LinuxDesktopEntry entry) {
    final flatpakId = entry.flatpakId;
    if (flatpakId != null && flatpakId.isNotEmpty) {
      final home = _environment['HOME'] ?? '';
      for (final base in ['/var/lib/flatpak/app', if (home.isNotEmpty) '$home/.local/share/flatpak/app']) {
        if (Directory(_host('$base/$flatpakId')).existsSync()) return '$base/$flatpakId';
      }
      return null;
    }
    final located = _locate(entry.exec.first);
    return located == null ? null : resolveExecutable(located);
  }

  String? _locate(String command) {
    if (command.startsWith('/')) return FileSystemEntity.isFileSync(_host(command)) ? command : null;
    if (command.contains('/')) return null;
    final home = _environment['HOME'] ?? '';
    for (final directory in <String>{
      ...(_environment['PATH'] ?? '').split(':').where((dir) => dir.startsWith('/')),
      '/usr/local/bin',
      '/usr/bin',
      '/bin',
      '/usr/games',
      '/snap/bin',
      if (home.isNotEmpty) '$home/.local/bin',
    }) {
      final candidate = p.join(directory, command);
      if (FileSystemEntity.isFileSync(_host(candidate))) return candidate;
    }
    return null;
  }

  /// Follows launchers to the program that will own the sockets. Returns null
  /// for interpreted programs: their process is the shared interpreter.
  String? resolveExecutable(String path) {
    // Every snap launcher is a link to /usr/bin/snap.
    if (path.startsWith('/snap/bin/')) return path;
    final String resolved;
    try {
      resolved = _guest(File(_host(path)).resolveSymbolicLinksSync());
    } on FileSystemException {
      return null;
    }
    if (_isElf(resolved)) return _isOwnExecutable(resolved) ? null : resolved;

    final String script;
    try {
      final file = File(_host(resolved));
      if (file.lengthSync() > 256 * 1024) return null;
      script = file.readAsStringSync();
    } on Object {
      return null;
    }
    for (final match in RegExp(
      r'/(?:opt|snap/bin|usr/lib|usr/lib64|usr/libexec|usr/share)/[\w.+/@-]+',
    ).allMatches(script)) {
      final target = match.group(0)!;
      if (target.startsWith('/snap/bin/')) {
        if (FileSystemEntity.isFileSync(_host(target))) return target;
        continue;
      }
      if (_isElf(target)) return target;
    }
    final siblings = _companions(resolved);
    if (siblings.isEmpty) return null;
    final launcher = p.basenameWithoutExtension(resolved).toLowerCase();
    return siblings.firstWhere((sibling) {
      final name = p.basenameWithoutExtension(sibling).toLowerCase();
      return name.length > 2 && (launcher.contains(name) || name.contains(launcher));
    }, orElse: () => siblings.reduce((a, b) => File(_host(a)).lengthSync() >= File(_host(b)).lengthSync() ? a : b));
  }

  bool _isOwnExecutable(String path) => _root == '/' && path == Platform.resolvedExecutable;

  LinuxAppProcesses processesFor(String identifier) {
    if (identifier.startsWith('/snap/bin/')) {
      final launcher = p.basename(identifier);
      final snap = launcher.split('.').first;
      final String revision;
      try {
        revision = _guest(Directory(_host('/snap/$snap/current')).resolveSymbolicLinksSync());
      } on FileSystemException {
        // An alias does not name its snap. The program name is the best match.
        return (paths: const [], names: [launcher.split('.').last]);
      }
      final paths = _executablesUnder(revision, maxDepth: 7);
      return (paths: paths, names: paths.isEmpty ? [launcher.split('.').last] : const []);
    }
    if (identifier.contains('/flatpak/app/')) {
      // Inside the sandbox the path starts at /app, so only names are stable.
      final names = _executablesUnder('$identifier/current/active/files', maxDepth: 5).map(p.basename).toSet();
      return (paths: const [], names: names.toList());
    }
    return (paths: [identifier, ..._companions(identifier)], names: const []);
  }

  List<String> _companions(String executable) {
    final directory = p.dirname(executable);
    if (_sharedDirectories.contains(directory) || directory == (_environment['HOME'] ?? '')) return const [];
    if (const {'bin', 'Downloads', 'Desktop'}.contains(p.basename(directory))) return const [];
    return _executablesUnder(directory, maxDepth: 1).where((path) => path != executable).toList();
  }

  List<String> _executablesUnder(String directory, {required int maxDepth}) {
    final found = <String>[];
    void visit(Directory current, int depth) {
      final List<FileSystemEntity> entities;
      try {
        entities = current.listSync(followLinks: false)..sort((a, b) => a.path.compareTo(b.path));
      } on FileSystemException {
        return;
      }
      for (final entity in entities) {
        if (found.length >= _maxProcessesPerApp) return;
        if (entity is Directory) {
          if (depth < maxDepth) visit(entity, depth + 1);
          continue;
        }
        if (entity is! File || _helperPattern.hasMatch(p.basename(entity.path))) continue;
        final path = _guest(entity.path);
        if (_isElf(path)) found.add(path);
      }
    }

    visit(Directory(_host(directory)), 1);
    return found;
  }

  bool _isElf(String path) {
    if (p.basename(path).contains(RegExp(r'\.so(\.|$)'))) return false;
    try {
      final file = File(_host(path));
      final stat = file.statSync();
      if (stat.type != FileSystemEntityType.file || stat.mode & 0x49 == 0) return false;
      final handle = file.openSync();
      try {
        final magic = handle.readSync(4);
        return magic.length == 4 && magic[0] == 0x7f && magic[1] == 0x45 && magic[2] == 0x4c && magic[3] == 0x46;
      } finally {
        handle.closeSync();
      }
    } on FileSystemException {
      return false;
    }
  }

  String? findIcon(String? icon) {
    if (icon == null || icon.isEmpty) return null;
    if (icon.startsWith('/')) return FileSystemEntity.isFileSync(_host(icon)) ? icon : null;
    final candidates = <String>[
      for (final base in _dataDirectories) ...[
        for (final theme in const ['hicolor', 'Yaru', 'Adwaita']) ...[
          for (final size in _iconSizes) ...[
            '$base/icons/$theme/${size}x$size/apps/$icon.png',
            '$base/icons/$theme/${size}x$size@2x/apps/$icon.png',
          ],
          '$base/icons/$theme/scalable/apps/$icon.svg',
        ],
        '$base/pixmaps/$icon.png',
        '$base/pixmaps/$icon.svg',
      ],
    ];
    for (final candidate in candidates) {
      if (FileSystemEntity.isFileSync(_host(candidate))) return candidate;
    }
    return null;
  }

  Future<Uint8List?> _loadIcon(String? icon) async {
    final path = findIcon(icon);
    if (path == null) return null;
    try {
      final bytes = await File(_host(path)).readAsBytes();
      return switch (p.extension(path).toLowerCase()) {
        '.svg' => await _rasterizeSvg(bytes),
        '.png' || '.jpg' || '.jpeg' => bytes,
        _ => null,
      };
    } on Object {
      return null;
    }
  }

  static Future<Uint8List?> _rasterizeSvg(Uint8List bytes) async {
    const extent = 128.0;
    final info = await vg.loadPicture(SvgBytesLoader(bytes), null);
    try {
      final longest = info.size.longestSide;
      if (longest <= 0) return null;
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
        ..scale(extent / longest)
        ..drawPicture(info.picture);
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(extent.toInt(), extent.toInt());
        try {
          return (await image.toByteData(format: ui.ImageByteFormat.png))?.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
    } finally {
      info.picture.dispose();
    }
  }
}
