import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:pdfx/pdfx.dart';
import '../src/rust/api/server.dart' as server_api;
import '../src/rust/api/storage.dart' as storage_api;
import '../src/rust/api/transfers.dart' as transfer_api;
import '../src/rust/api/types.dart';
import '../state/providers.dart';
import '../theme/design_tokens.dart';
import 'shimmer_skeleton.dart';

/// Inbuilt rich preview modal supporting:
/// - Video & Audio (127.0.0.1 HTTP Range streaming via libmpv/media_kit)
/// - PDF (pdfx with page navigation)
/// - PPTX presentations, XLSX/CSV spreadsheets, DOCX & text/code documents
/// - Interactive zoomable Images
class EntryPreviewModal extends StatefulWidget {
  const EntryPreviewModal({super.key, required this.entry});

  final DriveEntryDto entry;

  @override
  State<EntryPreviewModal> createState() => _EntryPreviewModalState();
}

class _EntryPreviewModalState extends State<EntryPreviewModal> {
  String? _streamUrl;
  String? _error;
  Player? _player;
  VideoController? _videoController;
  StreamSubscription<String>? _playerErrSub;
  PdfController? _pdfController;
  int _pdfPage = 1;
  int _pdfTotalPages = 0;

  DocumentPreviewDto? _docPreview;
  int _slideIndex = 0;
  int _sheetIndex = 0;

  String get _lowerName => widget.entry.name.toLowerCase();
  String get _lowerMime => widget.entry.mimeType.toLowerCase();

  bool get _isImage =>
      _lowerMime.startsWith('image/') ||
      _lowerName.endsWith('.png') ||
      _lowerName.endsWith('.jpg') ||
      _lowerName.endsWith('.jpeg') ||
      _lowerName.endsWith('.webp') ||
      _lowerName.endsWith('.gif') ||
      _lowerName.endsWith('.bmp');

  bool get _isPdf =>
      _lowerMime == 'application/pdf' || _lowerName.endsWith('.pdf');

  bool get _isVideo =>
      _lowerMime.startsWith('video/') ||
      _lowerName.endsWith('.mp4') ||
      _lowerName.endsWith('.mkv') ||
      _lowerName.endsWith('.mov') ||
      _lowerName.endsWith('.webm') ||
      _lowerName.endsWith('.avi') ||
      _lowerName.endsWith('.wmv') ||
      _lowerName.endsWith('.m4v') ||
      _lowerName.endsWith('.flv') ||
      _lowerName.endsWith('.ts') ||
      _lowerName.endsWith('.3gp');

  bool get _isAudio =>
      _lowerMime.startsWith('audio/') ||
      _lowerName.endsWith('.mp3') ||
      _lowerName.endsWith('.m4a') ||
      _lowerName.endsWith('.aac') ||
      _lowerName.endsWith('.flac') ||
      _lowerName.endsWith('.wav') ||
      _lowerName.endsWith('.ogg') ||
      _lowerName.endsWith('.opus');

  bool get _isDocumentOrSpreadsheet =>
      _lowerName.endsWith('.pptx') ||
      _lowerName.endsWith('.xlsx') ||
      _lowerName.endsWith('.docx') ||
      _lowerName.endsWith('.csv') ||
      _lowerName.endsWith('.tsv') ||
      _lowerMime.startsWith('text/') ||
      _lowerName.endsWith('.txt') ||
      _lowerName.endsWith('.md') ||
      _lowerName.endsWith('.json') ||
      _lowerName.endsWith('.xml') ||
      _lowerName.endsWith('.log') ||
      _lowerName.endsWith('.yaml') ||
      _lowerName.endsWith('.yml') ||
      _lowerName.endsWith('.dart') ||
      _lowerName.endsWith('.rs') ||
      _lowerName.endsWith('.py') ||
      _lowerName.endsWith('.js') ||
      _lowerName.endsWith('.ts') ||
      _lowerName.endsWith('.html') ||
      _lowerName.endsWith('.css') ||
      _lowerName.endsWith('.sql') ||
      _lowerName.endsWith('.ini') ||
      _lowerName.endsWith('.toml');

  @override
  void initState() {
    super.initState();
    _initPreview();
  }

