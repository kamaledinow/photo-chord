import SwiftUI
import PhotosUI

private enum AdjustmentGroup: String, CaseIterable {
    case light = "Light"
    case color = "Color"
    case tone = "Tone"
}

struct ContentView: View {
    @State private var model = Model()
    @State private var photoItem: PhotosPickerItem?
    @State private var refItem: PhotosPickerItem?
    @State private var selectedGroup: AdjustmentGroup = .color

    var body: some View {
        NavigationStack {
            Group {
                if model.preview != nil {
                    content
                } else {
                    VStack(spacing: 16) {
                        ContentUnavailableView("Choose a photo", systemImage: "photo",
                                               description: Text("Your image becomes a chord. Edit by listening."))
                            .foregroundStyle(.white)

                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("Add photo", systemImage: "plus")
                                .font(.headline)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(.white.opacity(0.14), in: Capsule())
                        }
                        .tint(.white)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await model.loadPhoto(item) }
            }
            .onChange(of: refItem) { _, item in
                guard let item else { return }
                Task { await model.loadReference(item) }
            }
            .onChange(of: model.adj) { _, _ in model.refresh() }
            .onChange(of: model.mode) { _, _ in model.refresh() }
        }
        .preferredColorScheme(.dark)
    }

    private var content: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black

                if let image = model.preview {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .accessibilityLabel("Edited photo")
                }

                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 12)
                    editorPanel
                }
                .padding(.horizontal, 12)
                .padding(.top, 60)
                .padding(.bottom, max(30, proxy.safeAreaInsets.bottom + 8))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(.black)
        }
        .background {
            Color.black.ignoresSafeArea()
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .tint(.white)

            Spacer()

            if model.mode == .reference, let reference = model.refImage {
                PhotosPicker(selection: $refItem, matching: .images) {
                    HStack(spacing: 8) {
                        Image(uiImage: reference)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("Reference")
                            .font(.caption.weight(.medium))
                    }
                    .padding(4)
                    .padding(.trailing, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .tint(.white)
            }

            Button {
                model.togglePlay()
            } label: {
                Image(systemName: model.isPlaying ? "stop.fill" : "waveform")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .tint(.white)
            .accessibilityLabel(model.isPlaying ? "Stop sound" : "Listen to image")
        }
    }

    private var editorPanel: some View {
        VStack(spacing: 12) {
            Capsule()
                .fill(.secondary)
                .frame(width: 34, height: 4)
                .padding(.top, 2)

            Picker("Mode", selection: $model.mode) {
                Text("AI score").tag(Model.Mode.neural)
                Text("Match reference").tag(Model.Mode.reference)
            }
            .pickerStyle(.segmented)

            if model.mode == .reference {
                referenceSummary
            } else {
                neuralSummary
            }

            adjustmentTabs
            adjustmentControls
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        }
    }

    private var referenceSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Similarity to reference").font(.subheadline.weight(.semibold))
                Spacer()
                Text(tuningText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: model.hasTarget ? Double(1 - model.mismatch) : 0)
                .tint(.yellow)

            if let analysis = model.referenceAnalysis {
                if !analysis.canMatchClosely {
                    Label("A close match may not be possible with these adjustments.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                    if let hint = analysis.hint {
                        Text(hint.localizedText).font(.caption2).foregroundStyle(.secondary)
                    }
                } else if let hint = analysis.hint {
                    Label(hint.localizedText, systemImage: "arrow.right.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                } else {
                    Label("The image is close to the reference.", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            } else if !model.hasTarget {
                PhotosPicker(selection: $refItem, matching: .images) {
                    Label("Choose a reference", systemImage: "photo.badge.plus")
                        .font(.caption)
                        .foregroundStyle(.white)
                }
            } else {
                Label("Analyzing adjustment range…", systemImage: "waveform.path")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ChordBars(photo: model.photoDist, target: model.targetDist)
                .frame(height: 34)
        }
    }

    private var neuralSummary: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("AI aesthetic score").font(.subheadline.weight(.semibold))
                Spacer()
                if let score = model.score {
                    Text(String(format: "%.2f", score))
                        .font(.title3.monospacedDigit().weight(.semibold))
                } else if model.scoreUnavailable {
                    Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            if let delta = model.delta {
                HStack(spacing: 6) {
                    Image(systemName: delta >= 0 ? "arrow.up.right" : "arrow.down.right")
                    Text(String.localizedStringWithFormat(NSLocalizedString("%+.2f vs original", comment: "Aesthetic score change from original"), delta))
                    Spacer()
                    Text("Higher is the model’s preference, not an edit instruction.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .foregroundStyle(delta >= 0 ? .green : .orange)
            } else if model.scoreUnavailable {
                Text("Apple Vision scoring is unavailable on this device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Comparing this edit with the original photo…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var adjustmentTabs: some View {
        Picker("Adjustment group", selection: $selectedGroup) {
            Text("Light").tag(AdjustmentGroup.light)
            Text("Color").tag(AdjustmentGroup.color)
            Text("Tone").tag(AdjustmentGroup.tone)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var adjustmentControls: some View {
        VStack(spacing: 7) {
            switch selectedGroup {
            case .light:
                ParamSlider(title: "Exposure", value: $model.adj.exposure, range: -2...2, format: "%+.1f EV")
                ParamSlider(title: "Highlights", value: $model.adj.highlights, range: 0...1)
            case .color:
                ParamSlider(title: "Hue", value: $model.adj.hue, range: -180...180, format: "%.0f°")
                ParamSlider(title: "Saturation", value: $model.adj.saturation, range: 0.4...1.5)
            case .tone:
                ParamSlider(title: "Contrast", value: $model.adj.contrast, range: 0.7...1.4)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: selectedGroup)
    }

    private var tuningText: String {
        if !model.hasTarget { return String(localized: "Choose a reference") }
        if model.mismatch < model.tunedThreshold { return String(localized: "Close") }
        return String.localizedStringWithFormat(NSLocalizedString("Mismatch: %d%%", comment: "Reference mismatch percentage"), Int(model.mismatch * 100))
    }
}

/// Twelve hue sectors: bars show the edited image and ticks show the reference.
struct ChordBars: View {
    let photo: [Float]
    let target: [Float]

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<12, id: \.self) { k in
                ZStack(alignment: .bottom) {
                    Capsule()
                        .fill(Color(hue: Double(k) / 12, saturation: 0.75, brightness: 0.9))
                        .frame(height: max(2, CGFloat(photo[k]) * 32))
                    if target[k] > 0.01 {
                        Rectangle()
                            .fill(.white)
                            .frame(height: 2)
                            .offset(y: -CGFloat(target[k]) * 32)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34, alignment: .bottom)
            }
        }
    }
}

private struct ParamSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var format: String = "%.2f"

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .tint(.yellow)
        }
    }
}
#Preview { ContentView() }
