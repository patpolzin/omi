// cutstone record's Firebase client options, written from GoogleService-Info.plist in this
// folder (Firebase project `cutstone-record`). scripts/install_cutstone_record_firebase_config.sh
// installs it as lib/firebase_options_prod.dart for the `ios-cutstone-record` Codemagic workflow.
// Keep every value in step with the plist beside it.
// ignore_for_file: type=lint
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// [FirebaseOptions] for cutstone record. Only iOS has a Firebase app in `cutstone-record`.
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      throw UnsupportedError('cutstone record has no Firebase web app.');
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return ios;
      default:
        throw UnsupportedError(
          'cutstone record has a Firebase app for iOS only; '
          'register one in the cutstone-record project before building for $defaultTargetPlatform.',
        );
    }
  }

  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'AIzaSyAKFf4LGYhKnC7jZy0v5Lb4fJRk4EbQDPc',
    appId: '1:325031285663:ios:20c8f23c5ca925ffef63aa',
    messagingSenderId: '325031285663',
    projectId: 'cutstone-record',
    storageBucket: 'cutstone-record.firebasestorage.app',
    iosClientId: '325031285663-fn7ka00o0jntt57m88u4p654k8pj8cid.apps.googleusercontent.com',
    iosBundleId: 'com.patrickpolzin.cutstone.record',
  );
}
