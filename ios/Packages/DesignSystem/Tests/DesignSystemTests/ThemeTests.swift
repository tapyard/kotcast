import Testing

@testable import DesignSystem

@Test func classicIsAlwaysThere() {
  #expect(Theme.available.contains(.classic))
}
