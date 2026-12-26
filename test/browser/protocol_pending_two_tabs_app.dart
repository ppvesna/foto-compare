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
  Future<void> call(String action) async {
    final id = ++_next;
    final done = Completer<Map<String, dynamic>>();
    _requests[id] = done;
    channel.postMessage(
        jsonEncode({'kind': 'request', 'id': id, 'action': action}).toJS);
    await done.future.timeout(const Duration(seconds: 20));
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
