import 'dart:typed_data';

import 'package:flutter/material.dart';

class PdfSourceView extends StatelessWidget {
  final Uint8List bytes;
  const PdfSourceView({super.key, required this.bytes});

  @override
  Widget build(BuildContext context) => const Center(
        child: Text(
          'Просмотр PDF на этой платформе пока не подключён.',
          textAlign: TextAlign.center,
        ),
      );
}
