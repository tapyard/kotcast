import SwiftUI

#if canImport(UIKit)
  import AVKit
#endif

/// Where the sound goes, for the icon of the audio device.
public enum AudioOutput: Sendable {
  case phone, headphones, external
}

/// Speed, back, play, forward, audio device. The three in the middle are the largest: they are pressed without looking.
public struct TransportRow: View {
  @Environment(\.theme) private var theme
  @Environment(\.skipSeconds) private var steps
  @Environment(\.metrics) private var metrics
  @Environment(\.isTight) private var isTight
  private let isPlaying: Bool
  private let rate: Double
  private let output: AudioOutput
  private let openSpeed: () -> Void
  private let back: () -> Void
  private let toggle: () -> Void
  private let forward: () -> Void
  private let speedOffer: SpeedOffer?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The middle of the speed button.
  @State private var speedX: CGFloat = 0

  /// The audio device opens the system's list by itself. `speedOffer` stands above the row, pointing at the speed.
  public init(
    isPlaying: Bool, rate: Double, output: AudioOutput = .phone, speedOffer: SpeedOffer? = nil, openSpeed: @escaping () -> Void,
    back: @escaping () -> Void, toggle: @escaping () -> Void, forward: @escaping () -> Void
  ) {
    self.speedOffer = speedOffer
    self.isPlaying = isPlaying
    self.rate = rate
    self.output = output
    self.openSpeed = openSpeed
    self.back = back
    self.toggle = toggle
    self.forward = forward
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      wide.padding(.horizontal, -6)
      wide.padding(.horizontal, -metrics.playerMargin)
      VStack(spacing: 0) {
        HStack(spacing: 2) {
          backButton
          playButton
          forwardButton
        }
        HStack(spacing: 24) {
          speed
          route
        }
      }
    }
    .padding(.vertical, isTight ? 5 : 17)
    .coordinateSpace(.named(Self.space))
    .overlay(alignment: .topLeading) {
      let lift: CGFloat = isTight ? 0 : 12
      ZStack(alignment: .bottomLeading) {
        if let speedOffer {
          SpeedOfferBubble(offer: speedOffer, tail: speedX)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottomLeading).combined(with: .opacity))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .alignmentGuide(.top) { $0[.bottom] - lift }
      .animation(.easeOut(duration: 0.18), value: speedOffer?.question)
    }
  }

  nonisolated private static let space = "transport"

  private var wide: some View {
    HStack(spacing: 0) {
      speed
      Spacer(minLength: 2)
      backButton
      Spacer(minLength: 2)
      playButton
      Spacer(minLength: 2)
      forwardButton
      Spacer(minLength: 2)
      route
    }
  }

  private var speed: some View {
    Button(action: openSpeed) {
      Text(verbatim: Format.rate(rate)).textRole(.rate).monospacedDigit().lineLimit(1).fixedSize()
        .frame(minWidth: 54, minHeight: 56)
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text("Скорость \(Format.rate(rate))", bundle: .module))
    .onGeometryChange(for: CGFloat.self) {
      $0.frame(in: .named(Self.space)).midX
    } action: {
      speedX = $0
    }
  }

  private var backButton: some View { skip(.skipBack, PlayerLabel.back(steps.back), back) }
  private var forwardButton: some View { skip(.skipForward, PlayerLabel.forward(steps.forward), forward) }

  private var playButton: some View {
    Button(action: toggle) {
      Icon(isPlaying ? .pause : .play, size: 43)
        .foregroundStyle(theme == .classic ? .ink : .page)
        .frame(width: 84, height: 84)
        .plate(theme.isGlass ? .ink : theme == .classic ? .soft : .accent, in: Circle(), hasShadow: true)
        .contentShape(.circle)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text(verbatim: PlayerLabel.toggle(isPlaying)))
  }

  private func skip(_ icon: Icon.Name, _ label: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Icon(icon, size: 45).frame(width: 69, height: 74).contentShape(.rect) }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text(verbatim: label))
  }

  private var route: some View {
    Icon(output == .headphones ? .headphones : .airplay, size: 28)
      .foregroundStyle(output == .phone ? .ink : .accent)
      .frame(width: 54, height: 56)
      #if canImport(UIKit)
        .overlay { RoutePicker(label: String(localized: "Аудиоустройство", bundle: .module)) }
      #endif
  }
}

#if canImport(UIKit)
  /// The system's button with its own picture hidden: ours is under it.
  private struct RoutePicker: UIViewRepresentable {
    var label: String

    func makeUIView(context: Context) -> AVRoutePickerView {
      let view = AVRoutePickerView()
      view.tintColor = .clear
      view.activeTintColor = .clear
      view.prioritizesVideoDevices = false
      return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
      for case let button as UIButton in view.subviews { button.accessibilityLabel = label }
    }
  }
#endif
