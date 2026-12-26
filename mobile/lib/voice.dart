import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart';

abstract interface class VoiceInput {
  /// Returns false when speech recognition or the microphone is unavailable.
  Future<bool> start({
    required ValueChanged<String> onWords,
    required VoidCallback onStopped,
  });
  Future<void> stop();
}

/// Speech recognition provided by the phone.
class DeviceVoice implements VoiceInput {
  final _speech = SpeechToText();
  VoidCallback? _stopped;

  @override
  Future<bool> start({
    required ValueChanged<String> onWords,
    required VoidCallback onStopped,
  }) async {
    _stopped = onStopped;
    final ready = await _speech.initialize(
      onStatus: (status) {
        if (status == SpeechToText.doneStatus) _stopped?.call();
      },
      onError: (_) => _stopped?.call(),
    );
    if (!ready) return false;
    await _speech.listen(
      onResult: (result) => onWords(result.recognizedWords),
      listenOptions: SpeechListenOptions(
        listenFor: const Duration(minutes: 1),
        pauseFor: const Duration(seconds: 5),
      ),
    );
    return true;
  }

  @override
  Future<void> stop() => _speech.stop();
}
