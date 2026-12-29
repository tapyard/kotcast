#if canImport(UIKit)
  import SwiftUI
  import UIKit

  /// The whole text of an episode, a cell for each phrase: it scrolls by itself, words of a phrase can be selected, and several phrases picked.
  /// The name of the chapter that is read stays at the top.
  ///
  /// The state is that of the screen: `marks`, `isFollowing`, `target`. A long text opens at once at any place, because only what is on the
  /// screen is made. New phrases come to the end while it is read.
  public struct TranscriptText: View {
    /// Where to scroll. A new `id` scrolls again, also to the same place.
    public struct Target: Equatable, Sendable {
      var place: TranscriptPlace
      public var id: Int

      public init(_ place: TranscriptPlace, id: Int) {
        self.place = place
        self.id = id
      }
    }

    public struct Actions {
      var play: @MainActor (Int) -> Void
      var nameVoice: @MainActor (Int) -> Void
      var openNotes: @MainActor (Int) -> Void
      var save: @MainActor (Range<TranscriptPlace>) -> Void
      var dragged: @MainActor () -> Void

      /// - Parameters:
      ///   - play: a tap on a phrase.
      ///   - nameVoice: a tap on the number of a voice.
      ///   - openNotes: a tap on the mark of the note at a phrase.
      ///   - save: «В заметку» in the menu of a selection.
      ///   - dragged: the listener scrolls by hand: stop following.
      public init(
        play: @escaping @MainActor (Int) -> Void, nameVoice: @escaping @MainActor (Int) -> Void,
        openNotes: @escaping @MainActor (Int) -> Void, save: @escaping @MainActor (Range<TranscriptPlace>) -> Void,
        dragged: @escaping @MainActor () -> Void
      ) {
        self.play = play
        self.nameVoice = nameVoice
        self.openNotes = openNotes
        self.save = save
        self.dragged = dragged
      }
    }

    private let phrases: [TranscriptPhrase]
    private let chapters: [TranscriptChapter]
    private let currentChapter: Int?
    private let voiceNames: [Int: String]
    private let marks: TranscriptMarks
    private let isFollowing: Bool
    private let target: Target?
    private let bottomInset: CGFloat
    private let actions: Actions
    /// Phrases picked one after the other, for a note or a copy of more than one.
    @State private var picked: ClosedRange<Int>?

    /// - Parameters:
    ///   - phrases: may grow at the end while it is shown.
    ///   - chapters: in the order of their phrases, at most one for each.
    ///   - currentChapter: the one that sounds. It may be none of them while the text has not come so far.
    ///   - voiceNames: by the number of the voice; without one it is «Голос 1».
    ///   - isFollowing: keeps `marks.current` a third from the top.
    ///   - target: goes there when it changes, also at the start.
    ///   - bottomInset: what lies over the text at the bottom.
    public init(
      _ phrases: [TranscriptPhrase], chapters: [TranscriptChapter] = [], currentChapter: Int? = nil, voiceNames: [Int: String] = [:],
      marks: TranscriptMarks, isFollowing: Bool, target: Target?, bottomInset: CGFloat, actions: Actions
    ) {
      self.phrases = phrases
      self.chapters = chapters
      self.currentChapter = currentChapter
      self.voiceNames = voiceNames
      self.marks = marks
      self.isFollowing = isFollowing
      self.target = target
      self.bottomInset = bottomInset
      self.actions = actions
    }

    public var body: some View {
      TranscriptList(
        phrases: phrases, chapters: chapters, currentChapter: currentChapter, voiceNames: voiceNames, marks: marks, isFollowing: isFollowing,
        target: target, bottomInset: bottomInset, actions: actions, picked: $picked
      )
      .overlay(alignment: .bottom) {
        if let picked { PickedBar(count: picked.count, copy: { copy(picked) }, save: { save(picked) }, close: { self.picked = nil }).padding(.bottom, bottomInset + 8) }
      }
      .animation(.easeOut(duration: 0.15), value: picked == nil)
    }

    private func copy(_ picked: ClosedRange<Int>) {
      let inside = picked.clamped(to: 0...max(phrases.count - 1, 0))
      UIPasteboard.general.string = phrases[inside].map(\.text).joined(separator: "\n")
      self.picked = nil
    }

    private func save(_ picked: ClosedRange<Int>) {
      guard phrases.indices.contains(picked.upperBound) else { return }
      actions.save(
        TranscriptPlace(phrase: picked.lowerBound, offset: 0)..<TranscriptPlace(
          phrase: picked.upperBound, offset: phrases[picked.upperBound].text.utf16.count))
      self.picked = nil
    }
  }

  /// What can be done with the phrases that were picked.
  private struct PickedBar: View {
    var count: Int
    var copy: () -> Void
    var save: () -> Void
    var close: () -> Void

    var body: some View {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: Format.plural(count, "фраза", "фразы", "фраз", english: "phrase")).textRole(.smallStrong)
          Text("Нажмите на последнюю", bundle: .module).textRole(.footnote).foregroundStyle(.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        RoundButton(.lines, LocalizedStringResource("Скопировать", bundle: .module), action: copy)
        RoundButton(.notes, LocalizedStringResource("В заметку", bundle: .module), isAccent: true, action: save)
        RoundButton(.close, LocalizedStringResource("Отмена", bundle: .module), action: close)
      }
      .padding(.vertical, 8)
      .padding(.leading, 16)
      .padding(.trailing, 8)
      .plate(.panel, 22, hasShadow: true)
      .padding(.horizontal, 14)
    }
  }

  /// Sizes and colors, from the environment of SwiftUI.
  struct TranscriptStyle: Equatable {
    let palette: Palette
    let theme: Theme
    let typeSize: DynamicTypeSize
    /// Of the text; the surface of the current phrase is wider.
    let margin: CGFloat = 22
    let surfaceMargin: CGFloat = 9
    let corner: CGFloat
    let textSize: CGFloat
    let labelSize: CGFloat
    /// The name of a chapter stays on the screen: it does not grow without end.
    let chapterSize: CGFloat
    let bylineHeight: CGFloat
    /// From the last line of a phrase to the end of its surface, and from there to the next one.
    let bottom: CGFloat = 12
    let gap: CGFloat = 7

    @MainActor init(_ environment: EnvironmentValues) {
      palette = environment.palette
      theme = environment.theme
      typeSize = environment.dynamicTypeSize
      corner = environment.theme.isGlass ? 20 : environment.theme.isDrawn ? 0 : 11
      let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
      func scaled(_ size: CGFloat, _ style: UIFont.TextStyle) -> CGFloat {
        UIFontMetrics(forTextStyle: style).scaledValue(for: size, compatibleWith: traits)
      }
      textSize = scaled(typeSize.isAccessibilitySize ? 17 : 19, .body)
      // A voice, a flag and a time must fit beside each other.
      labelSize = min(scaled(14, .subheadline), 30)
      chapterSize = min(scaled(17, .headline), 28)
      bylineHeight = max(44, (labelSize * 1.2 + 14).rounded(.up))
    }

    func color(_ name: Paint.Name) -> UIColor {
      let rgb = palette[name]
      return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }

    var text: [NSAttributedString.Key: Any] {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = textSize * 0.19
      paragraph.hyphenationFactor = typeSize.isAccessibilitySize ? 1 : 0
      return [
        .font: theme.uiFont(textSize), .kern: theme.isDrawn ? 0 : textSize * -0.018, .foregroundColor: color(.ink), .paragraphStyle: paragraph,
      ]
    }
  }
#endif
