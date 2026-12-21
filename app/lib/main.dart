import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/app_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MusicFetchRoot());
}

class MusicFetchRoot extends StatelessWidget {
  const MusicFetchRoot({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppController>(
      create: (_) => AppController()..start(),
      child: const MusicFetchApp(),
    );
  }
}
