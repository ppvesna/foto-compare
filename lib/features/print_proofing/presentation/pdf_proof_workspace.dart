import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'pdf_source_view.dart';

/// Separate presentation mode. It receives no inspection or storage services.
class PdfProofWorkspace extends StatefulWidget {
  final String fileName;
  final Uint8List bytes;
  final String? profileName;
  final VoidCallback onChooseProfile;
  final VoidCallback onExit;

  const PdfProofWorkspace({
    super.key,
    required this.fileName,
    required this.bytes,
    required this.profileName,
    required this.onChooseProfile,
    required this.onExit,
  });

  @override
  State<PdfProofWorkspace> createState() => _PdfProofWorkspaceState();
}

class _PdfProofWorkspaceState extends State<PdfProofWorkspace> {
  bool _withProfile = true;

  Widget _pane(String title, Widget content) => Expanded(
        child: Card(
          margin: const EdgeInsets.all(4),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(title,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
              Expanded(child: content),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Column(
        key: const ValueKey('pdf-proof-workspace'),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                key: const ValueKey('pdf-proof-exit'),
                onPressed: widget.onExit,
                icon: const Icon(Icons.arrow_back),
                label: const Text('К обычному сравнению'),
              ),
              Text('Цветопроба PDF · ${widget.fileName}'),
              TextButton(
                onPressed: widget.onChooseProfile,
                child: Text('Профиль: ${widget.profileName ?? "Не выбран"}'),
              ),
              FilterChip(
                key: const ValueKey('pdf-proof-toggle'),
                selected: _withProfile,
                label:
                    Text(_withProfile ? 'Профиль включён' : 'Профиль выключен'),
                onSelected: (value) => setState(() => _withProfile = value),
              ),
            ],
          ),
          const Text('Обычное сравнение недоступно в режиме цветопробы.'),
          Expanded(
            child: LayoutBuilder(builder: (context, constraints) {
              final panes = [
                _pane('Исходный PDF', PdfSourceView(bytes: widget.bytes)),
                _pane(
                  _withProfile ? 'Цветопроба' : 'Исходный PDF · без профиля',
                  _withProfile
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text('Цветопроба не рассчитана',
                                    textAlign: TextAlign.center,
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold)),
                                if (widget.profileName == null)
                                  const Text('Выберите профиль печати.',
                                      textAlign: TextAlign.center),
                                const Text('ICC-рендеринг пока не реализован.',
                                    textAlign: TextAlign.center),
                              ],
                            ),
                          ),
                        )
                      : PdfSourceView(bytes: widget.bytes),
                ),
              ];
              return constraints.maxWidth < 650
                  ? Column(children: panes)
                  : Row(children: panes);
            }),
          ),
        ],
      );
}
