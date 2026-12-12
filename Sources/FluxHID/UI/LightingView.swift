// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import SwiftUI

struct LightingView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var primaryColor: Color = .cyan
    @State private var secondaryColor: Color = .purple
    @State private var brightnessDrafts: [String: Double] = [:]

    private let presets: [(name: String, hex: String, color: Color)] = [
        ("Cyan", "#00D4FF", .cyan),
        ("Warm White", "#FFE4B5", Color(red: 1.0, green: 0.89, blue: 0.71)),
        ("Amber", "#FFB800", .orange),
        ("Crimson", "#FF2A2A", .red),
        ("Violet", "#9D4EDD", .purple),
        ("Emerald", "#00E676", .green)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if viewModel.rgbDevices.isEmpty {
                    noRGBDevicesCard
                } else {
                    previewCard
                    controlsCard
                }
                if !whiteBacklightKeyboards.isEmpty {
                    keyboardBacklightCard
                }
                if !viewModel.rgbDevices.isEmpty {
                    devicesCard
                }
            }
            .padding(24)
        }
        .navigationTitle(viewModel.tr("tab.lighting"))
        .onAppear {
            primaryColor = ColorHexHelper.color(from: viewModel.activeProfile.rgb.primaryColorHex)
            secondaryColor = ColorHexHelper.color(from: viewModel.activeProfile.rgb.secondaryColorHex)
        }
    }

    private var noRGBDevicesCard: some View {
        FluxCard(title: viewModel.tr("rgb.devices"), symbol: "lightbulb.slash.fill") {
            Text(viewModel.tr("rgb.noDevices"))
                .foregroundStyle(.secondary)
            Text(viewModel.tr("rgb.noDevicesHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var previewCard: some View {
        FluxCard(title: viewModel.tr("rgb.preview"), symbol: "sparkles") {
            if viewModel.activeProfile.rgb.effect.isAnimated {
                TimelineView(.animation(minimumInterval: 0.1)) { timeline in
                    let phase = timeline.date.timeIntervalSinceReferenceDate * 0.25 * viewModel.activeProfile.rgb.speed
                    previewStrip(phase: phase)
                }
            } else {
                previewStrip(phase: 0.0)
            }

            Text(viewModel.tr("rgb.stabilityTip"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func previewStrip(phase: Double) -> some View {
        let frame = RGBEffectEngine.generateFrame(
            config: viewModel.activeProfile.rgb,
            zoneCount: 24,
            phase: phase,
            batteryPercent: viewModel.primaryMouse?.batteryPercent ?? 80
        )
        return HStack(spacing: 3) {
            ForEach(Array(frame.enumerated()), id: \.offset) { _, rgb in
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(
                        red: Double(rgb.r) / 255.0,
                        green: Double(rgb.g) / 255.0,
                        blue: Double(rgb.b) / 255.0
                    ))
                    .frame(height: 28)
            }
        }
        .padding(8)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
    }

    private var controlsCard: some View {
        FluxCard(title: viewModel.tr("rgb.controls"), symbol: "lightbulb.led.fill") {
            HStack {
                Text(viewModel.tr("rgb.effect"))
                Spacer()
                Picker("", selection: Binding(
                    get: { viewModel.activeProfile.rgb.effect },
                    set: { newEffect in
                        var cfg = viewModel.activeProfile.rgb
                        cfg.effect = newEffect
                        viewModel.applyRGB(cfg)
                    }
                )) {
                    ForEach(RGBEffectKind.allCases) { effect in
                        Text(effect.displayName(in: viewModel.settings.language)).tag(effect)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 300)
            }

            HStack(spacing: 24) {
                ColorPicker(viewModel.tr("rgb.primaryColor"), selection: $primaryColor, supportsOpacity: false)
                    .onChange(of: primaryColor) { _, newColor in
                        var cfg = viewModel.activeProfile.rgb
                        cfg.primaryColorHex = ColorHexHelper.hexString(from: newColor)
                        if cfg.effect == .hardware || cfg.effect == .off {
                            cfg.effect = .solid
                        }
                        viewModel.applyRGB(cfg)
                    }

                ColorPicker(viewModel.tr("rgb.secondaryColor"), selection: $secondaryColor, supportsOpacity: false)
                    .onChange(of: secondaryColor) { _, newColor in
                        var cfg = viewModel.activeProfile.rgb
                        cfg.secondaryColorHex = ColorHexHelper.hexString(from: newColor)
                        viewModel.applyRGB(cfg)
                    }
            }

            HStack {
                Text(viewModel.tr("rgb.brightness"))
                Slider(
                    value: Binding(
                        get: { Double(viewModel.activeProfile.rgb.brightnessPercent) },
                        set: { viewModel.setBrightnessAll(Int($0)) }
                    ),
                    in: 0...100,
                    step: 5
                )
                Text("\(viewModel.activeProfile.rgb.brightnessPercent)%")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            if viewModel.activeProfile.rgb.effect.isAnimated {
                HStack {
                    Text(viewModel.tr("rgb.speed"))
                    Slider(
                        value: Binding(
                            get: { viewModel.activeProfile.rgb.speed },
                            set: { val in
                                var cfg = viewModel.activeProfile.rgb
                                cfg.speed = val
                                viewModel.applyRGB(cfg)
                            }
                        ),
                        in: 0.2...2.0,
                        step: 0.1
                    )
                    Text(String(format: "%.1fx", viewModel.activeProfile.rgb.speed))
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
            }

            Toggle(
                viewModel.tr("rgb.syncAll"),
                isOn: Binding(
                    get: { viewModel.activeProfile.rgb.syncAllDevices },
                    set: { val in
                        var cfg = viewModel.activeProfile.rgb
                        cfg.syncAllDevices = val
                        viewModel.applyRGB(cfg)
                    }
                )
            )

            VStack(alignment: .leading, spacing: 8) {
                Text(viewModel.tr("rgb.swatches"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(presets, id: \.hex) { preset in
                        Button {
                            primaryColor = preset.color
                            var cfg = viewModel.activeProfile.rgb
                            cfg.effect = .solid
                            cfg.primaryColorHex = preset.hex
                            viewModel.applyRGB(cfg)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(preset.color)
                                    .frame(width: 10, height: 10)
                                Text(preset.name)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var whiteBacklightKeyboards: [PeripheralState] {
        viewModel.keyboards.filter { $0.capabilities.supportsBrightness && $0.protocolKind == .hidpp }
    }

    private var keyboardBacklightCard: some View {
        FluxCard(title: viewModel.tr("lighting.whiteBacklight"), symbol: "sun.max.fill") {
            ForEach(whiteBacklightKeyboards) { keyboard in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: keyboard.kind.symbolName)
                            .foregroundStyle(.secondary)
                        Text(keyboard.name)
                        Spacer()
                        Text("\(Int(brightnessDrafts[keyboard.id] ?? Double(keyboard.brightnessPercent ?? 0)))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { brightnessDrafts[keyboard.id] ?? Double(keyboard.brightnessPercent ?? 0) },
                            set: { brightnessDrafts[keyboard.id] = $0 }
                        ),
                        in: 0...100,
                        step: 5,
                        onEditingChanged: { editing in
                            guard !editing else { return }
                            let value = Int(brightnessDrafts[keyboard.id] ?? Double(keyboard.brightnessPercent ?? 0))
                            viewModel.setDeviceBrightness(value, for: keyboard)
                            // Follow the device again (Fn keys / read-back).
                            brightnessDrafts[keyboard.id] = nil
                        }
                    )
                }
                .padding(.vertical, 4)
            }
            Text(viewModel.tr("lighting.whiteBacklightHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var devicesCard: some View {
        FluxCard(title: viewModel.tr("rgb.devices"), symbol: "cpu") {
            if viewModel.rgbDevices.isEmpty {
                Text(viewModel.tr("rgb.noDevices"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.rgbDevices) { device in
                    HStack {
                        Image(systemName: device.kind.symbolName)
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                                .font(.headline)
                            Text("\(device.protocolKind.rawValue) • \(device.capabilities.ledZoneCount) zones")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(viewModel.tr("rgb.applyNow")) {
                            viewModel.applyRGB(viewModel.activeProfile.rgb, to: [device])
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!(device.capabilities.supportsRGB || device.capabilities.supportsBrightness))
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}
