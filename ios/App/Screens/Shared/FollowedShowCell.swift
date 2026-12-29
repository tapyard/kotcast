import DesignSystem
import Library
import SwiftUI

/// A podcast the listener follows, with its latest episode. A view of its own, so that a download redraws only its row.
struct FollowedShowCell: View {
  var show: Show
  var latest: EpisodeItem?
  @Environment(AppModel.self) private var app

  var body: some View {
    ShowRow(name: show.title, latest: latest.map { app.rowData($0) }, cover: app.covers.image(show.artworkURL)) {
      app.router.push(.show(show.id))
    }
    .heldMenu(ShowMenu(show: show, app: app))
  }
}
