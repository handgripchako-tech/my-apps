import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'fs.dart';
import 'ui.dart';

/// 画像ビューア（左右にスワイプで前後の画像へ）
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({super.key, required this.fs, required this.items, required this.index});
  final Fs fs;
  final List<FEntry> items;
  final int index;
  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  late final PageController _pc = PageController(initialPage: widget.index);
  late int _cur = widget.index;

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  Widget _img(FEntry e) {
    Widget w;
    final fs = widget.fs;
    if (fs is ServerFs) {
      w = Image.network(
        fs.urlFor(e.path),
        fit: BoxFit.contain,
        loadingBuilder: (c, child, p) => p == null
            ? child
            : const Center(child: Text('読み込み中…', style: TextStyle(color: kMut, fontSize: 16))),
        errorBuilder: (c, err, st) => const Center(child: Text('表示できません', style: TextStyle(color: kRed, fontSize: 16))),
      );
    } else {
      w = Image.file(
        File(e.path),
        fit: BoxFit.contain,
        errorBuilder: (c, err, st) => const Center(child: Text('表示できません', style: TextStyle(color: kRed, fontSize: 16))),
      );
    }
    return InteractiveViewer(minScale: 1, maxScale: 6, child: Center(child: w));
  }

  @override
  Widget build(BuildContext context) {
    final cur = widget.items[_cur];
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: BarIcon(Icons.arrow_back, onTap: () => Navigator.pop(context)),
              title: Text(cur.name),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Text('${_cur + 1}/${widget.items.length}',
                      style: const TextStyle(color: Colors.black, fontSize: 15, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            Expanded(
              child: PageView.builder(
                controller: _pc,
                itemCount: widget.items.length,
                onPageChanged: (i) => setState(() => _cur = i),
                itemBuilder: (c, i) => _img(widget.items[i]),
              ),
            ),
            Container(
              width: double.infinity,
              color: const Color(0xFF111111),
              padding: const EdgeInsets.all(8),
              child: Text('${fmtSize(cur.size)}   ${fmtDate(cur.mtime)}',
                  style: const TextStyle(color: kMut, fontSize: 13)),
            ),
          ],
        ),
      ),
    );
  }
}

/// テキストビューア（2MBまで）
class TextViewerPage extends StatefulWidget {
  const TextViewerPage({super.key, required this.fs, required this.entry});
  final Fs fs;
  final FEntry entry;
  @override
  State<TextViewerPage> createState() => _TextViewerPageState();
}

class _TextViewerPageState extends State<TextViewerPage> {
  String? _text;
  String? _err;
  double _fs = 14;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      List<int> bytes;
      final fs = widget.fs;
      if (fs is ServerFs) {
        final r = await http.get(Uri.parse(fs.urlFor(widget.entry.path))).timeout(const Duration(seconds: 20));
        if (r.statusCode != 200) throw FsError('読み込めません (${r.statusCode})');
        bytes = r.bodyBytes;
      } else {
        bytes = await File(widget.entry.path).readAsBytes();
      }
      if (bytes.length > 2 * 1024 * 1024) bytes = bytes.sublist(0, 2 * 1024 * 1024);
      final t = utf8.decode(bytes, allowMalformed: true);
      if (mounted) setState(() => _text = t);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: BarIcon(Icons.arrow_back, onTap: () => Navigator.pop(context)),
              title: Text(widget.entry.name),
              actions: [
                BarIcon(Icons.text_decrease, onTap: () => setState(() => _fs = (_fs - 2).clamp(9.0, 30.0).toDouble())),
                BarIcon(Icons.text_increase, onTap: () => setState(() => _fs = (_fs + 2).clamp(9.0, 30.0).toDouble())),
              ],
            ),
            Expanded(
              child: _err != null
                  ? Center(child: Text(_err!, style: const TextStyle(color: kRed, fontSize: 15)))
                  : _text == null
                      ? const Center(child: Text('読み込み中…', style: TextStyle(color: kMut, fontSize: 16)))
                      : Scrollbar(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(10),
                            child: SelectableText(_text!,
                                style: TextStyle(color: kTxt, fontSize: _fs, height: 1.35, fontFamily: kMono)),
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
