import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../models/models.dart';

/// The fonts of the PDF: Inter has the Vietnamese and IPA letters.
class PdfFonts {
  const PdfFonts({required this.regular, required this.bold});
  final pw.Font regular, bold;

  static Future<PdfFonts> load() async => PdfFonts(
    regular: pw.Font.ttf(await rootBundle.load('assets/fonts/Inter-Regular.ttf')),
    bold: pw.Font.ttf(await rootBundle.load('assets/fonts/Inter-Bold.ttf')),
  );
}

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// Saved words as an A4 PDF: word, IPA and part of speech, meaning, English
/// definition and the sentence from the video, sorted A–Z.
Future<Uint8List> buildWordsPdf(List<SavedWord> words, {required PdfFonts fonts, required DateTime now, bool compress = true}) {
  final sorted = [...words]..sort((a, b) => a.entry.lemma.toLowerCase().compareTo(b.entry.lemma.toLowerCase()));
  const ink = PdfColor.fromInt(0xFF111111);
  const muted = PdfColor.fromInt(0xFF6B6B6B);
  const rule = PdfColor.fromInt(0xFFE2E2E2);
  const accent = PdfColor.fromInt(0xFF1F9D55);
  final doc = pw.Document(compress: compress, title: 'My words – Solo Tube', author: 'Solo Tube', creator: 'Solo Tube');
  final theme = pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold);

  pw.Widget entry(SavedWord w) {
    final e = w.entry;
    final head = e.lemma.isNotEmpty ? e.lemma : w.word;
    final ipa = e.ipaUs.isNotEmpty ? e.ipaUs : e.ipaUk;
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(vertical: 9),
      decoration: const pw.BoxDecoration(
        border: pw.Border(bottom: pw.BorderSide(color: rule, width: 0.6)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.RichText(
            text: pw.TextSpan(
              children: [
                pw.TextSpan(
                  text: head,
                  style: pw.TextStyle(font: fonts.bold, fontSize: 13, color: ink),
                ),
                if (ipa.isNotEmpty)
                  pw.TextSpan(
                    text: '   $ipa',
                    style: const pw.TextStyle(fontSize: 10, color: muted),
                  ),
                if (e.pos.isNotEmpty)
                  pw.TextSpan(
                    text: '   ${e.pos}',
                    style: const pw.TextStyle(fontSize: 9, color: accent),
                  ),
              ],
            ),
          ),
          if (e.meaning.isNotEmpty) ...[pw.SizedBox(height: 3), pw.Text(e.meaning, style: const pw.TextStyle(fontSize: 11, color: ink))],
          if (e.definition.isNotEmpty) ...[pw.SizedBox(height: 2), pw.Text(e.definition, style: const pw.TextStyle(fontSize: 9.5, color: muted))],
          if (w.sentence.isNotEmpty) ...[
            pw.SizedBox(height: 4),
            pw.Container(
              padding: const pw.EdgeInsets.only(left: 8),
              decoration: const pw.BoxDecoration(
                border: pw.Border(left: pw.BorderSide(color: rule, width: 2)),
              ),
              child: pw.Text('“${w.sentence}”', style: const pw.TextStyle(fontSize: 9.5, color: muted)),
            ),
          ],
        ],
      ),
    );
  }

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      margin: const pw.EdgeInsets.fromLTRB(44, 40, 44, 40),
      header: (ctx) => ctx.pageNumber == 1
          ? pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'My words',
                  style: pw.TextStyle(font: fonts.bold, fontSize: 24, color: ink),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  '${sorted.length} ${sorted.length == 1 ? 'word' : 'words'} · ${now.day} ${_months[now.month - 1]} ${now.year} · Solo Tube',
                  style: const pw.TextStyle(fontSize: 10, color: muted),
                ),
                pw.SizedBox(height: 14),
              ],
            )
          : pw.SizedBox(),
      footer: (ctx) => pw.Container(
        alignment: pw.Alignment.centerRight,
        margin: const pw.EdgeInsets.only(top: 10),
        child: pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 9, color: muted)),
      ),
      build: (ctx) => sorted.isEmpty ? [pw.Text('No saved words yet.', style: const pw.TextStyle(color: muted))] : [for (final w in sorted) entry(w)],
    ),
  );
  return doc.save();
}

/// File name of the export, e.g. solo-tube-words-2026-12-18.pdf.
String wordsPdfName(DateTime now) => 'solo-tube-words-${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}.pdf';

/// Builds the PDF and hands it to the system share sheet (a download on the web).
Future<void> exportWordsPdf(List<SavedWord> words, {DateTime? now}) async {
  final at = now ?? DateTime.now();
  final bytes = await buildWordsPdf(words, fonts: await PdfFonts.load(), now: at);
  await Printing.sharePdf(bytes: bytes, filename: wordsPdfName(at));
}

/// The export action (tests replace it).
final wordsPdfExporterProvider = Provider<Future<void> Function(List<SavedWord>)>((ref) => exportWordsPdf);
