import AVFoundation
import SecondEyeCore
import SwiftUI

@main
struct SecondEyeApp: App {
    var body: some SwiftUI.Scene {
        WindowGroup { CameraScreen() }
    }
}

struct CameraScreen: View {
    @State private var model = CameraModel()
    @State private var showSubjects = false
    @State private var flash = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.status {
            case .starting: ProgressView().tint(.white)
            case .running: cameraControls
            case .denied:
                message("Second Eye needs the camera", "Turn on Camera for Second Eye in Settings.") {
                    Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                        .buttonStyle(.borderedProminent)
                }
            case .noCamera: message("No camera found", "Run Second Eye on an iPhone.") { EmptyView() }
            }
        }
        .persistentSystemOverlays(.hidden)
        .onChange(of: phase, initial: true) {
            if phase == .active { Task { await model.start() } } else if phase == .background { model.stop() }
        }
    }

    /// Shutter below the picture, or beside it when the phone is held sideways.
    private var cameraControls: some View {
        let layout = height == .compact ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
        return layout {
            viewfinder.frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { Task { await model.takePhoto() } } label: {
                Circle().fill(.white).frame(width: 64, height: 64)
                    .padding(5).overlay { Circle().stroke(.white, lineWidth: 3) }
                    .opacity(model.isSaving ? 0.4 : 1)
            }
            .disabled(model.isSaving)
            .accessibilityLabel("Take photo")
            .padding(8)
        }
        .sensoryFeedback(.impact, trigger: model.shots)
        .onChange(of: model.shots) {
            flash = true
            withAnimation(.easeOut(duration: 0.3)) { flash = false }
        }
        .onChange(of: model.notice) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
    }

    private var viewfinder: some View {
        CameraPreview(camera: model.camera)
            .overlay { GeometryReader { BoxOverlay(model: model, size: $0.size, showSubjects: showSubjects) } }
            .overlay { Color.black.opacity(flash ? 0.8 : 0).allowsHitTesting(false) }
            .overlay(alignment: .top) {
                if let notice = model.notice {
                    Text(notice).font(.callout.weight(.medium)).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.75), in: .rect(cornerRadius: 12))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .aspectRatio(model.aspect, contentMode: .fit)
            .overlay(alignment: .bottom) {
                Button { showSubjects.toggle() } label: { readout }
                    .accessibilityHint("Shows or hides detected subjects")
            }
    }

    /// Phase 2 check: is analysis fast enough, and does the phone stay cool?
    private var readout: some View {
        Text("\(Int(model.milliseconds)) ms per frame, \(heat)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.black.opacity(0.6), in: .capsule)
            .padding(8)
    }

    private var heat: String {
        switch model.heat {
        case .nominal: "cool"
        case .fair: "warm"
        case .serious: "hot"
        case .critical: "too hot"
        @unknown default: "unknown"
        }
    }

    private func message(_ title: String, _ detail: String, @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.title2.bold())
            Text(detail).foregroundStyle(.secondary)
            action()
        }
        .multilineTextAlignment(.center)
        .padding()
        .environment(\.colorScheme, .dark)
    }
}

/// Boxes are normalized with a top-left origin, like SwiftUI, so they only need scaling.
struct BoxOverlay: View {
    let model: CameraModel
    let size: CGSize
    let showSubjects: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Detected subjects, to check alignment against real objects.
            ForEach(Array((showSubjects ? model.subjects : []).enumerated()), id: \.offset) { _, subject in
                let r = scaled(subject.rect)
                Rectangle().stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                    .allowsHitTesting(false)
            }
            // Smaller boxes last, so they stay tappable inside larger ones.
            ForEach(model.boxes.sorted { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height }) { box in
                let best = box.id == model.boxes.max { $0.score < $1.score }?.id
                let r = scaled(box.rect), color = best ? Color.yellow : .cyan
                Rectangle().stroke(color, lineWidth: 2)
                    .overlay(alignment: .topLeading) {
                        Text("\(box.rule.rawValue) \(box.zoom, specifier: "%.1f")x")
                            .font(.caption.bold()).foregroundStyle(.black)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(color).fixedSize()
                    }
                    .frame(width: r.width, height: r.height)
                    .contentShape(.rect)
                    .onTapGesture { Task { await model.takePhoto(of: box) } }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Saves this part of the picture")
                    .offset(x: r.minX, y: r.minY)
                    .transition(.opacity)
            }
        }
        .animation(.linear(duration: 0.2), value: model.boxes)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func scaled(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * size.width, y: r.minY * size.height, width: r.width * size.width, height: r.height * size.height)
    }
}
