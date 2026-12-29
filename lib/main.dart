import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app/firebase_bootstrap.dart';
import 'app/pubget_app.dart';

@pragma('vm:entry-point')
Future<void> pubgetFirebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (Firebase.apps.isEmpty) await Firebase.initializeApp();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final firebaseState = await FirebaseBootstrap.initialize();
  if (firebaseState.isReady && !kIsWeb) {
    FirebaseMessaging.onBackgroundMessage(
      pubgetFirebaseMessagingBackgroundHandler,
    );
  }
  runApp(PubgetApp(firebaseState: firebaseState));
}
