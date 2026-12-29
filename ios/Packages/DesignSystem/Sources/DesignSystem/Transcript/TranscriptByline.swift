#if canImport(UIKit)
  import SwiftUI
  import UIKit

  /// The line above a phrase: whose voice it is, the marks, the time at the right. In UIKit, as it is made anew while the text scrolls.
  final class TranscriptByline: UIView {
    struct Content: Equatable {
      var time: String
      var voice: String?
      /// Saved fragments in the phrase.
      var notes = 0
      /// Empty: the flag stands exactly here; `nil`: not here.
      var flag: String?
      var isCurrent = false
      var isHeard = false
    }

    var openVoice: () -> Void = {}
    var openNotes: () -> Void = {}
    private var content: Content?
    private var style: TranscriptStyle?
    private let voice = UIButton(type: .custom)
    private let notes = UIButton(type: .custom)
    private let notesPaper = UIView()
    private let flag = UIButton(type: .custom)
    private let time = UIButton(type: .custom)

    override init(frame: CGRect) {
      super.init(frame: frame)
      notesPaper.isUserInteractionEnabled = false
      notesPaper.layer.cornerRadius = 7
      (flag.isUserInteractionEnabled, time.isUserInteractionEnabled) = (false, false)
      voice.addAction(UIAction { [weak self] _ in self?.openVoice() }, for: .touchUpInside)
      notes.addAction(UIAction { [weak self] _ in self?.openNotes() }, for: .touchUpInside)
      for view in [notesPaper, voice, notes, flag, time] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    func show(_ content: Content, style: TranscriptStyle) {
      guard content != self.content || style != self.style else { return }
      (self.content, self.style) = (content, style)
      let quiet: Paint.Name = content.isCurrent ? .accent : .muted
      set(voice, content.voice, .forward, 12, isIconLast: true, .semibold, quiet)
      set(notes, content.notes > 1 ? "\(content.notes)" : content.notes == 1 ? "" : nil, .notes, 18, .medium, .gold)
      set(flag, content.flag, .flag, 16, .semibold, .accent)
      let mark: Icon.Name? = content.flag == "" ? .flag : content.isCurrent ? .waves : content.isHeard ? .check : nil
      set(time, content.time, mark, 15, .medium, content.flag == "" ? .accent : quiet)
      if content.flag == "" { flag.isHidden = true }
      notesPaper.isHidden = notes.isHidden
      notesPaper.backgroundColor = style.color(.paper)
      notesPaper.layer.cornerRadius = style.theme.isDrawn ? 0 : 7
      setNeedsLayout()
    }

    private func set(
      _ button: UIButton, _ title: String?, _ icon: Icon.Name?, _ size: CGFloat, isIconLast: Bool = false, _ weight: UIFont.Weight,
      _ color: Paint.Name
    ) {
      button.isHidden = title == nil
      guard let title, let style else { return }
      var look = UIButton.Configuration.plain()
      look.contentInsets = .zero
      look.imagePadding = title.isEmpty ? 0 : 5
      look.imagePlacement = isIconLast ? .trailing : .leading
      look.titleLineBreakMode = .byTruncatingTail
      look.baseForegroundColor = style.color(color)
      look.image = icon.flatMap { GlyphImage.image($0, theme: style.theme, size: (size * min(style.labelSize / 14, 1.6)).rounded(), scale: traitCollection.displayScale) }
      let font =
        style.theme.isDrawn
        ? style.theme.uiFont(style.labelSize, weight) : UIFont.monospacedDigitSystemFont(ofSize: style.labelSize, weight: weight)
      look.attributedTitle = title.isEmpty ? nil : AttributedString(title, attributes: AttributeContainer([.font: font]))
      button.configuration = look
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      func width(_ view: UIView) -> CGFloat {
        view.isHidden ? 0 : view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width.rounded(.up)
      }
      let (all, middle) = (bounds.width, bounds.height)
      let timeWidth = width(time)
      time.frame = CGRect(x: all - timeWidth, y: 0, width: timeWidth, height: middle)
      let flagWidth = width(flag)
      let notesWidth = notes.isHidden ? 0 : max(width(notes) + 8, 26)
      var room = all - timeWidth - 8
      if !flag.isHidden { room -= flagWidth + 8 }
      if !notes.isHidden { room -= notesWidth + 8 }
      var x: CGFloat = 0
      if !voice.isHidden {
        let own = max(min(width(voice), room), 0)
        voice.frame = CGRect(x: 0, y: 0, width: own, height: middle)
        x = own + 8
      }
      if !notes.isHidden {
        let paper = CGRect(x: x, y: (middle - 26 * scale) / 2, width: max(notesWidth, 26 * scale), height: 26 * scale)
        notesPaper.frame = paper
        // The finger needs more than what is seen.
        notes.frame = CGRect(x: paper.midX - max(paper.width, 44) / 2, y: 0, width: max(paper.width, 44), height: middle)
        x = paper.maxX + 8
      }
      flag.frame = CGRect(x: x, y: 0, width: flagWidth, height: middle)
    }

    private var scale: CGFloat { min((style?.labelSize ?? 14) / 14, 1.5) }

    /// Between the buttons it is a part of the phrase.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let view = super.hitTest(point, with: event)
      return view === self ? nil : view
    }
  }

  /// The icons of the app for views of UIKit.
  @MainActor enum GlyphImage {
    private struct Key: Hashable {
      var name: Icon.Name
      var theme: Theme
      var size: CGFloat
    }
    private static var images: [Key: UIImage] = [:]

    static func image(_ name: Icon.Name, theme: Theme, size: CGFloat, scale: CGFloat) -> UIImage? {
      let key = Key(name: name, theme: theme, size: size)
      if let known = images[key] { return known }
      let renderer = ImageRenderer(content: Icon(name, size: size).environment(\.theme, theme).foregroundStyle(.black))
      renderer.scale = max(scale, 1)
      let image = renderer.uiImage?.withRenderingMode(.alwaysTemplate)
      images[key] = image
      return image
    }
  }
#endif
