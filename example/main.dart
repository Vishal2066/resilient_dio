import 'package:dio/dio.dart';
import 'package:resilient_dio/resilient_dio.dart';

Future<void> main() async {
  final dio = Dio(BaseOptions(baseUrl: 'https://api.example.com'));
  final queue = RequestQueue(storage: MemoryQueueStorage(), dio: dio);
  dio.interceptors.add(OfflineQueueInterceptor(queue));

  try {
    await dio.post<Object?>('/orders', data: {'item': 'tea', 'qty': 2});
  } on DioException catch (e) {
    if (e.isQueued) {
      // Saved. Tell the user it will sync when the connection is back.
    } else {
      rethrow;
    }
  }

  // Later: when connectivity returns, the app resumes, or on a timer.
  final result = await queue.flush();
  print(result);
}
