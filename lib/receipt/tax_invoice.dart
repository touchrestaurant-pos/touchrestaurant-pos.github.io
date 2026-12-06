import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'receipt_service.dart';

/// A full tax invoice on A4 (SARS: needed for sales over R5 000, or when a VAT-registered buyer
/// asks): the words "Tax Invoice", the seller's and the buyer's name, address and VAT number, the
/// invoice number and date, each item with its quantity and value, the VAT and the total.
Future<void> showFullTaxInvoice(BuildContext context, ReceiptData r) async {
  final o = r.order;
  final name = TextEditingController(text: '${o['buyer_name'] ?? o['customer_name'] ?? ''}');
  final address = TextEditingController(text: '${o['buyer_address'] ?? ''}');
  final vat = TextEditingController(text: '${o['buyer_vat_no'] ?? ''}');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Full tax invoice'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('The buyer\'s details as they must appear on the invoice.', style: TextStyle(color: Brand.muted)),
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Buyer (business) name *')),
          TextField(controller: address, maxLines: 3, decoration: const InputDecoration(labelText: 'Buyer address *')),
          TextField(controller: vat, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Buyer VAT number (if registered)')),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Make the invoice')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  if (name.text.trim().isEmpty || address.text.trim().isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A full tax invoice needs the buyer\'s name and address.')));
    return;
  }
  final v = vat.text.replaceAll(RegExp(r'\s'), '');
  if (v.isNotEmpty && !RegExp(r'^4\d{9}$').hasMatch(v)) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A South African VAT number has 10 digits and starts with 4.')));
    return;
  }
  final buyer = {'buyer_name': name.text.trim(), 'buyer_address': address.text.trim(), 'buyer_vat_no': v.isEmpty ? null : v};
  if (dbHas('orders', 'buyer_name') && LocalStore.row('orders', o['id']) != null) {
    await LocalStore.patch('orders', o['id'], buyer);
    SyncService.instance.syncNow();
  }
  final bytes = await fullTaxInvoicePdf(r, buyer);
  await Printing.layoutPdf(name: 'Tax invoice ${(r.invoiceNo ?? '#${r.ref}')}', onLayout: (_) async => bytes);
}

Future<Uint8List> fullTaxInvoicePdf(ReceiptData r, Map<String, dynamic> buyer) async {
  final c = r.company;
  final doc = pw.Document();
  final rate = n(c['vat_rate'] ?? 15).toDouble();
  pw.Widget cell(String t, {bool bold = false, pw.TextAlign align = pw.TextAlign.left}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: pw.Text(t, textAlign: align, style: pw.TextStyle(fontSize: 9, fontWeight: bold ? pw.FontWeight.bold : null)),
      );
  final items = r.items.where((i) => i['voided'] != true).toList();
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(36),
    build: (ctx) => [
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('${c['company_name'] ?? r.companyName}', style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
            if ('${c['trading_name'] ?? ''}'.trim().isNotEmpty) pw.Text('Trading as ${c['trading_name']}'),
            if ('${c['address'] ?? ''}'.trim().isNotEmpty) pw.Text('${c['address']}'),
            if ('${c['phone'] ?? ''}'.trim().isNotEmpty) pw.Text('Tel ${c['phone']}'),
            pw.Text('VAT number ${c['vat_number'] ?? ''}', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
            if ('${c['reg_number'] ?? ''}'.trim().isNotEmpty) pw.Text('Reg. ${c['reg_number']}'),
          ]),
        ),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text('TAX INVOICE', style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold)),
          pw.Text('Invoice ${(r.invoiceNo ?? '#${r.ref}')}'),
          pw.Text('Date ${r.when.toString().substring(0, 16)}'),
          pw.Text('Order #${r.ref}'),
        ]),
      ]),
      pw.SizedBox(height: 18),
      pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.5)),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('Bill to', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.Text('${buyer['buyer_name']}'),
          pw.Text('${buyer['buyer_address']}'),
          if (buyer['buyer_vat_no'] != null) pw.Text('VAT number ${buyer['buyer_vat_no']}'),
        ]),
      ),
      pw.SizedBox(height: 14),
      pw.Table(
        border: pw.TableBorder.all(width: 0.4),
        columnWidths: const {0: pw.FlexColumnWidth(5), 1: pw.FlexColumnWidth(1), 2: pw.FlexColumnWidth(2), 3: pw.FlexColumnWidth(1.4), 4: pw.FlexColumnWidth(2)},
        children: [
          pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColors.grey300), children: [
            cell('Description', bold: true),
            cell('Qty', bold: true, align: pw.TextAlign.right),
            cell('Unit price (incl. VAT)', bold: true, align: pw.TextAlign.right),
            cell('VAT', bold: true),
            cell('Amount (incl. VAT)', bold: true, align: pw.TextAlign.right),
          ]),
          for (final i in items)
            pw.TableRow(children: [
              cell('${i['name']}'.trim()),
              cell('${i['qty']}', align: pw.TextAlign.right),
              cell(money(n(i['unit_price'])), align: pw.TextAlign.right),
              cell(switch ('${i['vat_type'] ?? 'standard'}') { 'zero' => '0%', 'exempt' => 'Exempt', _ => '${rate.toStringAsFixed(0)}%' }),
              cell(money(n(i['qty']) * n(i['unit_price'])), align: pw.TextAlign.right),
            ]),
        ],
      ),
      pw.SizedBox(height: 10),
      pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.SizedBox(
          width: 230,
          child: pw.Column(children: [
            if (r.discount > 0) _sum('Discount', '-${money(r.discount)}'),
            _sum('Total excluding VAT', money(r.subtotal)),
            _sum('VAT at ${rate.toStringAsFixed(0)}%', money(r.vat)),
            _sum('TOTAL', money(r.total), bold: true),
            _sum('Paid', money(r.paidAmount)),
          ]),
        ),
      ),
      pw.SizedBox(height: 24),
      pw.Text('Thank you for your business.', style: const pw.TextStyle(fontSize: 9)),
    ],
  ));
  return doc.save();
}

pw.Widget _sum(String l, String v, {bool bold = false}) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(children: [
        pw.Expanded(child: pw.Text(l, style: pw.TextStyle(fontWeight: bold ? pw.FontWeight.bold : null))),
        pw.Text(v, style: pw.TextStyle(fontWeight: bold ? pw.FontWeight.bold : null)),
      ]),
    );
