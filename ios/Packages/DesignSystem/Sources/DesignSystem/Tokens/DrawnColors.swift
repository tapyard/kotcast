/// The colors of «Терминал» and «Пиксель-арт», in the light and in the dark.
extension Palette {
  static func drawn(_ name: Paint.Name, isPixel: Bool, isDark: Bool) -> RGB {
    let row = isPixel ? pixel(name) : terminal(name)
    return RGB(isDark ? row.dark : row.light)
  }

  /// Dark: green phosphor, amber for what can be pressed. Light: a printout.
  private static func terminal(_ name: Paint.Name) -> (light: UInt32, dark: UInt32) {
    switch name {
    case .ink: (0x1B291E, 0x9CF7B4)
    case .page, .grouped: (0xF7F2E4, 0x050D08)
    case .muted: (0x515C4C, 0x66C587)
    case .sub: (0x465242, 0x7FDB9D)
    case .line: (0xC4BFA9, 0x24573A)
    case .frame: (0x8B8E77, 0x37835A)
    case .shade: (0xC4BFA9, 0x24573A)
    case .soft: (0xEEE8D6, 0x0C1C12)
    case .accent: (0x8F3600, 0xFFC14D)
    case .wash: (0xF6E0C4, 0x33270B)
    case .danger: (0xA81B2C, 0xFF9385)
    case .chrome: (0xF1EBDA, 0x09150D)
    case .loaded: (0x8E937C, 0x4C9E69)
    case .missing: (0xD9D3BE, 0x173B26)
    case .panel: (0xFBF7EB, 0x09150D)
    case .track: (0xE0D9C4, 0x10291A)
    case .raised: (0xFFFDF6, 0x256B41)
    case .paper: (0xFFE79A, 0x4A3B0C)
    case .gold: (0x7A4A00, 0xFFD873)
    case .hit: (0xFFDA70, 0x453700)
    case .chosenHit: (0xFFC75A, 0x603C00)
    }
  }

  /// Dark: a night with gold. Light: paper with blue.
  private static func pixel(_ name: Paint.Name) -> (light: UInt32, dark: UInt32) {
    switch name {
    case .ink: (0x2A1E45, 0xFFF6E0)
    case .page, .grouped: (0xFFF8E3, 0x17132B)
    case .muted: (0x5D5278, 0xB9B0D6)
    case .sub: (0x51466C, 0xCFC8E6)
    case .line: (0xCDBFD3, 0x4A4176)
    case .frame: (0x2A1E45, 0x8A7FC0)
    case .shade: (0xB9A6C6, 0x07050F)
    case .soft: (0xF5E9CB, 0x2A2350)
    case .accent: (0x1F50BD, 0xFFCB3D)
    case .wash: (0xD8E4FF, 0x4B3B1C)
    case .danger: (0xB3202F, 0xFF9AA1)
    case .chrome: (0xFBF0D2, 0x211B40)
    case .loaded: (0x9A8BB4, 0x8074BE)
    case .missing: (0xE2D6C6, 0x3A3164)
    case .panel: (0xFFFCF0, 0x211B40)
    case .track: (0xE5D8B6, 0x352C61)
    case .raised: (0xFFFFFF, 0x7061B5)
    case .paper: (0xFFE79A, 0x5C4515)
    case .gold: (0x7A4A00, 0xFFDA72)
    case .hit: (0xFFDF80, 0x524008)
    case .chosenHit: (0xFFC95C, 0x6B3C00)
    }
  }
}
