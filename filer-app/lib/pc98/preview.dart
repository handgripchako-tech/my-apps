import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../fs.dart' show fmtSize, extOf;
import 'io.dart';
import 'sjis.dart';

const _imageExts = ['bmp', 'png', 'jpg', 'jpeg', 'gif', 'webp'];

enum PreviewMode { text, hex, image }

class PreviewPage extends StatefulWidget {
  final String name;
  final Uint8List bytes;
  final PreviewMode? initialMode;

  const PreviewPage(
      {super.key, required this.name, required this.bytes, this.initialMode});

  @override
  State<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<PreviewPage> {
  late PreviewMode mode;
  late Uint8List _bytes = widget.bytes;

  @override
  void initState() {
    super.initState();
    mode = widget.initialMode ?? _guess();
  }

  PreviewMode _guess() {
    final x = extOf(widget.name);
    if (_imageExts.contains(x)) return PreviewMode.image;
    final n = _bytes.length < 2048 ? _bytes.length : 2048;
    var bad = 0;
    for (var i = 0; i < n; i++) {
      final b = _bytes[i];
      if (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0D && b != 0x1A && b != 0x1B) bad++;
    }
    if (n == 0 || bad == 0) return PreviewMode.text;
    return PreviewMode.hex;
  }

  Future<void> _save() async {
    try {
      await saveToDownload(widget.name, _bytes);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Download に保存しました: ${widget.name}')));
      }
    } catch (x) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存できませんでした: $x')));
      }
    }
  }

  static const _mono = TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.3);

  Widget _content() {
    final bytes = _bytes;
    switch (mode) {
      case PreviewMode.image:
        return InteractiveViewer(
          maxScale: 8,
          child: Center(
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.none,
              errorBuilder: (c, e, s) => const Padding(
                padding: EdgeInsets.all(24),
                child: Text('この形式は画像として表示できません'),
              ),
            ),
          ),
        );
      case PreviewMode.text:
        const limit = 256 * 1024;
        final cut = bytes.length > limit;
        final text = sjisDecode(cut ? bytes.sublist(0, limit) : bytes, stopAtEof: true);
        return SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: SelectableText(cut ? '$text\n\n... (先頭256KBのみ表示)' : text, style: _mono),
        );
      case PreviewMode.hex:
        const limit = 64 * 1024;
        final len = bytes.length > limit ? limit : bytes.length;
        final rows = (len + 15) ~/ 16;
        return ListView.builder(
          padding: const EdgeInsets.all(8),
          itemCount: rows + (bytes.length > limit ? 1 : 0),
          itemBuilder: (_, r) {
            if (r == rows) {
              return const Padding(
                padding: EdgeInsets.all(8),
                child: Text('... (先頭64KBのみ表示)'),
              );
            }
            final o = r * 16;
            final end = o + 16 > len ? len : o + 16;
            final hex = StringBuffer();
            final asc = StringBuffer();
            for (var i = o; i < o + 16; i++) {
              if (i < end) {
                hex.write(bytes[i].toRadixString(16).padLeft(2, '0'));
                final b = bytes[i];
                asc.writeCharCode(b >= 0x20 && b < 0x7F ? b : 0x2E);
              } else {
                hex.write('  ');
              }
              hex.write(i == o + 7 ? '  ' : ' ');
            }
            return Text('${o.toRadixString(16).padLeft(6, '0')}  $hex $asc', style: _mono);
          },
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.name, style: const TextStyle(fontSize: 16)),
            Text(fmtSize(_bytes.length), style: const TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          IconButton(tooltip: '保存', icon: const Icon(Icons.save_alt), onPressed: _save),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: SegmentedButton<PreviewMode>(
            segments: const [
              ButtonSegment(value: PreviewMode.text, label: Text('テキスト')),
              ButtonSegment(value: PreviewMode.hex, label: Text('HEX')),
              ButtonSegment(value: PreviewMode.image, label: Text('画像')),
            ],
            selected: {mode},
            onSelectionChanged: (s) => setState(() => mode = s.first),
          ),
        ),
        Expanded(child: _content()),
      ]),
    );
  }
}
