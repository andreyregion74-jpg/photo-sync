import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../src/api.dart';
import '../src/discovery.dart';
import '../src/pairing.dart';
import '../src/services.dart';

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key, required this.onPaired});
  final VoidCallback onPaired;
  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _onDetect(BarcodeCapture c) async {
    if (_busy) return;
    final raw = c.barcodes.isEmpty ? null : c.barcodes.first.rawValue;
    if (raw == null) return;
    final QrPayload qr;
    try {
      qr = QrPayload.parse(raw);
    } on FormatException {
      setState(() => _error = 'Это не код Photo Sync');
      return;
    }
    setState(() => (_busy = true, _error = null));
    try {
      final name = Platform.localHostname.trim();
      final api = await pairWith(
          addrs: qr.addrs, port: qr.port, fp: qr.fp, code: qr.code, phoneName: name.isEmpty ? 'Телефон' : name);
      await pairingStore.save(Pairing(pc: qr.pc, fp: qr.fp, addrs: qr.addrs, port: qr.port, token: api.token!));
      api.close();
      widget.onPaired();
    } on UnauthorizedException {
      setState(() => _error = 'Код устарел — обновите страницу на компьютере');
    } on ConnectionFailed {
      setState(() => _error = 'Компьютер не отвечает — проверьте, что телефон в той же Wi-Fi сети');
    } catch (e) {
      setState(() => _error = 'Не получилось подключиться: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Подключение к компьютеру')),
        body: Column(children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('На компьютере откройте Photo Sync → «Подключить телефон» и наведите камеру на QR-код.',
                style: TextStyle(fontSize: 16), textAlign: TextAlign.center),
          ),
          Expanded(child: MobileScanner(onDetect: _onDetect)),
          if (_busy) const Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 16),
                  textAlign: TextAlign.center),
            ),
        ]),
      );
}
