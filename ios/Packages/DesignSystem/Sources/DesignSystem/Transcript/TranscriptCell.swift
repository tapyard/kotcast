#if canImport(UIKit)
  import SwiftUI
  import UIKit

  /// One phrase: the line above it, its text, and what is marked in it. All that it shows is given to it; it measures only its text.
  final class TranscriptCell: UICollectionViewCell {
    static let name = "phrase"

    struct Content {
      var number: Int
      var phrase: TranscriptPhrase
      var byline: TranscriptByline.Content
      var marks: TranscriptMarks
      var isPicked: Bool
      var spoken: String
    }

    let text = SelectableTextView()
    let byline = TranscriptByline()
    private(set) var content: Content?
    private var style: TranscriptStyle?
    private let surface = CALayer()
    private let paper = CAShapeLayer()
    private let hits = CAShapeLayer()
    private let chosen = CAShapeLayer()
    /// Changes when the shapes under the text must be drawn again.
    private var isMarked = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      for layer in [surface, paper, hits, chosen] { contentView.layer.addSublayer(layer) }
      contentView.addSubview(text)
      contentView.addSubview(byline)
      isAccessibilityElement = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
      super.prepareForReuse()
      text.letGo()
    }

    func show(_ content: Content, _ style: TranscriptStyle) {
      (self.content, self.style) = (content, style)
      byline.show(content.byline, style: style)
      text.tintColor = style.color(.accent)
      // A finger held between two phrases means the lower one; the buttons of its line lie above the text.
      text.reach = UIEdgeInsets(top: style.bylineHeight, left: 0, bottom: style.bottom, right: 0)
      text.show(Self.text(content, style), lines: 0)
      accessibilityLabel = content.spoken
      accessibilityTraits = content.byline.isCurrent ? [.button, .selected] : .button
      setNeedsLayout()
    }

    /// Muted when it was heard. On paper, and on the colour of a found word, the text is always strong.
    private static func text(_ content: Content, _ style: TranscriptStyle) -> NSAttributedString {
      let (line, marks) = (content.phrase.line, content.marks)
      let text = NSMutableAttributedString(string: line, attributes: style.text)
      guard content.byline.isHeard, !content.byline.isCurrent else { return text }
      text.addAttribute(.foregroundColor, value: style.color(.muted), range: NSRange(location: 0, length: text.length))
      let found = (marks.hits[content.number] ?? []).compactMap { NSRange($0).intersection(NSRange(location: 0, length: text.length)) }
      let saved = marks.saved.compactMap { $0.part(ofPhrase: content.number, length: text.length) }
      for part in found + saved { text.addAttribute(.foregroundColor, value: style.color(.ink), range: part) }
      return text
    }

    // MARK: - Size and places

    static func height(ofText height: CGFloat, _ style: TranscriptStyle) -> CGFloat { style.bylineHeight + height + style.bottom }

    override func accessibilityActivate() -> Bool {
      text.action()
      return true
    }

    /// Never the engine of Auto Layout: there are no constraints here.
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
      guard let style else { return attributes }
      let width = max(attributes.size.width - 2 * style.margin, 1)
      let height = text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
      attributes.size.height = Self.height(ofText: height, style)
      return attributes
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let style, let content else { return }
      contentView.frame = bounds
      let width = bounds.width - 2 * style.margin
      byline.frame = CGRect(x: style.margin, y: 0, width: width, height: style.bylineHeight)
      text.frame = CGRect(x: style.margin, y: style.bylineHeight, width: width, height: max(bounds.height - style.bylineHeight - style.bottom, 0))
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      surface.frame = bounds.insetBy(dx: style.surfaceMargin, dy: 0)
      surface.cornerRadius = style.corner
      surface.cornerCurve = .continuous
      surface.backgroundColor = content.isPicked || content.byline.isCurrent ? style.color(.wash).cgColor : nil
      surface.borderWidth = content.isPicked ? 1.5 : 0
      surface.borderColor = style.color(.accent).cgColor
      mark(content, style)
      CATransaction.commit()
    }

    private func mark(_ content: Content, _ style: TranscriptStyle) {
      let length = text.textStorage.length
      let saved = content.marks.saved.compactMap { $0.part(ofPhrase: content.number, length: length) }
      let found = content.marks.hits[content.number] ?? []
      guard isMarked || !saved.isEmpty || !found.isEmpty else { return }
      isMarked = !saved.isEmpty || !found.isEmpty
      let (papers, others, one) = (CGMutablePath(), CGMutablePath(), CGMutablePath())
      for part in saved { add(part, to: papers, corner: 0, style) }
      for hit in found {
        let isChosen =
          content.marks.chosenHit
          == TranscriptPlace(phrase: content.number, offset: hit.lowerBound)..<TranscriptPlace(phrase: content.number, offset: hit.upperBound)
        guard let part = NSRange(hit).intersection(NSRange(location: 0, length: length)) else { continue }
        add(part, to: isChosen ? one : others, corner: 4, style)
      }
      (paper.path, hits.path, chosen.path) = (papers, others, one)
      paper.fillColor = style.color(.paper).cgColor
      hits.fillColor = style.color(.hit).cgColor
      chosen.fillColor = style.color(.chosenHit).cgColor
      chosen.strokeColor = UIColor(red: 0.69, green: 0.36, blue: 0, alpha: 1).cgColor
      chosen.lineWidth = 1.5
    }

    private func add(_ part: NSRange, to path: CGMutablePath, corner: CGFloat, _ style: TranscriptStyle) {
      // Without the space between the lines, but a little more than the letters.
      let font = style.theme.uiFont(style.textSize)
      segments(of: part) { rect, baseline in
        guard rect.width > 0 else { return }
        let box = CGRect(
          x: rect.minX + text.frame.minX - 1, y: rect.minY + baseline - font.ascender + text.frame.minY - 1, width: rect.width + 2,
          height: font.lineHeight + 2)
        let radius = min(corner, box.width / 2, box.height / 2)
        path.addRoundedRect(in: box, cornerWidth: radius, cornerHeight: radius)
      }
    }

    private func segments(of part: NSRange, _ body: (CGRect, CGFloat) -> Void) {
      guard let layout = text.textLayoutManager, let storage = layout.textContentManager,
        let start = storage.location(storage.documentRange.location, offsetBy: part.location),
        let end = storage.location(start, offsetBy: part.length), let range = NSTextRange(location: start, end: end)
      else { return }
      layout.ensureLayout(for: range)
      layout.enumerateTextSegments(in: range, type: .standard) { _, rect, baseline, _ in
        body(rect, baseline)
        return true
      }
    }

    /// Of the line with this letter, from the top of the cell.
    func top(ofOffset offset: Int) -> CGFloat {
      var top: CGFloat?
      let length = text.textStorage.length
      guard offset > 0, length > 0 else { return 0 }
      segments(of: NSRange(location: min(offset, length - 1), length: 1)) { rect, _ in top = min(top ?? .infinity, rect.minY) }
      return top ?? 0
    }
  }
#endif
