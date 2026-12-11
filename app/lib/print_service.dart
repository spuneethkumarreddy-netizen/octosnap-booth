import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'compositor.dart';
import 'models.dart';

/// Windows direct image print (ported from OctoSnap Live v1.6.2 `windowsImagePrint`): the finished picture is
/// printed through System.Drawing on the printer driver's OWN paper (set 4x6 / 10x15 cm borderless in Epson
/// Printing preferences), filling the page bounds, rotated when the orientation differs. Build 11 adds the
/// alignment fix (scale % around the centre + left/right and up/down offset in mm).
const _winPrintPs1 = r'''param([string]$Img,[string]$Printer,[int]$Copies=1,[int]$Land=0,[double]$Scale=100,[double]$Dx=0,[double]$Dy=0)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
$img=[System.Drawing.Image]::FromFile($Img)
$doc=New-Object System.Drawing.Printing.PrintDocument
if($Printer){$doc.PrinterSettings.PrinterName=$Printer}
if(-not $doc.PrinterSettings.IsValid){throw "printer not found: $Printer"}
$doc.PrinterSettings.Copies=[int16]$Copies
$doc.DefaultPageSettings.Landscape=($Land -eq 1)
$doc.DefaultPageSettings.Margins=New-Object System.Drawing.Printing.Margins(0,0,0,0)
$doc.OriginAtMargins=$false
$doc.DocumentName='OctoSnap Booth print'
$doc.add_PrintPage({ param($s,$e)
  $pb=$e.PageBounds; $hx=$e.PageSettings.HardMarginX; $hy=$e.PageSettings.HardMarginY
  $im=$img
  if(($pb.Width -gt $pb.Height) -ne ($img.Width -gt $img.Height)){ $im=$img.Clone(); $im.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone) }
  $e.Graphics.InterpolationMode=[System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $k=$Scale/100.0
  $w=[double]$pb.Width*$k; $h=[double]$pb.Height*$k
  $mm=100.0/25.4
  $x=([double]$pb.Width-$w)/2.0+$Dx*$mm-$hx
  $y=([double]$pb.Height-$h)/2.0+$Dy*$mm-$hy
  $e.Graphics.DrawImage($im,[single]$x,[single]$y,[single]$w,[single]$h)
  $e.HasMorePages=$false })
$doc.Print()
$img.Dispose()
Write-Output ("ok " + $doc.DefaultPageSettings.PaperSize.PaperName + " " + $doc.DefaultPageSettings.PaperSize.Width + "x" + $doc.DefaultPageSettings.PaperSize.Height)
''';

class PrintResult {
  final bool ok;
  final String info;
  const PrintResult(this.ok, this.info);
}

class PrintService {
  static String lastInfo = ''; // last print log line (shown in Print setup)

  static Future<Uint8List> buildPdf(Uint8List png, PaperSize paper, [PrintSettings? cal]) async {
    final doc = pw.Document();
    final format = PdfPageFormat(paper.w * PdfPageFormat.inch, paper.h * PdfPageFormat.inch, marginAll: 0);
    final img = pw.MemoryImage(png);
    final dx = (cal?.offsetXmm ?? 0) * PdfPageFormat.mm;
    final dy = (cal?.offsetYmm ?? 0) * PdfPageFormat.mm;
    final sc = (cal?.scalePct ?? 100) / 100;
    doc.addPage(pw.Page(
      pageFormat: format,
      margin: pw.EdgeInsets.zero,
      build: (_) => pw.SizedBox.expand(
        child: pw.Transform.translate(
          // PDF y axis points up, so a positive "down" offset is negative here.
          offset: PdfPoint(dx, -dy),
          child: pw.Transform.scale(
            scale: sc,
            child: pw.Image(img, fit: pw.BoxFit.fill),
          ),
        ),
      ),
    ));
    return doc.save();
  }

  /// Direct printing works on Windows/macOS/Linux when a printer was picked in Print setup.
  static bool get supportsDirectPrint => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  static Future<Printer?> pickPrinter(BuildContext context) => Printing.pickPrinter(context: context);

  static Future<List<Printer>> listPrinters() async {
    try {
      return await Printing.listPrinters();
    } catch (_) {
      return [];
    }
  }

  static int _alternate = 0;

  /// The image that actually goes to the printer (2x6 cut: two strips on one 4x6).
  static Future<(Uint8List, PaperSize)> printable(Uint8List png, BoothEvent event) async {
    final paper = event.layout.paper;
    final is2x6 = (paper.w - 2).abs() < 0.01 && (paper.h - 6).abs() < 0.01;
    if (event.print.twoPerPage && is2x6) {
      return (await SheetCompositor.twoUp2x6(png), const PaperSize('4x6', 4, 6));
    }
    return (png, paper);
  }

