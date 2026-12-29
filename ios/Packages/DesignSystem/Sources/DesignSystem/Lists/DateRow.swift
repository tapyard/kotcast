import SwiftUI

/// A day in a `Card`; pressed, the calendar of the system opens.
public struct DateRow: View {
  @Environment(\.theme) private var theme
  private let title: LocalizedStringResource
  @Binding private var date: Date
  private let days: ClosedRange<Date>

  public init(_ title: LocalizedStringResource, date: Binding<Date>, in days: ClosedRange<Date>) {
    self.title = title
    _date = date
    self.days = days
  }

  public var body: some View {
    DatePicker(selection: $date, in: days, displayedComponents: .date) { Words(title).textRole(.body).foregroundStyle(.ink) }
      .datePickerStyle(.compact)
      .tint(Paint(name: .accent))
      .padding(.vertical, 7)
      .frame(minHeight: theme.isGlass ? 52 : 46)
  }
}
