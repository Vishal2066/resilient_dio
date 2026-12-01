/// Offline request queue for Dio.
///
/// Add an [OfflineQueueInterceptor] to your Dio instance. Writes that fail
/// because the device is offline (or the server is briefly unavailable) are
/// saved to a [QueueStorage] and sent again later by [RequestQueue.flush].
library;

export 'src/auto_flush.dart';
export 'src/exceptions.dart';
export 'src/offline_queue_interceptor.dart';
export 'src/queue_event.dart';
export 'src/queued_request.dart';
export 'src/request_queue.dart';
export 'src/retry_policy.dart';
export 'src/storage/key_value_queue_storage.dart';
export 'src/storage/memory_queue_storage.dart';
export 'src/storage/queue_storage.dart';
