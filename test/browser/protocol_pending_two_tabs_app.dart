// Standalone Flutter web fixture. Run scripts/test_protocol_pending_two_tabs.py.
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:web/web.dart' as web;
import 'package:photo_compare/features/protocols/domain/ai_analysis.dart';
import 'package:photo_compare/features/protocols/domain/check_protocol.dart';
import 'package:photo_compare/features/protocols/infrastructure/check_history_service.dart';
import 'package:photo_compare/features/protocols/infrastructure/history_lock_web.dart';
import 'package:photo_compare/features/protocols/infrastructure/personal_protocol_cache.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_pending_web.dart'
    as pending;
import 'package:photo_compare/features/protocols/testing/mock_protocol_cloud_repository.dart';

const _key = 'two-tabs-owner/two-tabs-check';
final _reference = Uint8List.fromList([11, 12, 13, 14]);
final _sample = Uint8List.fromList([21, 22, 23, 24]);
final _preview = Uint8List.fromList([31, 32, 33, 34]);

CheckProtocol _protocol(int revision, {String id = 'two-tabs-check'}) =>
    CheckProtocol(
      id: id,
      ownerUserId: 'two-tabs-owner',
      revision: revision,
      createdAt: DateTime.utc(2026, 12, 19),
      score: 90,
      verdict: 'OK',
      refSize: '',
      cmpSize: '',
      labId: '',
      labMatch: null,
      stages: const [],
      aiAnalysisPerformed: revision == 2,
      aiReport: revision == 2
          ? const AiAnalysis(
              verdict: 'OK',
              score: 91,
              summary: 'Fresh AI from tab B',
              issues: [],
              recommendations: [])
          : null,
    );

Future<CheckProtocol> _retainMetadata(String id, bool ai) async {
  // Both independent tabs deliberately edit the same revision-1 snapshot.
  final base = _protocol(1, id: id);
  final edit = ai
      ? CheckProtocol.fromJson({
          ...base.toJson(),
          'revision': 2,
          'aiAnalysisPerformed': true,
          'aiVerdict': 'Warning',
          'aiReport': const AiAnalysis(
              verdict: 'Warning',
              score: 85,
              summary: 'Concurrent AI from A',
              issues: [],
              recommendations: []).toJson(),
        })
      : CheckProtocol.fromJson({
          ...base.toJson(),
          'revision': 2,
          'inspectionDecision': 'blocked',
          'inspectionDecisionNote': 'Ink defect',
          'inspectionDecisionAt': '2026-12-19T10:00:00.000Z',
        });
  final saved = await PersonalProtocolCache.retain(edit,
      metadataEdit: ai
          ? PersonalProtocolMetadataEdit.ai
          : PersonalProtocolMetadataEdit.decision);
  await CheckHistoryService.saveLast(
      PersonalProtocolCache.summary(saved, uploaded: false),
      retainAll: true);
  return saved;
}

Future<void> _assertMergedMetadata(String id) async {
  await _reloadHistory();
  final index = CheckHistoryService.forScope(ownerUserId: 'two-tabs-owner')
      .singleWhere((p) => p.id == id);
  final merged = await PersonalProtocolCache.hydrate(index);
  _check(merged.revision == 3,
      'Expected merged revision 3, got ${merged.revision}');
  _check(
      merged.aiAnalysisPerformed &&
          merged.aiVerdict == 'Warning' &&
          merged.aiReport?.summary == 'Concurrent AI from A',
      'Concurrent AI lost');
  _check(
      merged.inspectionDecision == 'blocked' &&
          merged.inspectionDecisionNote == 'Ink defect' &&
          merged.inspectionDecisionAt == DateTime.utc(2026, 12, 19, 10),
      'Concurrent decision lost');
  final raw = await pending.read('two-tabs-owner/$id');
  final data = jsonDecode(raw!) as Map;
  _check(
      data['reference'] == base64Encode(_reference) &&
          data['sample'] == base64Encode(_sample) &&
          data['preview'] == base64Encode(_preview),
      'Originals lost');
}

