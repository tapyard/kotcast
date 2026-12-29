import DesignSystem
import Library
import SwiftUI

/// An episode in a list, with its cover and what is on disk. A view of its own, so that a download redraws only its row.
struct EpisodeCell: View {
  enum Kind { case list, next, queue, pick }

  @Environment(AppModel.self) private var app
  private let item: EpisodeItem
  private let kind: Kind
  private let isQueued: Bool
  private let isOwn: Bool
  @Environment(\.isOnShowPage) private var isOnShowPage

  /// - Parameters:
  ///   - isQueued: for `.pick`.
  ///   - isOwn: a file of a book stands for itself: in a list of texts each has its own.
  init(_ item: EpisodeItem, _ kind: Kind = .list, isQueued: Bool = false, isOwn: Bool = false) {
    self.item = item
    self.kind = kind
    self.isQueued = isQueued
    self.isOwn = isOwn && item.book != nil
  }

  /// «Дальше» in the player: the next part of the book that is there, and not the book.
  private var isNextPart: Bool { kind == .next && item.book != nil && app.bookInPlayer == item.showID && !app.isOpen(file: item.id) }

  var body: some View {
    EpisodeRow(data, variant: variant) {
      if kind == .pick { app.pick(item.id, isQueued: isQueued) } else { app.router.push(isOwn ? .episode(item.id) : app.page(of: item)) }
    } action: {
      switch kind {
      case .list where isOwn: app.play(file: item.id)
      case .next where isNextPart: app.play(part: item.id, of: item.showID)
      case .list, .next: app.play(item.id)
      case .queue: app.toggleQueue(item.id, isQueued: true)
      case .pick: app.pick(item.id, isQueued: isQueued)
      }
    }
    // Where a press only picks there is nothing else to do.
    .modifier(HeldEpisode(item: item, namesShow: !isOnShowPage, isOn: kind != .pick, isOwn: isOwn))
  }

  private var data: EpisodeRowData {
    var data = app.rowData(item, isFile: isNextPart || isOwn)
    if isOwn { data.work = item.showTitle }
    return data
  }

  private var variant: EpisodeRow.Variant {
    switch kind {
    case .list: .list(isPlaying: isOwn ? app.isPlaying(file: item.id) : app.isPlaying(item.id))
    case .next: .next(isPlaying: !isNextPart && app.isPlaying(item.id))
    case .queue: .queue
    case .pick: .pick(isChosen: isQueued)
    }
  }
}

struct HeldEpisode: ViewModifier {
  var item: EpisodeItem
  var namesShow = true
  var isOn = true
  var isOwn = false
  @Environment(AppModel.self) private var app

  func body(content: Content) -> some View {
    if !isOn {
      content
    } else if item.book != nil, !isOwn {
      content.heldMenu(BookMenu(item, in: app))
    } else {
      content.heldMenu(EpisodeMenu(item, namesShow: namesShow, in: app))
    }
  }
}

extension EnvironmentValues {
  @Entry var isOnShowPage = false
}
