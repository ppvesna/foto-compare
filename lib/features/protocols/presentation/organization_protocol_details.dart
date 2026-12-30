import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../domain/check_protocol.dart';
import '../infrastructure/protocol_bundle.dart';

/// Loads one protocol only when its history entry is opened. ZIP bytes stay
/// in this view and are never written back to the cloud index.
class OrganizationProtocolDetails extends StatefulWidget {
  final Future<({CheckProtocol protocol, Uint8List? zip})> Function() load;
  final Widget Function(CheckProtocol)? summaryBuilder;

  const OrganizationProtocolDetails({
    super.key,
    required this.load,
    this.summaryBuilder,
  });

  @override
  State<OrganizationProtocolDetails> createState() =>
      _OrganizationProtocolDetailsState();
}

class _OrganizationProtocolDetailsState
    extends State<OrganizationProtocolDetails> {
  late Future<({CheckProtocol protocol, Uint8List? zip})> _details =
      widget.load();
  bool _downloading = false;
  String? _downloadError;

  Future<void> _download(CheckProtocol protocol, Uint8List zip) async {
    setState(() {
      _downloading = true;
      _downloadError = null;
    });
    try {
      await FilePicker.saveFile(
        fileName: 'Trimatrix-${protocol.id}.zip',
        bytes: zip,
        mimeType: 'application/zip',
      );
    } catch (error) {
      if (mounted) setState(() => _downloadError = 'ZIP не скачан: $error');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: _details,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Загрузка протокола…'),
            );
          }
          if (snapshot.hasError) {
            return Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Не удалось открыть протокол: архив недоступен.'),
                  TextButton(
                    onPressed: () {
                      final details = widget.load();
                      setState(() {
                        _details = details;
                      });
                    },
                    child: const Text('Повторить'),
                  ),
                ],
              ),
            );
          }
          final data = snapshot.requireData;
          final protocol = data.protocol;
          final zip = data.zip;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.summaryBuilder != null)
                widget.summaryBuilder!(protocol)
              else if (zip == null &&
                  protocol.stages.isEmpty &&
                  protocol.archiveState.isNotEmpty)
                const Text('Сохранена только карточка проверки. Архива нет.')
              else
                SelectableText(ProtocolBundle.report(protocol)),
              Wrap(
                children: [
                  if (widget.summaryBuilder != null)
                    TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('Протокол проверки'),
                          content: SingleChildScrollView(
                            child:
                                SelectableText(ProtocolBundle.report(protocol)),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('Закрыть'),
                            ),
                          ],
                        ),
                      ),
                      child: const Text('Полный протокол'),
                    ),
                  if (zip != null)
                    TextButton.icon(
                      onPressed:
                          _downloading ? null : () => _download(protocol, zip),
                      icon: const Icon(Icons.download),
                      label: const Text('Скачать ZIP'),
                    ),
                ],
              ),
              if (_downloadError != null) Text(_downloadError!),
            ],
          );
        },
      );
}
