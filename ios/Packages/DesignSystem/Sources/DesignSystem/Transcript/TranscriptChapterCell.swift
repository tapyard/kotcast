#if canImport(UIKit)
  import ChatLayout
  import SwiftUI
  import UIKit

  /// The name of a chapter. It stays at the top while its phrases go by, until the next one pushes it away.
  final class TranscriptChapterCell: UICollectionViewCell {
    static let name = "chapter"
    private static let lines = 2

    private let title = UILabel()
    private let mark = UIImageView()
    private let line = UIView()
    private var style: TranscriptStyle?

    override init(frame: CGRect) {
      super.init(frame: frame)
      title.numberOfLines = Self.lines
      title.lineBreakMode = .byTruncatingTail
      mark.contentMode = .center
      for view in [title, mark, line] { contentView.addSubview(view) }
      isAccessibilityElement = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// - Parameter isCurrent: it sounds now.
    func show(_ name: String, isCurrent: Bool, _ style: TranscriptStyle) {
      self.style = style
      title.attributedText = Self.text(name, style)
      mark.isHidden = !isCurrent
      if isCurrent {
        mark.image = GlyphImage.image(.waves, theme: style.theme, size: Self.markSize(style), scale: traitCollection.displayScale)
        mark.tintColor = style.color(.accent)
      }
      // The text goes by below it.
      contentView.backgroundColor = style.color(.page)
      line.backgroundColor = style.color(style.theme.isDrawn ? .frame : .line)
      accessibilityLabel = name
      accessibilityTraits = isCurrent ? [.header, .selected] : .header
      setNeedsLayout()
    }

    override func apply(_ attributes: UICollectionViewLayoutAttributes) {
      super.apply(attributes)
      // The first one is held from the start, before anything has gone below it.
      let isMoved = (superview as? UIScrollView).map { $0.contentOffset.y > 0.5 } ?? false
      line.isHidden = !((attributes as? ChatLayoutAttributes)?.isPinned == true && isMoved)
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
      attributes
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let style else { return }
      contentView.frame = bounds
      let markWidth = Self.markSize(style)
      title.frame = CGRect(x: style.margin, y: 0, width: Self.width(of: bounds.width, style), height: bounds.height)
      mark.frame = CGRect(x: bounds.width - style.margin - markWidth, y: 0, width: markWidth, height: bounds.height)
      let thin = style.theme == .pixel ? 2 : style.theme == .terminal ? 1 : 1 / max(traitCollection.displayScale, 1)
      line.frame = CGRect(x: 0, y: bounds.height - thin, width: bounds.width, height: thin)
    }

    // MARK: - Size

    static func height(of name: String, width: CGFloat, _ style: TranscriptStyle) -> CGFloat {
      let label = UILabel()
      label.numberOfLines = lines
      label.attributedText = text(name, style)
      let height = label.sizeThatFits(CGSize(width: Self.width(of: width, style), height: .greatestFiniteMagnitude)).height
      return max((height + 2 * (style.chapterSize * 0.65)).rounded(.up), 44)
    }

    /// The mark has its place also when it is not shown: the lines stay as they are.
    private static func width(of width: CGFloat, _ style: TranscriptStyle) -> CGFloat {
      max(width - 2 * style.margin - markSize(style) - 10, 1)
    }

    private static func markSize(_ style: TranscriptStyle) -> CGFloat { (style.chapterSize * 1.05).rounded() }

    private static func text(_ name: String, _ style: TranscriptStyle) -> NSAttributedString {
      NSAttributedString(
        string: name,
        attributes: [
          .font: style.theme.uiFont(style.chapterSize, .semibold), .kern: style.theme.isDrawn ? 0 : style.chapterSize * -0.018,
          .foregroundColor: style.color(.ink),
        ])
    }
  }
#endif
