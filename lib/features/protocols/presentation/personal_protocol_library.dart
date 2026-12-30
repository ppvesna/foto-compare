import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import '../domain/check_protocol.dart';
import '../domain/protocol_cloud_repository.dart';
import '../infrastructure/check_history_service.dart';
import '../infrastructure/personal_protocol_cache.dart';
import '../infrastructure/protocol_bundle.dart';

class PersonalProtocolLibrary extends StatefulWidget {
  final ProtocolCloudRepository? repository;
  final String ownerUserId;
  final ValueChanged<CheckProtocol> onRetry;
  const PersonalProtocolLibrary(
      {super.key,
      required this.repository,
      required this.ownerUserId,
      required this.onRetry});
  @override
  State<PersonalProtocolLibrary> createState() =>
      _PersonalProtocolLibraryState();
}

class _PersonalProtocolLibraryState extends State<PersonalProtocolLibrary> {
  List<CheckProtocol> _checks = [];
  Map<String, int> _conflicts = {};
  Set<String> _cloudIds = {};
  Set<String> _pendingIds = {};
  bool _loading = true;
  bool _archived = false;
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final map = {
      for (final p
          in CheckHistoryService.forScope(ownerUserId: widget.ownerUserId)
              .where((p) => !p.isDraft && !p.isDiscarded))
        p.id: p
    };
    final conflicts = <String, int>{};
    var cloudIds = <String>{};
    final pendingIds = <String>{};
    try {
      for (final p in map.values.toList()) {
        if (p.archiveUploadPending ||
            (p.localSummary && p.cloudLocation.isEmpty)) {
          pendingIds.add(p.id);
          map[p.id] = await PersonalProtocolCache.hydrate(p);
        }
      }
      final repository = widget.repository;
      if (repository is! PersonalProtocolArchive) {
        throw StateError('Подключите Google Drive в настройках хранения.');
      }
      final records = await repository!.listAccessibleProtocols(limit: 1000000);
      for (final record in records) {
        final p = record.protocol;
        if (p.ownerUserId != widget.ownerUserId ||
            p.organizationId.isNotEmpty) {
          continue;
        }
        cloudIds.add(p.id);
        if (record.conflictRevision case final revision?) {
          conflicts[p.id] = revision;
        }
        if (!pendingIds.contains(p.id)) map[p.id] = p;
      }
    } catch (e) {
      _error = e.toString();
    }
    if (!mounted) return;
    setState(() {
      _cloudIds = cloudIds;
      _conflicts = conflicts;
      _pendingIds = pendingIds;
      _checks = map.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      _loading = false;
    });
  }

  Future<void> _action(CheckProtocol p, String action) async {
    if (_busy || _conflicts.containsKey(p.id)) return;
    final repository = widget.repository;
    final archive = repository is PersonalProtocolArchive
        ? repository as PersonalProtocolArchive
        : null;
    if (action == 'retry') {
      Navigator.pop(context);
      widget.onRetry(p);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      switch (action) {
        case 'download':
          final bytes = await PersonalProtocolCache.localBundle(p) ??
              (archive == null
                  ? throw StateError('Архив не найден.')
                  : await archive.downloadBundle(p));
          await FilePicker.saveFile(
              fileName: 'Trimatrix-${p.id}.zip',
              bytes: bytes,
              mimeType: 'application/zip');
        case 'archive':
          if (archive == null) return;
          await archive.setArchived(p, !p.archived);
          final local =
              CheckHistoryService.forScope(ownerUserId: widget.ownerUserId)
                  .where((candidate) => candidate.id == p.id)
                  .firstOrNull;
          if (local != null) {
            await CheckHistoryService.updateProtocol(CheckProtocol.fromJson(
                {...local.toJson(), 'archived': !p.archived}));
          }
        case 'resend':
          if (repository == null) throw StateError('Хранилище не подключено.');
          await PersonalProtocolCache.resend(p, repository);
      }
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _checks.where((p) => p.archived == _archived).toList();
    return Dialog(
        child: SizedBox(
            width: 940,
            height: 640,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                Row(children: [
                  const Expanded(
                      child: Text('Проверки',
                          style: TextStyle(
                              fontSize: 20, fontWeight: FontWeight.bold))),
                  IconButton(
                      onPressed: _busy || _loading ? null : _load,
                      icon: const Icon(Icons.refresh),
                      tooltip: 'Обновить'),
                  IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                      tooltip: 'Закрыть')
                ]),
                Row(children: [
                  ChoiceChip(
                      label: const Text('Рабочие'),
                      selected: !_archived,
                      onSelected: _busy
                          ? null
                          : (_) => setState(() => _archived = false)),
                  const SizedBox(width: 8),
                  ChoiceChip(
                      label: const Text('Архив'),
                      selected: _archived,
                      onSelected: _busy
                          ? null
                          : (_) => setState(() => _archived = true)),
                ]),
                if (_error != null)
                  Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(_error!,
                          style: const TextStyle(color: Colors.red))),
                if (_loading || _busy) const LinearProgressIndicator(),
                Expanded(
                    child: rows.isEmpty
                        ? Center(
                            child: Text(_loading
                                ? 'Загрузка…'
                                : _archived
                                    ? 'Архив пуст'
                                    : 'Проверок пока нет'))
                        : ListView.builder(
                            itemCount: rows.length,
                            itemBuilder: (context, index) {
                              final p = rows[index];
                              final conflict = _conflicts[p.id];
                              final cloud = _cloudIds.contains(p.id);
                              final decision = switch (p.inspectionDecision) {
                                'approved' => 'Допущен',
                                'blocked' => 'Заблокирован',
                                _ => 'Без решения'
                              };
                              return Card(
                                  child: ListTile(
                                title: Text(
                                    '${p.referenceLabel} · образец №${p.sampleNo} · проверка №${p.attemptNumber}'),
                                subtitle: Text(conflict != null
                                    ? 'Конфликт версий в Google Drive · ревизия $conflict\nСкачивание и изменение недоступны до разрешения конфликта.'
                                    : '${p.createdAt.toLocal()}\n${p.executorName.isEmpty ? p.ownerUserId : p.executorName} · $decision\n${_pendingIds.contains(p.id) ? 'На устройстве · изменения не отправлены' : cloud ? 'Google Drive' : 'На устройстве · не отправлено'}${p.aiAnalysisPerformed ? ' · AI-анализ' : ''}'),
                                isThreeLine: true,
                                onTap: conflict != null || p.localSummary
                                    ? null
                                    : () => showDialog<void>(
                                        context: context,
                                        builder: (context) => AlertDialog(
                                                title: const Text(
                                                    'Протокол проверки'),
                                                content: SizedBox(
                                                    width: 740,
                                                    child:
                                                        SingleChildScrollView(
                                                            child:
                                                                SelectableText(
                                                                    _report(
                                                                        p)))),
                                                actions: [
                                                  TextButton(
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                              context),
                                                      child:
                                                          const Text('Закрыть'))
                                                ])),
                                trailing: PopupMenuButton<String>(
                                    key:
                                        ValueKey('personal-check-menu-${p.id}'),
                                    enabled:
                                        conflict == null && !_busy && !_loading,
                                    onSelected: (a) => _action(p, a),
                                    itemBuilder: (_) => [
                                          PopupMenuItem(
                                              value: 'retry',
                                              enabled: !p.localSummary &&
                                                  !p.archived,
                                              child: const Text(
                                                  'Проверить ещё раз')),
                                          PopupMenuItem(
                                              value: 'download',
                                              enabled: p.isExplicitlySaved ||
                                                  (cloud &&
                                                      !_pendingIds
                                                          .contains(p.id)),
                                              child: const Text(
                                                  'Скачать проверку (ZIP)')),
                                          PopupMenuItem(
                                              value: 'archive',
                                              enabled: cloud &&
                                                  !_pendingIds.contains(p.id) &&
                                                  (p.archived ||
                                                      p.inspectionDecision ==
                                                          'approved' ||
                                                      p.inspectionDecision ==
                                                          'blocked'),
                                              child: Text(p.archived
                                                  ? 'Вернуть в работу'
                                                  : 'В архив')),
                                          if (_pendingIds.contains(p.id))
                                            const PopupMenuItem(
                                                value: 'resend',
                                                child:
                                                    Text('Повторить отправку')),
                                        ]),
                              ));
                            })),
              ]),
            )));
  }

  String _report(CheckProtocol p) => ProtocolBundle.report(p);
}
