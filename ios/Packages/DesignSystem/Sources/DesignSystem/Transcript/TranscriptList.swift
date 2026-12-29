#if canImport(UIKit)
  import ChatLayout
  import SwiftUI
  import UIKit

  struct TranscriptList: UIViewRepresentable {
    var phrases: [TranscriptPhrase]
    var chapters: [TranscriptChapter]
    var currentChapter: Int?
    var voiceNames: [Int: String]
    var marks: TranscriptMarks
    var isFollowing: Bool
    var target: TranscriptText.Target?
    var bottomInset: CGFloat
    var actions: TranscriptText.Actions
    @Binding var picked: ClosedRange<Int>?

    func makeUIView(context: Context) -> TranscriptListView { TranscriptListView() }

    func updateUIView(_ view: TranscriptListView, context: Context) {
      view.actions = actions
      view.pick = { [$picked] in $picked.wrappedValue = $0 }
      view.isStill = context.environment.accessibilityReduceMotion
      view.show(
        phrases, chapters: chapters, currentChapter: currentChapter, voiceNames: voiceNames, marks: marks, picked: picked,
        style: TranscriptStyle(context.environment), bottomInset: bottomInset)
      view.move(isFollowing: isFollowing, target: target)
    }
  }

  /// The phrases as cells of a collection, in the layout of ChatLayout: cells of any height, new ones at the end while it scrolls, and the
  /// names of the chapters held at the top.
  ///
  /// Nobody but UIKit decides about the touches that scroll: a text view that asked `isDragging` here once refused them for good.
  final class TranscriptListView: UIView, UICollectionViewDataSource, UICollectionViewDelegate, ChatLayoutDelegate, UIGestureRecognizerDelegate {
    var actions: TranscriptText.Actions?
    var pick: (ClosedRange<Int>?) -> Void = { _ in }
    /// Reduce Motion.
    var isStill = false

    private let layout = CollectionViewChatLayout()
    private let list: Touched
    private var phrases: [TranscriptPhrase] = []
    private var chapters: [TranscriptChapter] = []
    private var currentChapter: Int?
    private var rows = TranscriptRows()
    private var voiceNames: [Int: String] = [:]
    private var marks = TranscriptMarks()
    private var picked: ClosedRange<Int>?
    private var style: TranscriptStyle?
    /// By rows. Of cells that were on the screen in this width and style. The others are guessed.
    private var heights: [Int: CGFloat] = [:]
    private var laidOutWidth: CGFloat = 0

    private var isFollowing = false
    private var followed: Int?
    private var target: TranscriptText.Target?
    /// To be done as soon as there is a size and a text.
    private var pending: Goal?

    private struct Goal {
      var place: TranscriptPlace
      /// How far below the top the phrase is to stand; `nil`: a third of what is seen.
      var top: CGFloat?
    }

    /// Knows whether the last touch has only stopped the text.
    private final class Touched: UICollectionView {
      private(set) var wasMoving = false

      override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.type == .touches { wasMoving = isDecelerating }
        return super.hitTest(point, with: event)
      }
    }

    init() {
      list = Touched(frame: .zero, collectionViewLayout: layout)
      super.init(frame: .zero)
      list.register(TranscriptCell.self, forCellWithReuseIdentifier: TranscriptCell.name)
      list.register(TranscriptChapterCell.self, forCellWithReuseIdentifier: TranscriptChapterCell.name)
      list.dataSource = self
      list.delegate = self
      layout.delegate = self
      list.backgroundColor = .clear
      list.alwaysBounceVertical = true
      list.contentInsetAdjustmentBehavior = .never
      list.keyboardDismissMode = .onDrag
      list.allowsSelection = false
      layout.settings.additionalInsets.bottom = 28
      addSubview(list)
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
      tap.delegate = self
      list.addGestureRecognizer(tap)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: - Content

    func show(
      _ new: [TranscriptPhrase], chapters newChapters: [TranscriptChapter], currentChapter: Int?, voiceNames: [Int: String],
      marks: TranscriptMarks, picked: ClosedRange<Int>?, style: TranscriptStyle, bottomInset: CGFloat
    ) {
      let isRestyled = style != self.style
      let isChanged =
        marks != self.marks || voiceNames != self.voiceNames || picked != self.picked || phrases != new || currentChapter != self.currentChapter
      (self.style, self.marks, self.voiceNames, self.picked, self.currentChapter) = (style, marks, voiceNames, picked, currentChapter)
      layout.settings.interItemSpacing = style.gap
      // The name of a chapter would be held below it.
      layout.settings.additionalInsets.top = newChapters.isEmpty ? 8 : 0
      if list.contentInset.bottom != bottomInset {
        list.contentInset.bottom = bottomInset
        list.verticalScrollIndicatorInsets.bottom = bottomInset
      }
      let isLonger = new.count != phrases.count || newChapters != chapters
      let newRows = isLonger ? TranscriptRows(phrases: new.count, chapters: newChapters) : rows
      if isRestyled || !isContinued(by: new) || !newRows.all.starts(with: rows.all) || !newChapters.starts(with: chapters) {
        let held = pending == nil && !phrases.isEmpty ? topPhrase : nil
        (phrases, chapters, rows) = (new, newChapters, newRows)
        heights = [:]
        list.reloadData()
        if isFollowing, let current = marks.current {
          pending = pending ?? Goal(place: TranscriptPlace(phrase: current, offset: 0))
        } else if let held, new.indices.contains(held.place.phrase) {
          pending = held
        }
        setNeedsLayout()
        return
      }
      let count = rows.all.count
      (phrases, chapters, rows) = (new, newChapters, newRows)
      if rows.all.count > count {
        // What is on the screen stays where it is, also under a finger.
        UIView.performWithoutAnimation {
          list.insertItems(at: (count..<rows.all.count).map { IndexPath(item: $0, section: 0) })
        }
      }
      if isChanged { refresh() }
    }

    /// The same text, perhaps with more of it at the end, or with voices now.
    private func isContinued(by new: [TranscriptPhrase]) -> Bool {
      !phrases.isEmpty && new.count >= phrases.count && zip(phrases, new).allSatisfy { $0.text == $1.text }
    }

    /// Only what is on the screen: the height of a phrase does not depend on its marks.
    private func refresh() {
      for cell in list.visibleCells {
        if let place = list.indexPath(for: cell) { fill(cell, at: place.item) }
      }
    }

    private func fill(_ cell: UICollectionViewCell, at row: Int) {
      guard rows.all.indices.contains(row) else { return }
      switch rows.all[row] {
      case .phrase(let phrase): if let cell = cell as? TranscriptCell { fill(cell, phrase) }
      case .chapter(let chapter):
        guard let cell = cell as? TranscriptChapterCell, let style else { return }
        cell.show(chapters[chapter].title, isCurrent: chapter == currentChapter, style)
      }
    }

    private func fill(_ cell: TranscriptCell, _ number: Int) {
      guard let style else { return }
      let phrase = phrases[number]
      cell.show(
        TranscriptCell.Content(
          number: number, phrase: phrase,
          byline: TranscriptByline.Content(
            time: Format.clock(phrase.start), voice: phrase.voice.map(voiceName), notes: marks.savedCount(number),
            // The time only when it says more than that of the phrase.
            flag: marks.flag?.phrase == number
              ? marks.flag.map { Int($0.time) == Int(phrase.start) || style.typeSize.isAccessibilitySize ? "" : Format.clock($0.time) } : nil,
            isCurrent: number == marks.current, isHeard: marks.isHeard(number)),
          marks: marks, isPicked: picked?.contains(number) == true, spoken: spoken(number)), style)
      cell.byline.openVoice = { [weak self] in if let voice = phrase.voice { self?.actions?.nameVoice(voice) } }
      cell.byline.openNotes = { [weak self] in self?.actions?.openNotes(number) }
      cell.text.action = { [weak self] in self?.press(number) }
      cell.text.menu = { [weak self, weak cell] range in self?.menu(number, range, cell) ?? [] }
      cell.accessibilityCustomActions = spokenActions(number)
    }

    private func voiceName(_ voice: Int) -> String { voiceNames[voice] ?? String(localized: "Голос \(voice)", bundle: .module) }

    func collectionView(_ list: UICollectionView, numberOfItemsInSection section: Int) -> Int { rows.all.count }

    func collectionView(_ list: UICollectionView, cellForItemAt place: IndexPath) -> UICollectionViewCell {
      let name = rows.isChapter(place.item) ? TranscriptChapterCell.name : TranscriptCell.name
      let cell = list.dequeueReusableCell(withReuseIdentifier: name, for: place)
      fill(cell, at: place.item)
      return cell
    }

    func collectionView(_ list: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt place: IndexPath) {
      (cell as? TranscriptCell)?.text.letGo()
    }

    func pinningTypeForItem(_ layout: CollectionViewChatLayout, at place: IndexPath) -> ChatItemPinningType? {
      rows.isChapter(place.item) ? .top : nil
    }

    // MARK: - Heights

    func sizeForItem(_ layout: CollectionViewChatLayout, at place: IndexPath) -> ItemSize {
      let width = list.bounds.width
      if let style, rows.all.indices.contains(place.item), case .chapter(let chapter) = rows.all[place.item] {
        let height = heights[place.item] ?? TranscriptChapterCell.height(of: chapters[chapter].title, width: width, style)
        heights[place.item] = height
        return .exact(CGSize(width: width, height: height))
      }
      return .estimated(CGSize(width: width, height: heights[place.item] ?? rows.phrase(at: place.item).map(guess) ?? 100))
    }

    /// A chapter ends with a little more room.
    func interItemSpacing(_ layout: CollectionViewChatLayout, after place: IndexPath) -> CGFloat? {
      rows.isChapter(place.item + 1) ? style.map { $0.gap * 2 } : nil
    }

    func collectionView(_ list: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt place: IndexPath) {
      heights[place.item] = cell.frame.height
    }

    /// By the number of letters: good enough for the scroll bar. The cell tells its true height before it is seen.
    private func guess(_ number: Int) -> CGFloat {
      guard let style, phrases.indices.contains(number) else { return 100 }
      let letter = style.textSize * (style.theme.isGlass || style.theme == .classic ? 0.52 : 0.6)
      let lines = max((CGFloat(phrases[number].text.count) * letter / max(list.bounds.width - 2 * style.margin, 1)).rounded(.up), 1)
      return TranscriptCell.height(ofText: lines * style.textSize * 1.39, style)
    }

    // MARK: - Scrolling

    func move(isFollowing: Bool, target: TranscriptText.Target?) {
      let hasBegun = isFollowing && !self.isFollowing
      self.isFollowing = isFollowing
      if let target, target != self.target, phrases.indices.contains(target.place.phrase) {
        self.target = target
        go(to: target.place)
      } else if isFollowing, let current = marks.current, hasBegun || current != followed, SelectableTextView.selecting == nil, picked == nil {
        go(to: TranscriptPlace(phrase: current, offset: 0))
      }
      if isFollowing { followed = marks.current }
    }

    private func go(to place: TranscriptPlace) {
      if list.bounds.height > 0, laidOutWidth == bounds.width, pending == nil {
        scroll(to: Goal(place: place), isAnimated: !isStill)
      } else {
        pending = Goal(place: place)
        setNeedsLayout()
      }
    }

    private func scroll(to goal: Goal, isAnimated: Bool) {
      guard let row = rows.row(ofPhrase: goal.place.phrase), list.numberOfItems(inSection: 0) == rows.all.count else { return }
      let path = IndexPath(item: row, section: 0)
      func wanted() -> CGFloat? {
        guard let frame = layout.layoutAttributesForItem(at: path)?.frame else { return nil }
        let inside = (list.cellForItem(at: path) as? TranscriptCell)?.top(ofOffset: goal.place.offset) ?? 0
        let above = goal.top ?? (list.bounds.height - list.contentInset.bottom) / 3
        let last = max(layout.collectionViewContentSize.height + list.contentInset.bottom - list.bounds.height, 0)
        return min(max(frame.minY + inside - above, 0), last)
      }
      list.layoutIfNeeded()
      guard let first = wanted() else { return }
      if isAnimated, abs(first - list.contentOffset.y) < list.bounds.height * 1.5 {
        return list.setContentOffset(CGPoint(x: 0, y: first), animated: true)
      }
      // Heights of what was never on the screen are guessed: after a leap the place may stand elsewhere.
      var offset = first
      for _ in 0..<8 {
        list.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
        list.layoutIfNeeded()
        guard let next = wanted(), abs(next - list.contentOffset.y) > 0.5 else { break }
        offset = next
      }
    }

    /// The first phrase that is seen whole, and where it stands.
    private var topPhrase: Goal? {
      for path in list.indexPathsForVisibleItems.sorted() {
        guard let phrase = rows.phrase(at: path.item), let frame = layout.layoutAttributesForItem(at: path)?.frame else { continue }
        let top = frame.minY - list.contentOffset.y
        if top >= -1 { return Goal(place: TranscriptPlace(phrase: phrase, offset: 0), top: top) }
      }
      return nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if list.frame != bounds {
        if laidOutWidth != bounds.width {
          // Other lines.
          if laidOutWidth > 0, pending == nil {
            pending = isFollowing ? marks.current.map { Goal(place: TranscriptPlace(phrase: $0, offset: 0)) } : topPhrase
          }
          heights = [:]
          laidOutWidth = bounds.width
          list.frame = bounds
          list.reloadData()
        } else {
          list.frame = bounds
        }
      }
      guard bounds.height > 0, let goal = pending, !phrases.isEmpty else { return }
      pending = nil
      scroll(to: goal, isAnimated: false)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { actions?.dragged() }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
      actions?.dragged()
      return true
    }

    // MARK: - Fingers

    /// On a phrase. The text of it asks here itself; the rest of the cell by `tapped`.
    private func press(_ number: Int) {
      guard !list.wasMoving, phrases.indices.contains(number) else { return }
      if let selecting = SelectableTextView.selecting { return selecting.letGo() }
      if let picked { pick(TranscriptPick.after(tap: number, picked: picked)) } else { actions?.play(number) }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
      if let phrase = list.indexPathForItem(at: tap.location(in: list)).flatMap({ rows.phrase(at: $0.item) }) { press(phrase) }
    }

    /// Only of the tap: its view is the list, but its delegate is not.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      var view = touch.view
      while let current = view, current !== list {
        // Under the name of a chapter goes a phrase that nobody means.
        if current is UIControl || current is UITextView || current is TranscriptChapterCell { return false }
        view = current.superview
      }
      return true
    }

    private func menu(_ number: Int, _ range: NSRange, _ cell: TranscriptCell?) -> [UIMenuElement] {
      guard range.length > 0 else { return [] }
      return [
        UIAction(title: String(localized: "В заметку", bundle: .module)) { [weak self, weak cell] _ in
          cell?.text.letGo()
          self?.actions?.save(
            TranscriptPlace(phrase: number, offset: range.location)..<TranscriptPlace(phrase: number, offset: range.upperBound))
        },
        UIAction(title: String(localized: "Выделить фразы", bundle: .module)) { [weak self, weak cell] _ in
          cell?.text.letGo()
          self?.actions?.dragged()
          self?.pick(number...number)
        },
      ]
    }

    // MARK: - VoiceOver

    private func spoken(_ number: Int) -> String {
      let item = phrases[number]
      let words = String(localized: "Воспроизвести с \(Format.clock(item.start)). \(item.text)", bundle: .module)
      let voiced = [item.voice.map(voiceName), words].compactMap(\.self).joined(separator: ". ")
      return marks.isHeard(number) ? String(localized: "Прослушано. \(voiced)", bundle: .module) : voiced
    }

    private func spokenActions(_ number: Int) -> [UIAccessibilityCustomAction] {
      let length = phrases[number].text.utf16.count
      guard length > 0 else { return [] }
      func action(_ name: String.LocalizationValue, _ act: @escaping @MainActor (TranscriptText.Actions) -> Void) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: String(localized: name, bundle: .module)) { [weak self] _ in
          if let actions = self?.actions { act(actions) }
          return true
        }
      }
      var all = [
        action("В заметку") { $0.save(TranscriptPlace(phrase: number, offset: 0)..<TranscriptPlace(phrase: number, offset: length)) }
      ]
      if marks.savedCount(number) > 0 { all.append(action("Сохранённые фрагменты") { $0.openNotes(number) }) }
      if let voice = phrases[number].voice { all.append(action("Чей это голос?") { $0.nameVoice(voice) }) }
      return all
    }
  }
#endif
