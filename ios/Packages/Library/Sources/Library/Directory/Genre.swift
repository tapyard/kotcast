import Foundation

/// The genres of Apple Podcasts; Podcast Index has the same numbers.
public struct Genre: Identifiable, Hashable, Sendable {
  public var id: Int
  public var name: String

  private init(_ id: Int, _ russian: String, _ english: String) {
    self.id = id
    name = InterfaceLanguage.text(russian, english)
  }

  /// In the order of Apple.
  public static let all = [
    Genre(1301, "Творчество", "Arts"),
    Genre(1321, "Бизнес", "Business"),
    Genre(1303, "Юмор", "Comedy"),
    Genre(1304, "Образование", "Education"),
    Genre(1483, "Художественная литература", "Fiction"),
    Genre(1511, "Государство", "Government"),
    Genre(1512, "Здоровье и фитнес", "Health & Fitness"),
    Genre(1487, "История", "History"),
    Genre(1305, "Дети и семья", "Kids & Family"),
    Genre(1502, "Досуг", "Leisure"),
    Genre(1310, "Музыка", "Music"),
    Genre(1489, "Новости", "News"),
    Genre(1314, "Религия и духовность", "Religion & Spirituality"),
    Genre(1533, "Наука", "Science"),
    Genre(1324, "Общество и культура", "Society & Culture"),
    Genre(1545, "Спорт", "Sports"),
    Genre(1309, "ТВ и кино", "TV & Film"),
    Genre(1318, "Технологии", "Technology"),
    Genre(1488, "Тру-крайм", "True Crime"),
  ]

  /// Of the numbers of a show, only whole genres.
  public static func names(of ids: [Int]) -> [String] {
    ids.compactMap { id in all.first { $0.id == id }?.name }
  }
}

/// The countries Apple Podcasts has a directory for.
public struct DirectoryCountry: Identifiable, Hashable, Sendable {
  /// `RU`
  public var id: String
  public var name: String

  public init(_ id: String) {
    self.id = id
    name = (InterfaceLanguage.isEnglish ? nil : Self.names[id]) ?? InterfaceLanguage.locale.localizedString(forRegionCode: id) ?? id
  }

  /// By name.
  public static let all: [DirectoryCountry] = codes.split(separator: " ").map { DirectoryCountry(String($0)) }
    .sorted { $0.name.compare($1.name, locale: InterfaceLanguage.locale) == .orderedAscending }

  /// The one of the phone, if Apple has it.
  public static func standard(_ region: String? = Locale.current.region?.identifier) -> String {
    region.flatMap { code in all.contains { $0.id == code } ? code : nil } ?? "RU"
  }

  public static func matching(_ query: String) -> [DirectoryCountry] {
    let words = Library.bare(query)
    return all.filter { Library.bare("\($0.name) \($0.id) \(aliases[$0.id] ?? "")").contains(words) }
  }

  private static let names = ["GB": "Великобритания", "US": "США"]
  private static let aliases = ["US": "америка соединенные штаты", "GB": "англия", "AE": "эмираты"]
  private static let codes = """
    AL DZ AO AI AG AR AM AU AT AZ BS BH BB BY BE BZ BJ BM BT BO BA BW BR VG BN BG BF KH CM CA CV KY TD CL CN CO CD CG CR CI HR CY CZ DK \
    DM DO EC EG SV EE SZ FJ FI FR GA GM GE DE GH GR GD GT GW GY HN HK HU IS IN ID IQ IE IL IT JM JP JO KZ KE XK KW KG LA LV LB LR LY LT \
    LU MO MG MW MY MV ML MT MR MU MX FM MD MN ME MS MA MZ MM NA NR NP NL NZ NI NE NG MK NO OM PK PW PA PG PY PE PH PL PT QA RO RU RW KN \
    LC VC ST SA SN RS SC SL SG SK SI SB ZA KR ES LK SR SE CH TW TJ TZ TH TO TT TN TR TM TC UG UA AE GB US UY UZ VU VE VN YE ZM ZW AF
    """
}
