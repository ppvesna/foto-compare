import 'dart:typed_data';

import 'icc_profile_inspector.dart';
import 'print_condition.dart';

class PrintConditionDraft {
  final String displayName;
  final String machineName;
  final String materialName;
  final String inkSet;
  final String measurementCondition;
  final PrintConditionParameters parameters;

  const PrintConditionDraft({
    required this.displayName,
    required this.machineName,
    required this.materialName,
    required this.inkSet,
    this.measurementCondition = 'D50 · 2° · M1',
    this.parameters = const PrintConditionParameters(),
  });

  factory PrintConditionDraft.fromCondition(PrintCondition condition) =>
      PrintConditionDraft(
        displayName: condition.displayName,
        machineName: condition.machineName,
        materialName: condition.materialName,
        inkSet: condition.inkSet,
        measurementCondition: condition.measurementCondition,
        parameters: condition.parameters,
      );

  bool get isValid =>
      displayName.trim().length >= 2 &&
      displayName.trim().length <= 120 &&
      machineName.trim().isNotEmpty &&
      machineName.trim().length <= 120 &&
      materialName.trim().isNotEmpty &&
      materialName.trim().length <= 120 &&
      inkSet.trim().isNotEmpty &&
      inkSet.trim().length <= 80 &&
      parameters.isValid;

  Map<String, dynamic> toJson() => {
        'displayName': displayName.trim(),
        'machineName': machineName.trim(),
        'materialName': materialName.trim(),
        'inkSet': inkSet.trim(),
        'measurementCondition': measurementCondition.trim(),
        'parameters': parameters.toJson(),
      };

  factory PrintConditionDraft.fromJson(Map<String, dynamic> json) =>
      PrintConditionDraft(
        displayName: json['displayName'] as String,
        machineName: json['machineName'] as String,
        materialName: json['materialName'] as String,
        inkSet: json['inkSet'] as String,
        measurementCondition:
            json['measurementCondition'] as String? ?? 'D50 · 2° · M1',
        parameters: PrintConditionParameters.fromJson(
            Map<String, dynamic>.from(json['parameters'] as Map? ?? {})),
      );

  PrintCondition applyTo(PrintCondition original) => PrintCondition(
      id: original.id,
      organizationId: original.organizationId,
      ownerUserId: original.ownerUserId,
      displayName: displayName,
      machineName: machineName,
      materialName: materialName,
      inkSet: inkSet,
      source: original.source,
      status: original.status,
      measurementCondition: measurementCondition,
      parameters: parameters,
      mediaWhitePoint: original.mediaWhitePoint,
      quickEvidence: original.quickEvidence,
      iccEvidence: original.iccEvidence,
      customerVisible: original.customerVisible,
      usedInJobs: original.usedInJobs,
      createdAt: original.createdAt,
      updatedAt: original.updatedAt);
}

abstract interface class PrintConditionService {
  Future<bool> canManageConditions(String workspaceId);

  Future<bool> canAdministerConditions(String workspaceId);

  Future<List<PrintCondition>> listConditions(
    String workspaceId, {
    bool includeArchived = false,
  });

  Future<PrintCondition> createQuickDraft({
    required String workspaceId,
    required PrintConditionDraft draft,
  });

  Future<PrintCondition> createIccDraft({
    required String workspaceId,
    required PrintConditionDraft draft,
    required String fileName,
    required Uint8List bytes,
    required IccProfileInspection inspection,
  });

  Future<PrintCondition> updateDraft({
    required String workspaceId,
    required String conditionId,
    required PrintConditionDraft draft,
  });

  Future<void> archiveCondition(String conditionId);

  Future<void> restoreCondition(String conditionId);

  Future<void> deleteConditionPermanently(String conditionId,
      {String? workspaceId});
}
