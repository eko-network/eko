import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

/// Keeps debugPrint and the Supabase auth log on disk, so a problem nobody
/// can reproduce (like a sudden sign out) can be read afterwards. Each
/// isolate writes its own file, the push engine's next to the app's.
class AppLog {
  static const _maxBytes = 1024 * 1024;

  static File? _current;
  static RandomAccessFile? _file;
  static var _length = 0;

  /// Starts logging this isolate to `<name>.log`. Only the first call in an
  /// isolate counts, so a push sync running in the app keeps the app's file.
  static Future<void> init(String name) async {
    if (kIsWeb || _current != null) return;
    try {
      final dir = await logDirectory();
      await dir.create(recursive: true);
      final current = File('${dir.path}/$name.log');
      _current = current;
      _open(current);
    } catch (e) {
      debugPrint('[AppLog] could not open log file: $e');
      return;
    }

    final console = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      console(message, wrapWidth: wrapWidth);
      if (message != null) _write(message);
    };

    // finer logs a line every auto refresh tick and finest whole sessions
    // with their tokens, so neither may reach the file
    Logger.root.level = Level.FINE;
    Logger.root.onRecord.listen((r) {
      if (r.level < Level.INFO && !r.loggerName.startsWith('supabase.auth')) {
        return;
      }
      // in debug builds supabase_flutter debugPrints these itself
      if (kDebugMode &&
          r.level >= Level.INFO &&
          r.loggerName.startsWith('supabase')) {
        return;
      }
      final error = r.error == null ? '' : ' ${r.error}';
      _write('${r.loggerName} ${r.level.name}: ${r.message}$error');
    });

    debugPrint('[AppLog] ---- $name started (pid $pid) ----');
  }

  static Future<Directory> logDirectory() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/logs');

  /// Every log file, for sharing.
  static Future<List<File>> files() async {
    if (kIsWeb) return [];
    final dir = await logDirectory();
    if (!await dir.exists()) return [];
    final files = await dir
        .list()
        .where((e) => e is File)
        .cast<File>()
        .toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  /// A short fingerprint of a token, enough to tell whether two isolates
  /// used the same refresh token without putting the token in the log.
  static String fingerprint(String? token) {
    if (token == null || token.isEmpty) return 'none';
    return sha256.convert(utf8.encode(token)).toString().substring(0, 8);
  }

  static void _open(File current) {
    final file = current.openSync(mode: FileMode.append);
    _file = file;
    _length = file.lengthSync();
  }

  /// Written without buffering, the OS may kill a backgrounded app any time.
  static void _write(String message) {
    final file = _file;
    final current = _current;
    if (file == null || current == null) return;
    try {
      final time = DateTime.now().toUtc().toIso8601String();
      final bytes = utf8.encode('$time $message\n');
      file.writeFromSync(bytes);
      _length += bytes.length;
      if (_length > _maxBytes) {
        file.closeSync();
        current.renameSync(
          current.path.replaceFirst(RegExp(r'\.log$'), '.1.log'),
        );
        _open(current);
      }
    } catch (_) {
      // logging must never break the app
    }
  }
}
