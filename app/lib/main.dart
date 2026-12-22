import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/app_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MagicFetchRoot());
}

class MagicFetchRoot extends StatelessWidget {
  const MagicFetchRoot({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppController>(
      create: (_) => AppController()..start(),
      child: const MagicFetchApp(),
    );
  }
}
