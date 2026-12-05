import 'package:material_ui/material_ui.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'src/pairing.dart';
import 'src/services.dart';
import 'ui/scan_screen.dart';
import 'ui/status_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  runApp(const PhotoSyncApp());
}

class PhotoSyncApp extends StatelessWidget {
  const PhotoSyncApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Photo Sync',
        theme: ThemeData(colorSchemeSeed: const Color(0xFF1F6FEB), useMaterial3: true),
        home: const Home(),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  Pairing? _pairing;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final p = await pairingStore.load();
    if (mounted) setState(() => (_pairing = p, _loaded = true));
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final p = _pairing;
    return p == null ? ScanScreen(onPaired: _reload) : StatusScreen(pairing: p, onUnpaired: _reload);
  }
}
