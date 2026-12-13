import Foundation
import Speech
import SwiftSignalKit

/// An explicit choice must never silently substitute a different language or a remote recognizer.
private func onDeviceRecognizer(_ identifier: String) -> SFSpeechRecognizer? {
    let locale = Locale(identifier: identifier)
    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition,
          recognizer.locale.languageCode == locale.languageCode else { return nil }
    return recognizer
}

public func supportsLocalAudioTranscription(_ identifier: String) -> Bool {
    return onDeviceRecognizer(identifier) != nil
}

/// The caller owns the converted M4A until the signal completes or is disposed.
public func transcribeAudio(path: String, appLocale: String) -> Signal<String?, NoError> {
    return Signal<String?, NoError> { subscriber in
        let cancelled = Atomic(value: false)
        let task = MetaDisposable()
        SFSpeechRecognizer.requestAuthorization { status in
            Queue.mainQueue().async {
                guard !cancelled.with({ $0 }) else { return }
                guard status == .authorized, let recognizer = onDeviceRecognizer(appLocale), recognizer.isAvailable else {
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                    return
                }
                let request = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: path))
                request.taskHint = .dictation
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = false
                if #available(iOS 16.0, *) { request.addsPunctuation = true }
                let recognition = recognizer.recognitionTask(with: request) { result, error in
                    guard error != nil || result?.isFinal == true else { return }
                    let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    subscriber.putNext(result?.isFinal == true && text?.isEmpty == false ? text : nil)
                    subscriber.putCompletion()
                }
                task.set(ActionDisposable { [recognizer] in
                    withExtendedLifetime(recognizer) { recognition.cancel() }
                })
            }
        }
        return ActionDisposable {
            _ = cancelled.swap(true)
            task.dispose()
        }
    }
    |> runOn(.mainQueue())
    |> take(1)
}