const _retrySampleKey = 'retry-job/7';

CheckProtocol _retrySource() => CheckProtocol.fromJson({
      ..._protocol(1, id: 'retry-source').toJson(),
      'jobId': 'retry-job',
      'sampleNo': 7,
      'sampleKey': _retrySampleKey,
    });

Future<CheckProtocol> _createRetry(bool tabA) async {
  final source = _retrySource();
  final id = CheckProtocol.newId();
  // Deliberately use the same source, timestamp and provisional attempt in A/B.
  final draft = CheckProtocol.fromJson({
    ...source.toJson(),
    'id': id,
    'sampleImageId': 'retry-job-sample-7-$id',
    'attemptNumber': source.attemptNumber + 1,
    'verdict': tabA ? 'A' : 'B',
  });
  return CheckHistoryService.saveRetry(draft,
      source: source,
      retainAll: true,
      prepareIndex: (allocated) async => PersonalProtocolCache.summary(
          await PersonalProtocolCache.retain(allocated,
              reference: _reference,
              sample: tabA ? _sample : Uint8List.fromList([41, 42]),
              preview: _preview),
          uploaded: false));
}

Future<void> _assertRetries() async {
  await _reloadHistory();
  final rows = CheckHistoryService.forScope(ownerUserId: 'two-tabs-owner')
      .where((p) => p.sampleKey == _retrySampleKey)
      .toList();
  _check(rows.length == 3 && rows.map((p) => p.id).toSet().length == 3,
      'Source or retry lost / duplicate IDs');
  _check(rows.map((p) => p.attemptNumber).toSet().containsAll([1, 2, 3]),
      'Duplicate attempt number');
  final retries = rows.where((p) => p.id != 'retry-source').toList();
  _check(retries.map((p) => p.sampleImageId).toSet().length == 2,
      'Duplicate sample image ID');
  final hydrated =
      await Future.wait(retries.map(PersonalProtocolCache.hydrate));
  _check(hydrated.map((p) => p.verdict).toSet().containsAll(['A', 'B']),
      'One retry payload was overwritten');
  for (final p in hydrated) {
    final index = retries.singleWhere((r) => r.id == p.id);
    _check(index.attemptNumber == p.attemptNumber,
        'Pending/index number mismatch');
    final raw = await pending.read('two-tabs-owner/${p.id}');
    final data = jsonDecode(raw!) as Map;
    _check(
        data['sample'] == base64Encode(p.verdict == 'A' ? _sample : [41, 42]),
        'Retry source image was overwritten');
  }
}

// Observe the actual lock queue rather than relying on timing between tabs.
Future<void> _waitForRetainRequests(String key, int count) =>
    _waitForLockRequests('trimatrix.pending-check:$key', count);

Future<void> _waitForLockRequests(String name, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    final snapshot = await web.window.navigator.locks.query().toDart;
    if (snapshot.pending.toDart.where((lock) => lock.name == name).length ==
        count) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('Expected $count contenders for $name');
}

void _check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> _reloadHistory() async {
  await (await SharedPreferences.getInstance()).reload();
  await CheckHistoryService.load();
}

Future<void> _seed(CheckProtocol protocol) async {
  await _reloadHistory();
  await PersonalProtocolCache.retain(protocol,
      reference: _reference, sample: _sample, preview: _preview);
  await CheckHistoryService.saveLast(
      PersonalProtocolCache.summary(protocol, uploaded: false),
      retainAll: true);
}

// Pauses the real history write after A has read v1, without modifying production
// code or IndexedDB. B uses its own Dart statics and the actual web preferences.
class _PausedHistoryStore extends SharedPreferencesStorePlatform {
  final SharedPreferencesStorePlatform delegate;
  final started = Completer<void>();
  final resume = Completer<void>();
  bool _paused = false;
  _PausedHistoryStore(this.delegate);
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (!_paused && key == 'flutter.check_protocols_v2') {
      _paused = true;
      started.complete();
      await resume.future;
    }
    return delegate.setValue(type, key, value);
  }

  @override
  Future<Map<String, Object>> getAll() => delegate.getAll();
  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters p) =>
      delegate.getAllWithParameters(p);
  @override
  Future<bool> clear() => delegate.clear();
  @override
  Future<bool> remove(String key) => delegate.remove(key);
}

