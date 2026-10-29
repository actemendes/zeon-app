import 'package:flutter_test/flutter_test.dart';

import '../../tool/runtime_core_snapshot.dart';

void main() {
  test('retries transient errors and invalidates between attempts', () async {
    var attempts = 0;
    var invalidations = 0;
    final result = await retryWhileTransient(
      () async {
        attempts++;
        if (attempts < 3) throw StateError('not ready');
        return 'ready';
      },
      isTransient: (error) => error is StateError,
      timeout: const Duration(seconds: 2),
      interval: Duration.zero,
      beforeRetry: () => invalidations++,
    );
    expect(result, 'ready');
    expect(attempts, 3);
    expect(invalidations, 2);
  });

  test('rethrows non-transient errors immediately', () async {
    var attempts = 0;
    await expectLater(
      retryWhileTransient<void>(
        () => Future<void>.error(ArgumentError('fatal')),
        isTransient: (error) => error is StateError,
        timeout: const Duration(seconds: 2),
        interval: Duration.zero,
        beforeRetry: () => attempts++,
      ),
      throwsArgumentError,
    );
    expect(attempts, 0);
  });

  test('rethrows transient error after the deadline', () async {
    await expectLater(
      retryWhileTransient<void>(
        () => Future<void>.error(StateError('never ready')),
        isTransient: (error) => error is StateError,
        timeout: const Duration(milliseconds: 50),
        interval: const Duration(milliseconds: 10),
      ),
      throwsStateError,
    );
  });
}
