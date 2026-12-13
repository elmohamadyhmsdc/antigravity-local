import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:antigravity_mobile/domain/queue/pc_task_queue.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';

class _FakeKeepAlive implements ScanKeepAlive {
  int startCount = 0;
  int stopCount = 0;
  bool active = false;
  final updates = <String>[];

  @override
  Future<void> start({String title = '', String text = ''}) async {
    startCount++;
    active = true;
  }

  @override
  Future<void> update(String text, {String? title}) async {
    updates.add(text);
  }

  @override
  Future<void> stop() async {
    stopCount++;
    active = false;
  }
}

void main() {
  group('PcTaskQueue', () {
    late Map<String, String> settings;
    late _FakeKeepAlive keepAlive;

    setUp(() {
      settings = {};
      keepAlive = _FakeKeepAlive();
    });

    PcTaskQueue makeQueue({
      PcAvailability Function()? checkPc,
      required Future<PcTaskExecutionResult> Function(PcQueuedTask) runTask,
      Future<void> Function(PcTaskKind)? pauseTask,
      Future<void> Function(Duration)? delay,
    }) {
      return PcTaskQueue(
        readSetting: () async => settings[PcTaskQueue.settingKey],
        writeSetting: (v) async => settings[PcTaskQueue.settingKey] = v,
        checkPcAvailability: checkPc ?? () => PcAvailability.ready,
        runTask: runTask,
        pauseTask: pauseTask,
        keepAlive: keepAlive,
        delay: delay ?? (_) async {},
      );
    }

    test('1. executes all 5 task kinds strictly sequentially in FIFO order', () async {
      final events = <String>[];
      var active = 0;
      var maxActive = 0;
      final done = Completer<void>();

      final q = makeQueue(
        runTask: (task) async {
          active++;
          if (active > maxActive) maxActive = active;
          events.add('start:${task.kind.name}');
          await Future<void>.delayed(const Duration(milliseconds: 5));
          events.add('end:${task.kind.name}');
          active--;
          if (task.kind == PcTaskKind.magicOrganize) {
            done.complete();
          }
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.scan);
      await q.enqueue(PcTaskKind.faceUpgrade);
      await q.enqueue(PcTaskKind.bodyUpgrade);
      await q.enqueue(PcTaskKind.poseSemantics);
      await q.enqueue(PcTaskKind.magicOrganize);

      await done.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(maxActive, 1);
      expect(events, [
        'start:scan',
        'end:scan',
        'start:faceUpgrade',
        'end:faceUpgrade',
        'start:bodyUpgrade',
        'end:bodyUpgrade',
        'start:poseSemantics',
        'end:poseSemantics',
        'start:magicOrganize',
        'end:magicOrganize',
      ]);
      q.dispose();
    });

    test('2. deduplicates repeat taps for same PcTaskKind', () async {
      final gate = Completer<void>();
      final q = makeQueue(
        runTask: (task) async {
          await gate.future;
          return const PcTaskExecutionResult.completed();
        },
      );

      final first = await q.enqueue(PcTaskKind.faceUpgrade);
      final second = await q.enqueue(PcTaskKind.faceUpgrade);
      expect(second.id, first.id);
      expect(q.state.current?.id, first.id);
      expect(q.state.queued, isEmpty);

      final bodyFirst = await q.enqueue(PcTaskKind.bodyUpgrade);
      final bodySecond = await q.enqueue(PcTaskKind.bodyUpgrade);
      expect(bodySecond.id, bodyFirst.id);
      expect(q.state.queued.length, 1);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      q.dispose();
    });

    test('3. removeQueued removes pending task without affecting running task', () async {
      final gate = Completer<void>();
      final executed = <PcTaskKind>[];
      final q = makeQueue(
        runTask: (task) async {
          executed.add(task.kind);
          if (task.kind == PcTaskKind.scan) {
            await gate.future;
          }
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.scan);
      final faceTask = await q.enqueue(PcTaskKind.faceUpgrade);
      await q.enqueue(PcTaskKind.bodyUpgrade);

      await q.removeQueued(faceTask.id);
      expect(q.state.queued.map((t) => t.kind).toList(), [PcTaskKind.bodyUpgrade]);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(executed, [PcTaskKind.scan, PcTaskKind.bodyUpgrade]);
      q.dispose();
    });

    test('4. moveUp reorders pending tasks and executes in new order', () async {
      final gate = Completer<void>();
      final executed = <PcTaskKind>[];
      final q = makeQueue(
        runTask: (task) async {
          executed.add(task.kind);
          if (task.kind == PcTaskKind.scan) {
            await gate.future;
          }
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.scan);
      await q.enqueue(PcTaskKind.faceUpgrade);
      final poseTask = await q.enqueue(PcTaskKind.poseSemantics);

      await q.moveUp(poseTask.id);
      expect(q.state.queued.map((t) => t.kind).toList(), [
        PcTaskKind.poseSemantics,
        PcTaskKind.faceUpgrade,
      ]);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(executed, [
        PcTaskKind.scan,
        PcTaskKind.poseSemantics,
        PcTaskKind.faceUpgrade,
      ]);
      q.dispose();
    });

    test('5. pauseCurrent pauses active runner and stops queue until resumeQueue', () async {
      final pausedKinds = <PcTaskKind>[];
      final gate = Completer<void>();
      final executed = <PcTaskKind>[];
      final q = makeQueue(
        runTask: (task) async {
          executed.add(task.kind);
          if (task.kind == PcTaskKind.faceUpgrade && !gate.isCompleted) {
            await gate.future;
            return const PcTaskExecutionResult.paused();
          }
          return const PcTaskExecutionResult.completed();
        },
        pauseTask: (kind) async {
          pausedKinds.add(kind);
          if (!gate.isCompleted) gate.complete();
        },
      );

      await q.enqueue(PcTaskKind.faceUpgrade);
      await q.enqueue(PcTaskKind.bodyUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      await q.pauseCurrent();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(pausedKinds, [PcTaskKind.faceUpgrade]);
      expect(q.state.pausedByUser, isTrue);
      expect(executed, [PcTaskKind.faceUpgrade]);
      expect(q.state.queued.map((t) => t.kind).toList(), [
        PcTaskKind.faceUpgrade,
        PcTaskKind.bodyUpgrade,
      ]);

      await q.resumeQueue();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(executed, [
        PcTaskKind.faceUpgrade,
        PcTaskKind.faceUpgrade,
        PcTaskKind.bodyUpgrade,
      ]);
      q.dispose();
    });

    test('6. ServerBusy transitions to waitingForPc and auto-starts on ready', () async {
      var pc = PcAvailability.busy;
      final executed = <PcTaskKind>[];
      final q = makeQueue(
        checkPc: () => pc,
        runTask: (task) async {
          executed.add(task.kind);
          return const PcTaskExecutionResult.completed();
        },
        delay: (_) async => Future<void>.delayed(const Duration(milliseconds: 30)),
      );

      await q.enqueue(PcTaskKind.bodyUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(executed, isEmpty);
      expect(q.state.waitingReason, isNotNull);
      expect(q.state.current?.status, PcTaskStatus.waitingForPc);

      pc = PcAvailability.ready;
      q.notifyPcStatusChanged();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(executed, [PcTaskKind.bodyUpgrade]);
      expect(q.state.waitingReason, isNull);
      q.dispose();
    });

    test('7. mid-task gpu_busy preemption keeps task at head and auto-resumes', () async {
      var pc = PcAvailability.ready;
      var attempts = 0;
      final q = makeQueue(
        checkPc: () => pc,
        runTask: (task) async {
          attempts++;
          if (attempts == 1) {
            pc = PcAvailability.busy;
            return const PcTaskExecutionResult.busy('PC Studio job running');
          }
          return const PcTaskExecutionResult.completed();
        },
        delay: (_) async => Future<void>.delayed(const Duration(milliseconds: 30)),
      );

      await q.enqueue(PcTaskKind.faceUpgrade);
      await q.enqueue(PcTaskKind.magicOrganize);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      expect(attempts, 1);
      expect(q.state.waitingReason, isNotNull);

      pc = PcAvailability.ready;
      q.notifyPcStatusChanged();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(attempts, 3); // faceUpgrade (attempt 2) + magicOrganize (attempt 3)
      expect(q.state.queued, isEmpty);
      expect(q.state.current, isNull);
      q.dispose();
    });

    test('8. non-offline error isolates failure and continues to next task', () async {
      final executed = <PcTaskKind>[];
      final q = makeQueue(
        runTask: (task) async {
          executed.add(task.kind);
          if (task.kind == PcTaskKind.poseSemantics) {
            return const PcTaskExecutionResult.failed('model_missing');
          }
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.poseSemantics);
      await q.enqueue(PcTaskKind.magicOrganize);
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(executed, [PcTaskKind.poseSemantics, PcTaskKind.magicOrganize]);
      expect(q.state.history.length, 2);
      expect(q.state.history.first.kind, PcTaskKind.magicOrganize);
      expect(q.state.history.first.status, PcTaskStatus.completed);
      expect(q.state.history.last.kind, PcTaskKind.poseSemantics);
      expect(q.state.history.last.status, PcTaskStatus.failed);
      expect(q.state.history.last.error, 'model_missing');
      q.dispose();
    });

    test('9. persists to settings and restores paused on fresh instance', () async {
      final gate = Completer<void>();
      final q1 = makeQueue(
        runTask: (task) async {
          await gate.future;
          return const PcTaskExecutionResult.completed();
        },
      );

      await q1.enqueue(PcTaskKind.scan);
      await q1.enqueue(PcTaskKind.faceUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(settings[PcTaskQueue.settingKey], isNotNull);

      final executed2 = <PcTaskKind>[];
      final q2 = makeQueue(
        runTask: (task) async {
          executed2.add(task.kind);
          return const PcTaskExecutionResult.completed();
        },
      );
      await q2.restore();
      expect(q2.state.pausedByUser, isTrue);
      expect(q2.state.queued.map((t) => t.kind).toList(), [
        PcTaskKind.scan,
        PcTaskKind.faceUpgrade,
      ]);
      expect(executed2, isEmpty);

      await q2.resumeQueue();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(executed2, [PcTaskKind.scan, PcTaskKind.faceUpgrade]);

      gate.complete();
      q1.dispose();
      q2.dispose();
    });

    test('10. retrySkipped passes through to task runner', () async {
      PcQueuedTask? seen;
      final q = makeQueue(
        runTask: (task) async {
          seen = task;
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.faceUpgrade, retrySkipped: true);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      expect(seen, isNotNull);
      expect(seen!.retrySkipped, isTrue);
      q.dispose();
    });

    test('11. keepAlive starts once and stops only after last task finishes', () async {
      var activeDuringSecond = false;
      final q = makeQueue(
        runTask: (task) async {
          if (task.kind == PcTaskKind.bodyUpgrade) {
            activeDuringSecond = keepAlive.active;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.faceUpgrade);
      await q.enqueue(PcTaskKind.bodyUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(keepAlive.startCount, 1);
      expect(keepAlive.stopCount, 1);
      expect(keepAlive.active, isFalse);
      expect(activeDuringSecond, isTrue);
      q.dispose();
    });

    test('12. clearQueued empties waiting items while letting active task finish', () async {
      final gate = Completer<void>();
      final executed = <PcTaskKind>[];
      final q = makeQueue(
        runTask: (task) async {
          executed.add(task.kind);
          if (task.kind == PcTaskKind.scan) {
            await gate.future;
          }
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.scan);
      await q.enqueue(PcTaskKind.faceUpgrade);
      await q.enqueue(PcTaskKind.bodyUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      await q.clearQueued();
      expect(q.state.queued, isEmpty);
      expect(q.state.current?.kind, PcTaskKind.scan);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(executed, [PcTaskKind.scan]);
      expect(q.state.current, isNull);
      q.dispose();
    });

    test('13. waitingForPc does not duplicate task in queued and restore deduplicates', () async {
      var pc = PcAvailability.busy;
      final q = makeQueue(
        checkPc: () => pc,
        runTask: (_) async => const PcTaskExecutionResult.completed(),
        delay: (_) async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );

      await q.enqueue(PcTaskKind.faceUpgrade);
      await q.enqueue(PcTaskKind.bodyUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(q.state.current?.kind, PcTaskKind.faceUpgrade);
      expect(q.state.current?.status, PcTaskStatus.waitingForPc);
      expect(q.state.queued.map((t) => t.kind).toList(), [PcTaskKind.bodyUpgrade]);

      final q2 = makeQueue(
        runTask: (_) async => const PcTaskExecutionResult.completed(),
      );
      await q2.restore();
      expect(q2.state.queued.map((t) => t.kind).toList(), [
        PcTaskKind.faceUpgrade,
        PcTaskKind.bodyUpgrade,
      ]);
      q.dispose();
      q2.dispose();
    });

    test('14. paused result sets pausedByUser and explicit enqueue resumes paused queue', () async {
      var attempt = 0;
      final executed = <PcTaskKind>[];
      final q = makeQueue(
        runTask: (task) async {
          attempt++;
          executed.add(task.kind);
          if (attempt == 1) {
            return const PcTaskExecutionResult.paused();
          }
          return const PcTaskExecutionResult.completed();
        },
      );

      await q.enqueue(PcTaskKind.faceUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(q.state.pausedByUser, isTrue);
      expect(q.state.current, isNull);
      expect(q.state.queued.map((t) => t.kind).toList(), [PcTaskKind.faceUpgrade]);

      // Server poll notifications must NOT unexpectedly unpause a paused queue.
      q.notifyPcStatusChanged();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(attempt, 1);

      // Tapping Resume / enqueue on the paused task must resume and run it to completion.
      await q.enqueue(PcTaskKind.faceUpgrade);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(q.state.pausedByUser, isFalse);
      expect(executed, [PcTaskKind.faceUpgrade, PcTaskKind.faceUpgrade]);
      expect(q.state.queued, isEmpty);
      q.dispose();
    });

    test('15. uses human-readable keepAlive labels and calls onBeforeRunTask before execution', () async {
      final order = <String>[];
      final q = PcTaskQueue(
        readSetting: () async => settings[PcTaskQueue.settingKey],
        writeSetting: (v) async => settings[PcTaskQueue.settingKey] = v,
        checkPcAvailability: () => PcAvailability.ready,
        onBeforeRunTask: () => order.add('preempt'),
        runTask: (task) async {
          order.add('run:${task.kind.name}');
          return const PcTaskExecutionResult.completed();
        },
        keepAlive: keepAlive,
        delay: (_) async {},
      );

      await q.enqueue(PcTaskKind.scan);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(order, ['preempt', 'run:scan']);
      expect(keepAlive.updates, contains('Library scan'));
      expect(keepAlive.updates, isNot(contains('scan')));
      q.dispose();
    });
  });
}
