import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:pdfrx/pdfrx.dart';

import 'bootstrap/bootstrap_host.dart';
import 'core/utils/platform_support.dart';
import 'features/ask_local/ask_local_entrypoint.dart';

/// The Ask Local card's custom engine entrypoint. The Flutter engine
/// resolves custom entrypoints ONLY against the root library
/// (lib/main.dart), so the pragma'd declaration MUST live here — a
/// declaration in a feature file is unresolvable at runtime
/// ("Could not resolve main entrypoint function" → a dead, blank card).
@pragma('vm:entry-point')
void askLocalCardMain() => runAskLocalCardMain();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Fonts ship in assets/google_fonts; never fetch them from Google.
  GoogleFonts.config.allowRuntimeFetching = false;
  // Exposes the widget tree to macOS accessibility clients so UI tests and
  // assistive tools can find and drive real elements. Off unless asked for.
  if (const bool.fromEnvironment('LOCALMIND_SEMANTICS')) {
    SemanticsBinding.instance.ensureSemantics();
  }
  await pdfrxFlutterInitialize();
  // The media-session notification only exists on Android/iOS; the macOS
  // desktop build plays audio without it.
  if (supportsAudioBackground) {
    await JustAudioBackground.init(
      androidNotificationChannelId:
          'com.abdulmominsakib.localmind.channel.audio',
      androidNotificationChannelName: 'LocalMind Audio TTS Playback',
      androidNotificationOngoing: true,
    );
  }
  runApp(const BootstrapHost());
}