  Future<void> _initPreview() async {
    try {
      if (_isDocumentOrSpreadsheet) {
        final preview =
            await storage_api.extractDocumentPreview(entryId: widget.entry.id);
        if (!mounted) return;
        setState(() {
          _docPreview = preview;
          _streamUrl = 'doc://ready';
        });
        return;
      }

      final url = await server_api.getMediaStreamUrl(entryId: widget.entry.id);
      if (!mounted) return;

      if (_isVideo || _isAudio) {
        final player = Player();
        final controller = VideoController(player);
        _playerErrSub = player.stream.error.listen((err) {
          if (err.isNotEmpty && mounted) {
            setState(() => _error = 'Playback error: $err');
          }
        });
        await player.open(Media(url), play: true);
        _player = player;
        _videoController = controller;
      } else if (_isPdf) {
        final resp = await http.get(Uri.parse(url));
        if (resp.statusCode != 200) {
          throw Exception('PDF stream returned HTTP ${resp.statusCode}');
        }
        final docFuture = PdfDocument.openData(resp.bodyBytes);
        final doc = await docFuture;
        if (!mounted) return;
        _pdfTotalPages = doc.pagesCount;
        _pdfController = PdfController(document: Future.value(doc));
      }

      if (mounted) {
        setState(() => _streamUrl = url);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString());
      }
    }
  }

  Future<void> _downloadThisFile() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose download folder for ${widget.entry.name}',
    );
    if (dir == null || dir.isEmpty) return;
    await transfer_api.enqueueDownloads(
        entryIds: [widget.entry.id], destDir: dir);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Queued download of "${widget.entry.name}" to $dir')),
      );
    }
  }

  @override
  void dispose() {
    _playerErrSub?.cancel();
    _player?.dispose();
    _pdfController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = Theme.of(context).extension<TeleVaultPalette>()!;

    return Dialog(
      backgroundColor: pal.cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TeleVaultTokens.radiusLg),
        side: BorderSide(color: pal.cardStroke),
      ),
      child: SizedBox(
        width: 960,
        height: 640,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: TeleVaultTokens.space16,
                vertical: TeleVaultTokens.space12,
              ),
              child: Row(
                children: [
                  Icon(Icons.preview_outlined, color: pal.brandPrimary),
                  const SizedBox(width: TeleVaultTokens.space8),
                  Expanded(
                    child: Text(
                      widget.entry.name,
                      style: TeleVaultTokens.titleMedium
                          .copyWith(color: pal.textPrimary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    formatBytes(widget.entry.sizeBytes),
                    style: TeleVaultTokens.caption
                        .copyWith(color: pal.textSecondary),
                  ),
                  const SizedBox(width: TeleVaultTokens.space12),
                  OutlinedButton.icon(
                    onPressed: _downloadThisFile,
                    icon: const Icon(Icons.download_outlined, size: 16),
                    label: const Text('Download'),
                  ),
                  const SizedBox(width: TeleVaultTokens.space8),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: pal.divider),
            Expanded(
              child: AnimatedSwitcher(
                duration: TeleVaultTokens.durationNormal,
                child: _buildBody(pal),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(TeleVaultPalette pal) {
    if (_error != null) {
      return Center(
        key: const ValueKey('error'),
        child: Padding(
          padding: const EdgeInsets.all(TeleVaultTokens.space24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 42, color: pal.danger),
              const SizedBox(height: TeleVaultTokens.space12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TeleVaultTokens.bodyMedium.copyWith(color: pal.danger),
              ),
              const SizedBox(height: TeleVaultTokens.space16),
              FilledButton.icon(
                onPressed: _downloadThisFile,
                icon: const Icon(Icons.download_outlined),
                label: const Text('Download to Computer Instead'),
              ),
            ],
          ),
        ),
      );
    }

    if (_streamUrl == null) {
      return const Padding(
        key: ValueKey('loading'),
        padding: EdgeInsets.all(TeleVaultTokens.space24),
        child: ShimmerBox(height: double.infinity),
      );
    }

    if (_isImage) {
      return InteractiveViewer(
        key: const ValueKey('image'),
        minScale: 0.25,
        maxScale: 5.0,
        child: Center(
          child: Image.network(
            _streamUrl!,
            fit: BoxFit.contain,
            loadingBuilder: (_, child, progress) {
              if (progress == null) return child;
              return const Padding(
                padding: EdgeInsets.all(TeleVaultTokens.space24),
                child: ShimmerBox(height: 360, width: 480),
              );
            },
          ),
        ),
      );
    }

    if (_isPdf && _pdfController != null) {
      return Column(
        key: const ValueKey('pdf'),
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            color: pal.navSurface,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Previous page',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () {
                    _pdfController!.previousPage(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                    );
                  },
                ),
                Text(
                  'Page $_pdfPage / ${_pdfTotalPages == 0 ? "?" : _pdfTotalPages}',
                  style: TeleVaultTokens.caption
                      .copyWith(color: pal.textPrimary),
                ),
                IconButton(
                  tooltip: 'Next page',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: () {
                    _pdfController!.nextPage(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                    );
                  },
                ),
                const Spacer(),
                Text(
                  'Scroll to browse · Pinch/Ctrl+wheel to zoom',
                  style:
                      TeleVaultTokens.caption.copyWith(color: pal.textMuted),
                ),
              ],
            ),
          ),
          Expanded(
            child: PdfView(
              controller: _pdfController!,
              scrollDirection: Axis.vertical,
              pageSnapping: false,
              onPageChanged: (page) {
                if (mounted) setState(() => _pdfPage = page);
              },
            ),
          ),
        ],
      );
    }

    if ((_isVideo || _isAudio) && _videoController != null) {
      return Padding(
        key: const ValueKey('video'),
        padding: const EdgeInsets.all(TeleVaultTokens.space12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusMd),
          child: Container(
            color: Colors.black,
            child: Stack(
              children: [
                Video(
                  controller: _videoController!,
                  controls: MaterialDesktopVideoControls,
                ),
                if (_isAudio)
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.audiotrack_rounded,
                            size: 64, color: pal.brandPrimary),
                        const SizedBox(height: 12),
                        Text(
                          widget.entry.name,
                          style: TeleVaultTokens.titleMedium
                              .copyWith(color: Colors.white),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    if (_docPreview != null) {
      return _buildDocumentPreview(_docPreview!, pal);
    }

    return Center(
      key: const ValueKey('metadata'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.insert_drive_file_outlined,
              size: 54, color: pal.textSecondary),
          const SizedBox(height: TeleVaultTokens.space12),
          Text(
            'MIME: ${widget.entry.mimeType}',
            style: TeleVaultTokens.bodyMedium.copyWith(color: pal.textPrimary),
          ),
          const SizedBox(height: TeleVaultTokens.space8),
          Text(
            'No inline renderer for this binary format. Use Download to open locally.',
            style:
                TeleVaultTokens.caption.copyWith(color: pal.textSecondary),
          ),
          const SizedBox(height: TeleVaultTokens.space16),
          FilledButton.icon(
            onPressed: _downloadThisFile,
            icon: const Icon(Icons.download_outlined),
            label: const Text('Download File'),
          ),
        ],
      ),
    );
  }

  Widget _buildDocumentPreview(DocumentPreviewDto doc, TeleVaultPalette pal) {
    if (doc.kind == 'pptx') {
      if (doc.slides.isEmpty) {
        return Center(
          child: Text('Presentation contains no extractable text slides.',
              style: TeleVaultTokens.bodyMedium
                  .copyWith(color: pal.textSecondary)),
        );
      }
      final idx = _slideIndex.clamp(0, doc.slides.length - 1);
      final slide = doc.slides[idx];
      return Row(
        key: const ValueKey('pptx'),
        children: [
          // Left Slide Outline Rail
          Container(
            width: 220,
            decoration: BoxDecoration(
              color: pal.navSurface,
              border: Border(right: BorderSide(color: pal.divider)),
            ),
            child: ListView.builder(
              padding: const EdgeInsets.all(8),
              itemCount: doc.slides.length,
              itemBuilder: (ctx, i) {
                final s = doc.slides[i];
                final active = i == idx;
                return Card(
                  color: active
                      ? pal.brandPrimary.withValues(alpha: 0.14)
                      : pal.cardSurface,
                  child: ListTile(
                    dense: true,
                    onTap: () => setState(() => _slideIndex = i),
                    leading: CircleAvatar(
                      radius: 12,
                      backgroundColor:
                          active ? pal.brandPrimary : pal.navSurface,
                      child: Text(
                        '${s.slideNumber}',
                        style: TextStyle(
                          fontSize: 11,
                          color: active ? Colors.white : pal.textPrimary,
                        ),
                      ),
                    ),
                    title: Text(
                      s.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TeleVaultTokens.caption
                          .copyWith(color: pal.textPrimary),
                    ),
                  ),
                );
              },
            ),
          ),
          // Active Slide Stage
          Expanded(
            child: Column(
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      Text(
                        'Slide ${idx + 1} of ${doc.slides.length}',
                        style: TeleVaultTokens.caption
                            .copyWith(color: pal.textSecondary),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Previous slide',
                        onPressed: idx > 0
                            ? () => setState(() => _slideIndex = idx - 1)
                            : null,
                        icon: const Icon(Icons.chevron_left),
                      ),
                      IconButton(
                        tooltip: 'Next slide',
                        onPressed: idx < doc.slides.length - 1
                            ? () => setState(() => _slideIndex = idx + 1)
                            : null,
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                    child: Card(
                      elevation: 2,
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: ListView(
                          children: [
                            Text(
                              slide.title,
                              style: TeleVaultTokens.displayLarge
                                  .copyWith(color: pal.textPrimary),
                            ),
                            const SizedBox(height: 16),
                            Divider(color: pal.divider),
                            const SizedBox(height: 12),
                            for (final b in slide.bullets)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('•  ',
                                        style: TeleVaultTokens.titleMedium
                                            .copyWith(
                                                color: pal.brandPrimary)),
                                    Expanded(
                                      child: SelectableText(
                                        b,
                                        style: TeleVaultTokens.bodyMedium
                                            .copyWith(
                                          fontSize: 15,
                                          color: pal.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            if (slide.notes != null) ...[
                              const SizedBox(height: 20),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: pal.navSurface,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Speaker Notes:\n${slide.notes}',
                                  style: TeleVaultTokens.caption
                                      .copyWith(color: pal.textSecondary),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (doc.kind == 'xlsx') {
      if (doc.sheets.isEmpty) {
        return Center(
          child: Text('Spreadsheet contains no sheets.',
              style: TeleVaultTokens.bodyMedium
                  .copyWith(color: pal.textSecondary)),
        );
      }
      final idx = _sheetIndex.clamp(0, doc.sheets.length - 1);
      final sheet = doc.sheets[idx];
      final colCount = sheet.rows.isEmpty
          ? 0
          : sheet.rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);

      return Column(
        key: const ValueKey('xlsx'),
        children: [
          Expanded(
            child: sheet.rows.isEmpty || colCount == 0
                ? Center(
                    child: Text('Sheet "${sheet.name}" is empty.',
                        style: TeleVaultTokens.bodyMedium
                            .copyWith(color: pal.textSecondary)),
                  )
                : Scrollbar(
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.vertical,
                        child: DataTable(
                          headingRowHeight: 34,
                          dataRowMinHeight: 30,
                          dataRowMaxHeight: 48,
                          columnSpacing: 18,
                          border: TableBorder.all(
                              color: pal.divider, width: 0.75),
                          columns: [
                            const DataColumn(label: Text('#')),
                            for (int c = 0; c < colCount; c++)
                              DataColumn(label: Text(_excelColLabel(c))),
                          ],
                          rows: [
                            for (int r = 0; r < sheet.rows.length; r++)
                              DataRow(
                                cells: [
                                  DataCell(Text('${r + 1}',
                                      style: TeleVaultTokens.caption
                                          .copyWith(color: pal.textMuted))),
                                  for (int c = 0; c < colCount; c++)
                                    DataCell(
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                            maxWidth: 260),
                                        child: SelectableText(
                                          c < sheet.rows[r].length
                                              ? sheet.rows[r][c]
                                              : '',
                                          style: TeleVaultTokens.caption
                                              .copyWith(
                                            color: pal.textPrimary,
                                            fontWeight: r == 0
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
          // Bottom Sheet Tabs
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: pal.navSurface,
              border: Border(top: BorderSide(color: pal.divider)),
            ),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: doc.sheets.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (ctx, i) {
                final active = i == idx;
                return ChoiceChip(
                  label: Text(doc.sheets[i].name),
                  selected: active,
                  onSelected: (_) => setState(() => _sheetIndex = i),
                );
              },
            ),
          ),
        ],
      );
    }

    final text = doc.textContent ?? '';
    return Column(
      key: const ValueKey('text'),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          color: pal.navSurface,
          child: Row(
            children: [
              Text(
                doc.kind == 'docx' ? 'Word Document Preview' : 'Text Preview',
                style:
                    TeleVaultTokens.caption.copyWith(color: pal.textSecondary),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Copied text to clipboard.')),
                  );
                },
                icon: const Icon(Icons.copy, size: 15),
                label: const Text('Copy Text'),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: SelectableText(
              text.isEmpty ? '(Empty document)' : text,
              style: doc.kind == 'docx'
                  ? TeleVaultTokens.bodyMedium
                      .copyWith(color: pal.textPrimary, height: 1.55)
                  : TextStyle(
                      fontFamily: TeleVaultTokens.fontFamilyMono,
                      fontSize: 12.5,
                      color: pal.textPrimary,
                      height: 1.45,
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

String _excelColLabel(int index) {
  var n = index + 1;
  final buf = StringBuffer();
  while (n > 0) {
    final rem = (n - 1) % 26;
    buf.writeCharCode(65 + rem);
    n = (n - 1) ~/ 26;
  }
  return buf.toString().split('').reversed.join();
}
