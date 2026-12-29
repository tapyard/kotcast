#if canImport(UIKit)
  import SwiftUI
  import UIKit

  /// A name that is a button and a text: a tap presses it, a held finger selects words of it to copy. A `Text` can only be copied whole.
  ///
  /// It must not stand inside a `Button`, which would feel the held finger too. VoiceOver does not see it: the view around it speaks.
  struct SelectableWords: UIViewRepresentable {
    @Environment(\.theme) private var theme
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var scaled: CGFloat
    private let text: String
    private let role: TextRole
    private let alignment: NSTextAlignment
    private let lines: Int
    private let action: () -> Void

    /// - Parameter lines: 0 for as many as there are. What is cut off is still copied with «Выбрать все».
    init(_ text: String, _ role: TextRole, alignment: NSTextAlignment = .natural, lines: Int = 0, action: @escaping () -> Void) {
      self.text = text
      self.role = role
      self.alignment = alignment
      self.lines = lines
      self.action = action
      _scaled = ScaledMetric(wrappedValue: role.size, relativeTo: role.style)
    }

    func makeUIView(context: Context) -> SelectableTextView { SelectableTextView() }

    func updateUIView(_ view: SelectableTextView, context: Context) {
      let size = theme.textSize(min(scaled, role.limit), of: role)
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = alignment
      paragraph.lineSpacing = size * role.leading
      paragraph.hyphenationFactor = typeSize.isAccessibilitySize ? 1 : 0
      let ink = palette[.ink], accent = palette[.accent]
      view.action = action
      view.tintColor = UIColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 1)
      view.show(
        NSAttributedString(
          string: text,
          attributes: [
            .font: font(size), .kern: theme.isDrawn ? 0 : size * role.tracking, .paragraphStyle: paragraph,
            .foregroundColor: UIColor(red: ink.red, green: ink.green, blue: ink.blue, alpha: 1),
          ]), lines: lines)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableTextView, context: Context) -> CGSize? {
      let most = proposal.width.map { $0.isFinite ? $0 : 10_000 } ?? 10_000
      let size = uiView.sizeThatFits(CGSize(width: most, height: .greatestFiniteMagnitude))
      return CGSize(width: min(size.width.rounded(.up), most), height: size.height.rounded(.up))
    }

    /// As `Theme.font` for a `Text`.
    private func font(_ size: CGFloat) -> UIFont {
      let weight: UIFont.Weight = role.weight == .semibold ? .semibold : role.weight == .medium ? .medium : role.weight == .bold ? .bold : .regular
      return switch theme {
      case .glass, .classic: .systemFont(ofSize: size, weight: weight)
      case .terminal: .monospacedSystemFont(ofSize: size, weight: weight)
      case .pixel: PixelFont.uiFont(size, isBold: weight != .regular)
      }
    }
  }

  final class SelectableTextView: UITextView, UITextViewDelegate, UIGestureRecognizerDelegate {
    /// The one with selected words: until they are let go nothing around it is dragged away.
    static private(set) weak var selecting: SelectableTextView?

    var action: () -> Void = {}
    /// More entries for the menu over selected words, before those of the system.
    var menu: (NSRange) -> [UIMenuElement] = { _ in [] }
    /// So far outside itself it feels a finger too.
    var reach = UIEdgeInsets.zero
    private var hadSelection = false
    /// As it was given: the view adds attributes of its own to it.
    private var shown: NSAttributedString?
    private lazy var outside = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))

    init() {
      super.init(frame: .zero, textContainer: nil)
      isEditable = false
      isScrollEnabled = false
      dataDetectorTypes = []
      backgroundColor = .clear
      textContainerInset = .zero
      textContainer.lineFragmentPadding = 0
      textContainer.lineBreakMode = .byTruncatingTail
      textDragInteraction?.isEnabled = false
      setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      isAccessibilityElement = false
      accessibilityElementsHidden = true
      delegate = self
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
      tap.delegate = self
      addGestureRecognizer(tap)
      outside.cancelsTouchesInView = false
      outside.delegate = self
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The same text is not set again: that would take the selection away.
    func show(_ new: NSAttributedString, lines: Int) {
      if textContainer.maximumNumberOfLines != lines { textContainer.maximumNumberOfLines = lines }
      guard shown?.isEqual(to: new) != true else { return }
      let isSameText = shown?.string == new.string
      shown = new
      if isSameText {
        // Other colors: selected words stay selected.
        textStorage.beginEditing()
        new.enumerateAttributes(in: NSRange(location: 0, length: new.length)) { attributes, range, _ in
          textStorage.setAttributes(attributes, range: range)
        }
        textStorage.endEditing()
        return
      }
      attributedText = new
      letGo()
      invalidateIntrinsicContentSize()
    }

    func letGo() {
      if selectedRange.length > 0 { selectedRange = NSRange(location: 0, length: 0) }
      if isFirstResponder { resignFirstResponder() }
      if Self.selecting === self { Self.selecting = nil }
      outside.view?.removeGestureRecognizer(outside)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
      guard selectedRange.length > 0 else {
        if Self.selecting === self { Self.selecting = nil }
        return
      }
      Self.selecting = self
      if outside.view == nil { window?.addGestureRecognizer(outside) }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      bounds.inset(by: UIEdgeInsets(top: -reach.top, left: -reach.left, bottom: -reach.bottom, right: -reach.right)).contains(point)
        || super.point(inside: point, with: event)
    }

    override func willMove(toWindow new: UIWindow?) {
      super.willMove(toWindow: new)
      if new == nil { letGo() }
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
      UIMenu(children: menu(range) + suggestedActions)
    }

    override func copy(_ sender: Any?) {
      super.copy(sender)
      letGo()
    }

    @objc private func tapped() {
      if hadSelection { return letGo() }
      // The finger that has just selected a word goes up.
      if selectedRange.length == 0 { action() }
    }

    /// The menu over the text is outside too, and wants the selection a moment longer.
    @objc private func tappedOutside() {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.letGo() }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      if recognizer === outside { return !bounds.contains(touch.location(in: self)) }
      hadSelection = selectedRange.length > 0
      return true
    }

    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
  }
#endif