  /// Prints the sheet [copies] times (default: Print setup copies).
  /// Windows: image print on the driver's paper (method "image"), falls back to the PDF path.
  /// Android: system print dialog (Epson / Mopria print service).
  static Future<bool> printSheet(Uint8List png, BoothEvent event, {int? copies}) async {
    final ps = event.print;
    final n = (copies ?? ps.copies).clamp(1, 20);
    final (img, paper) = await printable(png, event);

    // main / secondary printer choice
    String? url = ps.printerUrl, name = ps.printerName;
    final hasSecond = ps.printer2Use != 'off' && (ps.printer2Url != null || ps.printer2Name != null);
    if (hasSecond && ps.printer2Use == 'alternate') {
      _alternate++;
      if (_alternate.isEven) {
        url = ps.printer2Url;
        name = ps.printer2Name;
      }
    }
    var r = await _printTo(img, paper, event, url, name, n);
    if (!r.ok && hasSecond && ps.printer2Use == 'fallback') {
      r = await _printTo(img, paper, event, ps.printer2Url, ps.printer2Name, n);
    }
    lastInfo = r.info;
    return r.ok;
  }

  static Future<PrintResult> _printTo(
      Uint8List png, PaperSize paper, BoothEvent event, String? url, String? name, int copies) async {
    final ps = event.print;
    if (Platform.isWindows && ps.winMethod == 'image') {
      final r = await windowsImagePrint(png, name ?? url, copies, ps);
      if (r.ok) return r;
      debugPrint('windows image print failed (${r.info}), using PDF path');
    }
    final pdf = await buildPdf(png, paper, ps);
    final format = PdfPageFormat(paper.w * PdfPageFormat.inch, paper.h * PdfPageFormat.inch, marginAll: 0);
    Printer? printer;
    if (supportsDirectPrint && url != null) {
      printer = Printer(url: url, name: name);
    } else if (Platform.isWindows) {
      // No printer chosen yet: print silently to the Windows default printer (no dialog in roaming).
      final all = await listPrinters();
      printer = all.where((p) => p.isDefault).firstOrNull;
    }
    if (printer != null) {
      var ok = true;
      for (var i = 0; i < copies; i++) {
        ok = await Printing.directPrintPdf(
              printer: printer,
              onLayout: (_) async => pdf,
              format: format,
              name: 'OctoSnap ${event.name}',
              usePrinterSettings: Platform.isWindows && ps.usePrinterSettings,
            ) &&
            ok;
      }
      return PrintResult(ok, 'pdf ${printer.name} x$copies ${ok ? 'ok' : 'failed'}');
    }
    // Android / no printer: system dialog (copies chosen there)
    final ok = await Printing.layoutPdf(onLayout: (_) async => pdf, name: 'OctoSnap ${event.name}', format: format);
    return PrintResult(ok, 'system print dialog');
  }

  /// Windows: prints [png] through PowerShell + System.Drawing on the driver's paper. [printer] null = default printer.
  static Future<PrintResult> windowsImagePrint(Uint8List png, String? printer, int copies, PrintSettings ps) async {
    if (!Platform.isWindows) return const PrintResult(false, 'not windows');
    try {
      final dir = Directory('${Directory.systemTemp.path}\\octosnap-print');
      await dir.create(recursive: true);
      final ps1 = File('${dir.path}\\print-image.ps1');
      await ps1.writeAsString(_winPrintPs1);
      final img = File('${dir.path}\\p${DateTime.now().millisecondsSinceEpoch}.png');
      await img.writeAsBytes(png);
      final landscape = _isLandscapePng(png);
      final res = await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          ps1.path,
          '-Img',
          img.path,
          '-Printer',
          printer ?? '',
          '-Copies',
          '$copies',
          '-Land',
          landscape ? '1' : '0',
          '-Scale',
          ps.scalePct.toStringAsFixed(1),
          '-Dx',
          ps.offsetXmm.toStringAsFixed(1),
          '-Dy',
          ps.offsetYmm.toStringAsFixed(1),
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 45));
      Future.delayed(const Duration(seconds: 60), () => img.delete().catchError((_) => img));
      final out = '${res.stdout}${res.stderr}'.trim();
      return PrintResult(res.exitCode == 0, 'windows-image ${printer ?? '(default)'} x$copies: $out');
    } on TimeoutException {
      return const PrintResult(false, 'windows-image: PowerShell timeout');
    } catch (e) {
      return PrintResult(false, 'windows-image: $e');
    }
  }

  /// PNG header width > height.
  static bool _isLandscapePng(Uint8List b) {
    if (b.length < 24 || b[0] != 0x89 || b[1] != 0x50) return false;
    final bd = ByteData.sublistView(b);
    return bd.getUint32(16) > bd.getUint32(20);
  }

  /// Opens the system share sheet with the sheet as a PDF.
  static Future<void> share(Uint8List png, BoothEvent event, String filename) async {
    final pdf = await buildPdf(png, event.layout.paper);
    await Printing.sharePdf(bytes: pdf, filename: filename);
  }
}
