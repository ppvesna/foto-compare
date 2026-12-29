import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:photo_compare/features/print_proofing/print_proofing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('personal drafts and ICC survive reopening and stay account-private',
      () async {
    SharedPreferences.setMockInitialValues({});
    final objects = <String, String>{};
    String? activeAccount;
    final httpClient = MockClient((request) async {
      http.Response json(Object value, [int status = 200]) =>
          http.Response(jsonEncode(value), status,
              headers: {'content-type': 'application/json'});
      final path = request.url.path;
      if (path == '/auth/v1/token') {
        final account =
            (jsonDecode(request.body) as Map)['email'] == 'a@example.com'
                ? 'account-a'
                : 'account-b';
        activeAccount = account;
        final token = '${base64Url.encode(utf8.encode('{}'))}.'
            '${base64Url.encode(utf8.encode(jsonEncode({
              'sub': account,
              'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
            })))}.test';
        return json({
          'access_token': token,
          'refresh_token': 'test-refresh',
          'token_type': 'bearer',
          'expires_in': 3600,
          'user': {
            'id': account,
            'aud': 'authenticated',
            'role': 'authenticated',
            'email': '$account@example.com',
            'created_at': '2026-11-21T00:00:00Z',
          },
        });
      }
      const objectRoot = '/storage/v1/object/trimatrix-assets';
      if (path == '/storage/v1/object/list/trimatrix-assets') {
        final prefix = (jsonDecode(request.body) as Map)['prefix'] as String;
        expect(prefix, 'users/$activeAccount/print-profiles-v1');
        return json(objects.keys
            .where((key) => key.startsWith('$prefix/'))
            .map((key) => {'name': key.split('/').last})
            .toList());
      }
      if (path == objectRoot && request.method == 'DELETE') {
        for (final key
            in (jsonDecode(request.body) as Map)['prefixes'] as List) {
          expect(key, startsWith('users/$activeAccount/'));
          objects.remove(key);
        }
        return json([]);
      }
      if (path.startsWith('$objectRoot/')) {
        final key = path.substring(objectRoot.length + 1);
        expect(key, startsWith('users/$activeAccount/print-profiles-v1/'));
        if (request.method == 'GET') {
          return objects.containsKey(key)
              ? http.Response.bytes(utf8.encode(objects[key]!), 200)
              : json({'message': 'Object not found'}, 404);
        }
        if (request.method == 'POST' || request.method == 'PUT') {
          final record = RegExp(r'(\{"id":.*\})\r\n--', dotAll: true)
              .firstMatch(request.body)
              ?.group(1);
          expect(record, isNotNull);
          if (request.method == 'PUT') expect(objects.containsKey(key), isTrue);
          objects[key] = record!;
          return json({'Key': key});
        }
      }
      throw StateError('Unexpected ${request.method} $path');
    });
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-key',
      httpClient: httpClient,
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
    addTearDown(() => Supabase.instance.dispose());
    final client = Supabase.instance.client;
    Future<void> signIn(String account) => client.auth.signInWithPassword(
        email: '$account@example.com', password: 'test-only');
    const draft = PrintConditionDraft(
        displayName: 'Press A',
        machineName: 'Press',
        materialName: 'Film',
        inkSet: 'CMYK');
    await signIn('a');
    final a = PersonalPrintConditionService(client, ownerUserId: 'account-a');
    final quick =
        await a.createQuickDraft(workspaceId: 'account-a', draft: draft);
    expect(quick.organizationId, isNull);
    expect(quick.ownerUserId, 'account-a');
    expect(quick.status, PrintConditionStatus.draft);
    final icc = Uint8List(132);
    ByteData.sublistView(icc).setUint32(0, icc.length);
    icc.setRange(12, 24, ascii.encode('prtrCMYKLab '));
    icc.setRange(36, 40, ascii.encode('acsp'));
    final imported = await a.createIccDraft(
        workspaceId: 'account-a',
        draft: draft,
        fileName: 'press.icc',
        bytes: icc,
        inspection: IccProfileInspector.inspect(icc, fileName: 'press.icc'));
    expect(imported.id, isNot(quick.id));
    expect(imported.iccEvidence?.fileName, 'press.icc');
    expect(objects.length, 2);
    expect(
        jsonDecode(objects.values.singleWhere((v) => v.contains('iccBytes')))[
            'iccBytes'],
        base64Encode(icc));
    final reloaded =
        PersonalPrintConditionService(client, ownerUserId: 'account-a');
    expect((await reloaded.listConditions('account-a')).map((p) => p.id),
        unorderedEquals([quick.id, imported.id]));
    const updatedDraft = PrintConditionDraft(
        displayName: 'Press A updated',
        machineName: 'Press',
        materialName: 'Film',
        inkSet: 'CMYK',
        parameters: PrintConditionParameters(
          method: PrintMethod.flexo,
          materialType: PrintMaterialType.film,
          channels: {
            PrintInkChannel.c: PrintChannelTargets(
                density100: 1.35,
                densityTolerance: 0.1,
                tvi: {95: 2, 75: 8, 50: 12, 25: 5, 5: 0},
                tviTolerance: 3,
                minimumDot: 2)
          },
          materialWhitePoint: PrintMediaWhitePoint(l: 91, a: -1, b: 0),
          whitePointMeasurementCondition: 'D50 · M1',
          paperWhiteness: 110,
          visualWhitePercent: 93,
        ));
    await reloaded.updateDraft(
        workspaceId: 'account-a',
        conditionId: imported.id,
        draft: updatedDraft);
    final reopened =
        PersonalPrintConditionService(client, ownerUserId: 'account-a');
    final saved = (await reopened.listConditions('account-a'))
        .singleWhere((p) => p.id == imported.id);
    expect(saved.parameters.toJson(), updatedDraft.parameters.toJson());
    expect(saved.displayName, updatedDraft.displayName);
    expect(saved.mediaWhitePoint, isNull);
    expect(saved.iccEvidence?.fileName, 'press.icc');
    expect(
        jsonDecode(objects.values.singleWhere((v) => v.contains('iccBytes')))[
            'iccBytes'],
        base64Encode(icc));
    // Clearing the form must replace the optional values, not merge them back.
    await reopened.updateDraft(
        workspaceId: 'account-a', conditionId: imported.id, draft: draft);
    final cleared = (await reloaded.listConditions('account-a'))
        .singleWhere((p) => p.id == imported.id);
    expect(cleared.parameters.channels, isEmpty);
    expect(cleared.parameters.paperWhiteness, isNull);
    expect(cleared.parameters.visualWhitePercent, isNull);
    expect(cleared.parameters.materialWhitePoint, isNull);
    expect(cleared.iccEvidence?.fileName, 'press.icc');
    await expectLater(
        reloaded.deleteConditionPermanently(quick.id), throwsStateError);
    await reloaded.archiveCondition(quick.id);
    expect((await reloaded.listConditions('account-a')).single.id, imported.id);
    await reloaded.restoreCondition(quick.id);
    expect(await reloaded.listConditions('account-a'), hasLength(2));
    await signIn('b');
    final b = PersonalPrintConditionService(client, ownerUserId: 'account-b');
    expect(await b.listConditions('account-b'), isEmpty);
    await expectLater(a.listConditions('account-a'), throwsStateError);
    await expectLater(b.listConditions('account-a'), throwsStateError);
    await signIn('a');
    await reloaded.archiveCondition(quick.id);
    await reloaded.deleteConditionPermanently(quick.id);
    expect((await reloaded.listConditions('account-a')).single.id, imported.id);
  });
}
