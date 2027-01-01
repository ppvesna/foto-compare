import 'package:flutter/material.dart';
import '../domain/enterprise_connection.dart';

class EnterpriseConnectionsPanel extends StatefulWidget {
  final String organizationId;
  final EnterpriseConnectionService service;
  final Future<void> Function() onChanged;
  const EnterpriseConnectionsPanel(
      {super.key,
      required this.organizationId,
      required this.service,
      required this.onChanged});
  @override
  State<EnterpriseConnectionsPanel> createState() =>
      _EnterpriseConnectionsPanelState();
}

class _EnterpriseConnectionsPanelState
    extends State<EnterpriseConnectionsPanel> {
  final _urls = {
    'storage': TextEditingController(),
    'agent': TextEditingController()
  };
  final _secrets = {
    'storage': TextEditingController(),
    'agent': TextEditingController()
  };
  List<EnterpriseConnection> _connections = [];
  bool _busy = true;
  String? _message;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [..._urls.values, ..._secrets.values]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final connections = await widget.service.load(widget.organizationId);
      if (!mounted) return;
      setState(() {
        _connections = connections;
        for (final c in connections) {
          _urls[c.kind]?.text = c.endpoint;
        }
        _busy = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = 'Не удалось загрузить подключения предприятия.';
        });
      }
    }
  }

  Future<void> _run(Future<void> Function() operation, String message) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await operation();
      await _load();
      if (mounted) setState(() => _message = message);
      await widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() => _message = 'Не удалось выполнить действие: $error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Подключения Enterprise',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        const Text(
            'Для подключения нужны адрес Trimatrix Connector и его ключ. Варианты хранения ZIP: отдельная папка в Google Drive владельца организации, Shared Drive или файловый сервер/NAS. Личный Drive сотрудников не используется.'),
        const SizedBox(height: 8),
        for (final kind in ['storage', 'agent']) _editor(kind),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null)
          Padding(
              padding: const EdgeInsets.only(top: 8), child: Text(_message!)),
        const SizedBox(height: 8),
        const Text(
            'Список работ, права, сообщения и компактные карточки проверок остаются в платформе. Смена подключения не переносит старые файлы. Проверка связи с агентом не запускает платную AI-проверку.'),
      ]);
  bool _dirty(String kind, EnterpriseConnection? connection) =>
      _secrets[kind]!.text.isNotEmpty ||
      _urls[kind]!.text.trim() != (connection?.endpoint ?? '');

  Widget _editor(String kind) {
    final matches = _connections.where((c) => c.kind == kind);
    final connection = matches.isEmpty ? null : matches.first;
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(kind == 'storage' ? 'Сервер хранения' : 'AI-агент предприятия',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          Text(connection?.enabled == true
              ? 'Включён для организации'
              : connection?.verified == true
                  ? 'Связь проверена, не включён'
                  : 'Не подключён'),
          TextField(
              controller: _urls[kind],
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              decoration:
                  const InputDecoration(labelText: 'HTTPS-адрес коннектора')),
          TextField(
              controller: _secrets[kind],
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                  labelText: connection == null
                      ? 'Ключ коннектора'
                      : 'Новый ключ (пусто — сохранить прежний)')),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 4, children: [
            OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                          await widget.service.save(widget.organizationId,
                              kind: kind,
                              endpoint: _urls[kind]!.text,
                              secret: _secrets[kind]!.text);
                          _secrets[kind]!.clear();
                        }, 'Настройки сохранены. Проверьте связь перед включением.'),
                child: const Text('Сохранить')),
            OutlinedButton(
                onPressed: _busy ||
                        connection == null ||
                        _dirty(kind, connection)
                    ? null
                    : () => _run(
                        () =>
                            widget.service.verify(widget.organizationId, kind),
                        'Связь проверена.'),
                child: const Text('Проверить связь')),
            OutlinedButton(
                onPressed: _busy ||
                        connection?.verified != true ||
                        _dirty(kind, connection)
                    ? null
                    : () => _run(
                        () => widget.service.save(widget.organizationId,
                            kind: kind,
                            endpoint: connection!.endpoint,
                            enabled: !connection.enabled),
                        connection?.enabled == true
                            ? 'Подключение выключено.'
                            : 'Подключение включено для организации.'),
                child: Text(
                    connection?.enabled == true ? 'Выключить' : 'Включить')),
          ]),
        ]));
  }
}
