import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:photo_compare/features/print_proofing/print_proofing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test(
      'organization identity stays canonical across roles and parameters remain editable',
      () async {
    const organization = 'org-1';
    const id = 'profile-1';
    const prefix =
        '/storage/v1/object/trimatrix-assets/organizations/$organization/print-profiles/';
    final objects = <String, String>{};
    final rows = <Map<String, dynamic>>[
      {
        'id': 'legacy',
        'organization_id': organization,
        'display_name': 'Legacy',
        'machine_name': 'Press',
        'material_name': 'Paper',
        'ink_set': 'CMYK',
        'source_method': 'quickCamera',
        'status': 'draft',
      }
    ];
    var manager = true;
    final httpClient = MockClient((request) async {
      http.Response json(Object value, [int status = 200]) =>
          http.Response(jsonEncode(value), status,
              headers: {'content-type': 'application/json'}, request: request);
      final path = request.url.path;
      if (path.endsWith('/rpc/can_manage_print_conditions_v1')) {
        return json(manager);
      }
      if (path.endsWith('/rpc/list_print_conditions_v1')) return json(rows);
      if (path.endsWith('/rpc/create_print_condition_draft_v1')) {
        final args = jsonDecode(request.body) as Map;
        expect(args['target_organization'], organization);
        rows.add({
          'id': id,
          'organization_id': organization,
          'display_name': args['target_display_name'],
          'machine_name': args['target_machine_name'],
          'material_name': args['target_material_name'],
          'ink_set': args['target_ink_set'],
          'source_method': args['target_source_method'],
          'measurement_condition': args['target_measurement_condition'],
          'status': 'draft'
        });
        return json(id);
      }
      if (path.startsWith(prefix)) {
        expect(manager, isTrue);
        expect(path.endsWith('/parameters-v1.json'), isTrue);
        if (request.method == 'GET') {
          return objects.containsKey(path)
              ? http.Response.bytes(utf8.encode(objects[path]!), 200)
              : json({
                  'statusCode': '404',
                  'message': 'Object not found',
                  'error': 'not_found'
                }, 404);
        }
        if (request.method == 'POST') {
          objects[path] = RegExp(r'(\{"id":.*\})\r\n--', dotAll: true)
              .firstMatch(request.body)!
              .group(1)!;
          return json({'Key': path});
        }
      }
      throw StateError('Unexpected ${request.method} $path');
    });
    final client = SupabaseClient('https://example.supabase.co', 'test-key',
        httpClient: httpClient);
    addTearDown(client.dispose);
    final service = SupabasePrintConditionService(client);
    const draft = PrintConditionDraft(
        displayName: 'Profile',
        machineName: 'Press',
        materialName: 'Paper',
        inkSet: 'CMYK',
        parameters: PrintConditionParameters(
          method: PrintMethod.offset,
          materialType: PrintMaterialType.coatedPaper,
          channels: {
            PrintInkChannel.k: PrintChannelTargets(
                density100: 1.6,
                densityTolerance: 0.1,
                tvi: {50: 12, 5: 0},
                minimumDot: 2)
          },
          materialWhitePoint: PrintMediaWhitePoint(l: 90, a: 0, b: -2),
          whitePointMeasurementCondition: 'M1',
          paperWhiteness: 120,
          visualWhitePercent: 90,
        ));
    final created =
        await service.createQuickDraft(workspaceId: organization, draft: draft);
    expect(created.parameters.toJson(), draft.parameters.toJson());
    expect(created.mediaWhitePoint, isNull);
    const path = '$prefix$id/parameters-v1.json';
    final stored = jsonDecode(objects[path]!) as Map<String, dynamic>;
    expect(
        stored.keys, unorderedEquals(['id', 'organizationId', 'parameters']));
    // Simulate a sidecar saved by the previous version with inconsistent fields.
    objects[path] = jsonEncode({
      ...stored,
      'displayName': 'Wrong title',
      'machineName': 'Wrong press',
      'materialName': 'Wrong material',
      'inkSet': 'Wrong inks',
    });
    final reopened = SupabasePrintConditionService(client);
    final loaded = await reopened.listConditions(organization);
    expect(loaded.singleWhere((p) => p.id == id).parameters.toJson(),
        draft.parameters.toJson());
    expect(loaded.singleWhere((p) => p.id == 'legacy').parameters.toJson(),
        isEmpty);
    List<String> identity(PrintCondition p) =>
        [p.displayName, p.machineName, p.materialName, p.inkSet];
    expect(identity(loaded.singleWhere((p) => p.id == id)),
        ['Profile', 'Press', 'Paper', 'CMYK']);
    manager = false;
    final readOnly = (await reopened.listConditions(organization))
        .singleWhere((p) => p.id == id);
    expect(identity(readOnly), identity(loaded.singleWhere((p) => p.id == id)));
    manager = true;
    const invalidEdit = PrintConditionDraft(
        displayName: 'Renamed',
        machineName: 'Other press',
        materialName: 'Other paper',
        inkSet: 'Other inks');
    final previous = objects[path];
    await expectLater(
        reopened.updateDraft(
            workspaceId: organization, conditionId: id, draft: invalidEdit),
        throwsStateError);
    expect(objects[path], previous);
    const edited = PrintConditionDraft(
        displayName: 'Profile',
        machineName: 'Press',
        materialName: 'Paper',
        inkSet: 'CMYK',
        parameters: PrintConditionParameters(
            method: PrintMethod.other,
            materialType: PrintMaterialType.other,
            channels: {
              PrintInkChannel.c: PrintChannelTargets(density100: 1.45)
            },
            materialWhitePoint: PrintMediaWhitePoint(l: 92, a: 0, b: -1)));
    await reopened.updateDraft(
        workspaceId: organization, conditionId: id, draft: edited);
    final restored = (await service.listConditions(organization))
        .singleWhere((p) => p.id == id);
    expect(identity(restored), ['Profile', 'Press', 'Paper', 'CMYK']);
    expect(restored.parameters.toJson(), edited.parameters.toJson());
    expect(restored.parameters.channels[PrintInkChannel.k], isNull);
    expect(restored.parameters.visualWhitePercent, isNull);
    expect(restored.parameters.materialWhitePoint!.l, 92);
    expect((jsonDecode(objects[path]!) as Map).keys,
        unorderedEquals(['id', 'organizationId', 'parameters']));
    manager = false;
    expect(
        identity((await service.listConditions(organization))
            .singleWhere((p) => p.id == id)),
        identity(restored));
    await expectLater(
        service.updateDraft(
            workspaceId: organization, conditionId: id, draft: edited),
        throwsStateError);
  });
}