class _Peer {
  final channel = web.BroadcastChannel('trimatrix-pending-two-tabs-regression');
  Completer<void> ready = Completer<void>();
  final _requests = <int, Completer<Map<String, dynamic>>>{};
  int _next = 0;
  _Peer() {
    channel.onmessage = ((web.MessageEvent event) {
      final message = Map<String, dynamic>.from(
          jsonDecode((event.data as JSString).toDart) as Map);
      if (message['kind'] == 'ready' && !ready.isCompleted) ready.complete();
      if (message['kind'] == 'reply') {
        final done = _requests.remove(message['id']);
        if (message['error'] != null) {
          done?.completeError(StateError(message['error'] as String));
        } else {
          done?.complete(message);
        }
      }
    }).toJS;
  }
  Future<Map<String, dynamic>> call(String action, {String? protocolId}) async {
    final id = ++_next;
    final done = Completer<Map<String, dynamic>>();
    _requests[id] = done;
    channel.postMessage(jsonEncode({
      'kind': 'request',
      'id': id,
      'action': action,
      if (protocolId != null) 'protocolId': protocolId
    }).toJS);
    return done.future.timeout(const Duration(seconds: 20));
  }
}

void _startTabB() {
  Future<void>? pendingHistory;
  final channel = web.BroadcastChannel('trimatrix-pending-two-tabs-regression');
  channel.onmessage = ((web.MessageEvent event) {
    final message = Map<String, dynamic>.from(
        jsonDecode((event.data as JSString).toDart) as Map);
    if (message['kind'] != 'request') return;
    unawaited(() async {
      Object? failure;
      int? revision;
      String? retryId;
      int? attemptNumber;
      try {
        switch (message['action']) {
          case 'load-history':
            await CheckHistoryService.load();
          case 'save-history-b':
            await CheckHistoryService.saveLast(_protocol(1, id: 'tab-b'));
          case 'assert-two-records':
            await CheckHistoryService.load();
            final rows = CheckHistoryService.checks.value;
            _check(
                rows.length == 2 &&
                    rows.any((p) => p.id == 'tab-a') &&
                    rows.any((p) => p.id == 'tab-b' && p.revision == 2),
                'History lost a row or update: ${rows.map((p) => p.id).toList()}');
          case 'create-retry':
            final saved = await _createRetry(false);
            retryId = saved.id;
            attemptNumber = saved.attemptNumber;
          case 'assert-retries':
            await _assertRetries();
          case 'retain-decision':
            revision =
                (await _retainMetadata(message['protocolId'] as String, false))
                    .revision;
          case 'assert-merged-metadata':
            await _assertMergedMetadata(message['protocolId'] as String);
          case 'save-v2':
            final newer = _protocol(2);
            await PersonalProtocolCache.retain(newer,
                reference: _reference, sample: _sample, preview: _preview);
            // A is inside the history lock. Start B's index update and let A
            // resume; B's actual IndexedDB payload is already committed.
            pendingHistory = CheckHistoryService.saveLast(
                PersonalProtocolCache.summary(newer, uploaded: false),
                retainAll: true);
          case 'finish-history':
            await pendingHistory!;
          case 'reload':
            web.window.location.reload();
            return; // A waits for the new document's ready signal instead of a reply.
          case 'assert-v2-after-reload':
            await _reloadHistory();
            final index =
                CheckHistoryService.forScope(ownerUserId: 'two-tabs-owner')
                    .single;
            final restored = await PersonalProtocolCache.hydrate(index);
            _check(restored.revision == 2,
                'Reload lost revision 2: ${restored.revision}');
            _check(restored.aiReport?.summary == 'Fresh AI from tab B',
                'Reload lost fresh AI');
            final raw = await pending.read(_key);
            _check(raw != null, 'A deleted B\'s pending queue entry');
            final data = jsonDecode(raw!) as Map;
            _check(data['reference'] == base64Encode(_reference),
                'Reference source changed');
            _check(data['sample'] == base64Encode(_sample),
                'Sample source changed');
            _check(data['preview'] == base64Encode(_preview),
                'Preview source changed');
          case 'resend-v2':
            await _reloadHistory();
            final restored = await PersonalProtocolCache.hydrate(
                CheckHistoryService.forScope(ownerUserId: 'two-tabs-owner')
                    .single);
            final cloud = MockProtocolCloudRepository();
            await PersonalProtocolCache.resend(restored, cloud);
            _check(cloud.saves.single.protocol.revision == 2,
                'Resent an old revision');
            _check(
                cloud.saves.single.protocol.aiReport?.summary ==
                    'Fresh AI from tab B',
                'Resent an old AI report');
            _check(
                base64Encode(cloud.saves.single.referenceImage!) ==
                    base64Encode(_reference),
                'Reference unavailable for resend');
            _check(
                base64Encode(cloud.saves.single.sampleImage!) ==
                    base64Encode(_sample),
                'Sample unavailable for resend');
            _check(await pending.read(_key) == null,
                'Current-version confirmation did not clean queue');
          default:
            throw StateError('Unknown test action: ${message['action']}');
        }
      } catch (e, s) {
        failure = '$e\n$s';
      }
      channel.postMessage(jsonEncode({
        'kind': 'reply',
        'id': message['id'],
        if (revision != null) 'revision': revision,
        if (retryId != null) 'retryId': retryId,
        if (attemptNumber != null) 'attemptNumber': attemptNumber,
        if (failure != null) 'error': failure
      }).toJS);
    }());
  }).toJS;
  channel.postMessage(jsonEncode({'kind': 'ready'}).toJS);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Uri.base.queryParameters['tab'] == 'B') {
    _startTabB();
    return;
  }
  final results = <String>[];
  web.Window? tabB;
  final peer = _Peer();
  final originalStore = SharedPreferencesStorePlatform.instance;
  try {
    await CheckHistoryService.clearLast();
    tabB = web.window.open('/?tab=B', 'trimatrix-pending-tab-b');
    _check(tabB != null, 'Second tab was blocked');
    await peer.ready.future.timeout(const Duration(seconds: 20));
    await CheckHistoryService.clearLast();
    await peer.call('load-history');
    await Future.wait([
      CheckHistoryService.saveLast(_protocol(1, id: 'tab-a')),
      peer.call('save-history-b'),
    ]);
    // Tab A must see B's row for this update, even without an explicit reload.
    await CheckHistoryService.updateProtocol(_protocol(2, id: 'tab-b'));
    peer.ready = Completer<void>();
    peer.channel
        .postMessage(jsonEncode({'kind': 'request', 'action': 'reload'}).toJS);
    await peer.ready.future.timeout(const Duration(seconds: 20));
    await peer.call('assert-two-records');
    results.add(
        'Concurrent history saves and a stale-tab update survive document reload');
    await CheckHistoryService.clearLast();
    await _seed(_protocol(1));
    final pausedStore = _PausedHistoryStore(originalStore);
    SharedPreferencesStorePlatform.instance = pausedStore;
    final confirmationA = PersonalProtocolCache.confirmed(_protocol(1));
    await pausedStore.started.future.timeout(const Duration(seconds: 20));
    await peer.call('save-v2');
    pausedStore.resume.complete();
    await confirmationA;
    await peer.call('finish-history');
    SharedPreferencesStorePlatform.instance = originalStore;
    peer.ready = Completer<void>();
    // Reload B's actual document: all its Dart statics/preferences caches restart.
    peer.channel
        .postMessage(jsonEncode({'kind': 'request', 'action': 'reload'}).toJS);
    await peer.ready.future.timeout(const Duration(seconds: 20));
    await peer.call('assert-v2-after-reload');
    results.add(
        'Two tabs: stale A confirmation retains B revision 2, AI and sources after reload');
    await peer.call('resend-v2');
    results.add(
        'Reloaded B can resend revision 2 with original images and clear its current entry');
    // Separate normal-confirmation case, not dependent on the race fixture.
    await CheckHistoryService.clearLast();
    final normal = _protocol(1, id: 'normal-confirmation');
    await _seed(normal);
    await PersonalProtocolCache.confirmed(normal);
    _check(await pending.read('two-tabs-owner/normal-confirmation') == null,
        'Ordinary confirmation retained the queue');
    await _reloadHistory();
    _check(
        CheckHistoryService.checks.value.single.cloudLocation == 'Google Drive',
        'Ordinary confirmation did not compact index');
    results
        .add('Ordinary confirmation of the current revision clears the queue');
    for (final aiFirst in [true, false]) {
      final id = 'metadata-race-$aiFirst';
      final key = 'two-tabs-owner/$id';
      await _seed(_protocol(1, id: id));
      final entered = Completer<void>();
      final release = Completer<void>();
      // Queue both real retain calls behind a held lock, in a known order.
      final gate = pending.withRetainLock(key, () async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      late Future<CheckProtocol> ai;
      late Future<Map<String, dynamic>> decision;
      try {
        if (aiFirst) {
          ai = _retainMetadata(id, true);
          await _waitForRetainRequests(key, 1);
          decision = peer.call('retain-decision', protocolId: id);
        } else {
          decision = peer.call('retain-decision', protocolId: id);
          await _waitForRetainRequests(key, 1);
          ai = _retainMetadata(id, true);
        }
        await _waitForRetainRequests(key, 2);
      } finally {
        release.complete();
        await gate;
      }
      _check((await ai).revision == (aiFirst ? 2 : 3),
          'Unexpected AI write order');
      _check((await decision)['revision'] == (aiFirst ? 3 : 2),
          'Unexpected decision write order');
      await _assertMergedMetadata(id);
      peer.ready = Completer<void>();
      peer.channel.postMessage(
          jsonEncode({'kind': 'request', 'action': 'reload'}).toJS);
      await peer.ready.future.timeout(const Duration(seconds: 20));
      await peer.call('assert-merged-metadata', protocolId: id);
      results.add(
          'Concurrent AI + blocked decision survive tab reload (AI first: $aiFirst)');
    }
    // Two actual documents start retries of the same sample from revision 1.
    await _seed(_retrySource());
    final entered = Completer<void>();
    final release = Completer<void>();
    final gate = withHistoryLock(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final retryA = _createRetry(true);
    final retryB = peer.call('create-retry');
    try {
      await _waitForLockRequests('trimatrix.check_protocols_v2', 2);
    } finally {
      release.complete();
      await gate;
    }
    final a = await retryA;
    final b = await retryB;
    _check(
        a.id != b['retryId'] &&
            {a.attemptNumber, b['attemptNumber']}.containsAll([2, 3]),
        'Concurrent retries did not receive distinct IDs and numbers');
    await _assertRetries();
    peer.ready = Completer<void>();
    peer.channel
        .postMessage(jsonEncode({'kind': 'request', 'action': 'reload'}).toJS);
    await peer.ready.future.timeout(const Duration(seconds: 20));
    await peer.call('assert-retries');
    results.add(
        'Concurrent retries of one sample keep unique IDs, attempts 2/3 and both originals after reload');
    await http.post(Uri.base.resolve('/report'),
        body: jsonEncode({'passed': true, 'tests': results}));
  } catch (e, s) {
    await http.post(Uri.base.resolve('/report'),
        body:
            jsonEncode({'passed': false, 'error': '$e\n$s', 'tests': results}));
  } finally {
    SharedPreferencesStorePlatform.instance = originalStore;
    tabB?.close();
    peer.channel.close();
  }
}
