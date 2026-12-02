import 'dart:io';

import 'key_value_queue_storage.dart';

/// Stores the queue in a JSON file. For mobile, desktop and servers (not
/// web).
///
/// Writes go to a temporary file first and then replace the real one, so a
/// crash or power loss in the middle of a write can't leave a half-written
/// queue behind.
///
/// In Flutter, put the file in the app's support directory:
///
/// ```dart
/// final dir = await getApplicationSupportDirectory(); // path_provider
/// final storage = FileQueueStorage(File('${dir.path}/resilient_dio.json'));
/// ```
class FileQueueStorage extends KeyValueQueueStorage {
  /// Creates a storage that keeps the queue in [file].
  ///
  /// The file and its folder are created on the first write. Use one
  /// instance per file. If another isolate or process may write the same
  /// file, set [cache] to `false` to pick up its changes, and coordinate
  /// the writers yourself: writes at the same moment can still lose a
  /// request (see [KeyValueQueueStorage]).
  FileQueueStorage(
    this.file, {
    super.onCorruptData,
    super.cache,
  }) : super(
          read: () => _readFile(file),
          write: (value) => _writeFile(file, value),
        );

  /// Where the queue is saved.
  final File file;

  static Future<String?> _readFile(File file) async {
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  static Future<void> _writeFile(File file, String value) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(value, flush: true);
    await temp.rename(file.path);
  }
}
