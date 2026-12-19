// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Defaults
import SwiftUI

/// The mirror inside the open notch: your camera, flipped like a mirror,
/// filling the notch window. The header's camera button or the close button
/// turns it off, and closing the notch stops the camera.
struct NotchMirrorView: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var webcam = WebcamManager.shared
    @Default(.mirrorShape) private var mirrorShape

    var body: some View {
        GeometryReader { geometry in
            let height = max(0, geometry.size.height - 8)
            let circle = mirrorShape == .circle
            let width = circle ? height : min(max(0, geometry.size.width - 32), height * 16 / 9)
            let radius: CGFloat = circle ? height / 2 : 16
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Color(white: 0.08)
                    if let layer = webcam.previewLayer {
                        CameraPreviewLayerView(previewLayer: layer)
                            .scaleEffect(x: -1, y: 1)
                            .opacity(webcam.isSessionRunning ? 1 : 0)
                    }
                    if !webcam.isSessionRunning {
                        VStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Starting camera…").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))

                Button { vm.isCameraExpanded = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(circle ? 0 : 8)
                .help("Close mirror")
                .accessibilityLabel("Close mirror")
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background(Color.black)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mirror")
    }
}
