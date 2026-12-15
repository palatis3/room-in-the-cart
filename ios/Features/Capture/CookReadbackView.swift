import SwiftUI
import AVFoundation

/// The parent supplies the current cook projection and checks that its authority is still valid.
@MainActor struct CookReadbackView: View {
    let instruction: CookReadbackInstruction
    @StateObject private var model: CookReadbackModel
    @Environment(\.scenePhase) private var scenePhase

    init(instruction: CookReadbackInstruction, authorize: @escaping (CookReadbackInstruction, Date) -> Bool) {
        self.instruction = instruction
        _model = StateObject(wrappedValue: CookReadbackModel(instruction: instruction, speech: LocalCookSpeech(), authorize: authorize))
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 12) {
                if model.canRead {
                    HistoryHeading(captureText("Current dated cook instruction"), symbol: "speaker.wave.2")
                    Text(model.instruction.createdAt.formatted(Date.FormatStyle(
                        date: .abbreviated, time: .shortened, locale: Locale(identifier: model.instruction.localeIdentifier)
                    ))).font(.subheadline).foregroundStyle(Theme.secondary)
                    Text(model.instruction.text).textSelection(.enabled)
                        .modifier(MarketJournalPaper(verticalInset: 10))
                    if model.voiceOverActive {
                        Text(captureText("VoiceOver can read this instruction. Separate playback is stopped."))
                    }
                    if model.state == .speaking {
                        playbackControl("Pause readback", symbol: "pause.fill") { model.pause() }
                    } else if model.state == .paused {
                        playbackControl("Resume readback", symbol: "play.fill") { model.resume() }.disabled(!model.canResume)
                    }
                    playbackControl("Read from beginning", symbol: "backward.end.fill") { model.playFromBeginning() }
                        .disabled(!model.canStart).accessibilityIdentifier("capture.readback.play")
                    playbackControl("Stop readback", symbol: "stop.fill") { model.stop() }.disabled(model.state == .stopped)
                    if model.state == .stopped && !model.voiceOverActive && !model.canStart {
                        Text(captureText("Prepare the instruction again to start a new readback."))
                    }
                    if model.unavailable { Text(captureText("A local voice is unavailable. The complete instruction remains readable.")) }
                } else {
                    Text(captureText("Prepare the current instruction without private budget details before playback."))
                }
            }
            // In a Form, automatic buttons otherwise share a single row action.
            .buttonStyle(.borderless)
        }
        .onAppear { model.setVoiceOver(UIAccessibility.isVoiceOverRunning) }
        .onChange(of: instruction) { _, value in model.update(value) }
        .onChange(of: scenePhase) { _, phase in if phase != .active { model.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            model.setVoiceOver(UIAccessibility.isVoiceOverRunning)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in model.stop() }
        .onDisappear { model.stop() }
    }

    private func playbackControl(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(captureText(title), systemImage: symbol)
                .font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .accessibilityLabel(captureText(title))
    }
}
