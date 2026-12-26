import Foundation

/// The units amounts are compared in (AD-403): 35 GB is no 35 MB, and 1,000 公尺 are 1 公里.
///
/// The list is closed and holds no words that count things (個, 件, 張). Two amounts are only compared where both
/// texts name a unit, so one that is left out or not understood changes nothing. A spelling that can be several
/// units keeps all of them: 斤 is 500 or 600 g, and a pound a weight or money. It differs from another unit only
/// where none of them fits. Hours, days, weeks and months are read by `SpokenNumbers.Length`.
///
/// A speed keeps its distance, and a data rate its size, since a text may leave 時速 out: 時速一百公里 are 100 公里,
/// but no 100 公里 a second.
enum SpokenUnits {
    struct Quantity: Equatable {
        /// Amounts in the same unit compare by their numbers alone.
        let unit: String
        /// What the amount can be, in one unit per kind: "g:3000".
        let readings: Set<String>
        /// 500M is 500 MB beside another file size, and may be anything else.
        var isLoose = false
        /// How many characters after the number, and before it, name the unit.
        var lengthAfter = 0, lengthBefore = 0
    }

    private struct Unit {
        /// 米 is rice in Japanese, and 分 always minutes. 合 is a volume only there.
        enum Language { case any, chinese, japanese }
        let name: String
        let sizes: [(kind: String, size: Decimal)]
        let after: String
        /// How it is written before the number: NT$500, 美金五百, 攝氏三十度.
        let before: String?
        let language: Language
        /// 5F may be a floor, so it says something only beside another temperature.
        let isLoose: Bool
    }

    private static func make(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }

    /// No letter follows a unit in letters, and no katakana one in katakana: 5 min is no 5 mi, and ドルフィン no ドル.
    private static let end = "(?!(?<=\\p{Latin})[\\p{Latin}\\p{N}])(?!(?<=[\\p{Katakana}ー])[\\p{Katakana}ー])"

    private static func unit(_ name: String, _ sizes: [(String, String)], _ after: String, before: String? = nil, in language: Unit.Language = .any, isLoose: Bool = false) -> Unit {
        Unit(name: name, sizes: sizes.map { (kind: $0.0, size: Decimal(string: $0.1, locale: Locale(identifier: "en_US_POSIX"))!) },
             after: after, before: before, language: language, isLoose: isLoose)
    }

    /// All units in one expression, so that an amount is not compared with each of them. The first that fits counts.
    private struct Finder {
        private let units: [Unit], prefixed: [Unit], after: NSRegularExpression, before: NSRegularExpression

        init(_ units: [Unit]) {
            self.units = units
            prefixed = units.filter { $0.before != nil }
            // 二十多公斤
            after = make("^[ \\u00A0\\u202F-]?(?:[多餘余幾几來来여+＋] ?)?(?:" + units.map { "(\($0.after))" }.joined(separator: "|") + ")\(end)")
            // 五百塊美金 names the money twice.
            before = make("(?<!\\p{Latin})(?<![0-9塊块元圓圆錢钱] ?)(?:" + prefixed.compactMap(\.before).map { "(\($0))" }.joined(separator: "|") + ")(?:大概|大約|大约|差不多|約|约|是|共)? ?$")
        }

        func unit(after text: String) -> (unit: Unit, range: NSRange)? { Self.first(after, in: text, units) }
        func unit(before text: String) -> (unit: Unit, range: NSRange)? { Self.first(before, in: text, prefixed) }

        private static func first(_ pattern: NSRegularExpression, in text: String, _ units: [Unit]) -> (unit: Unit, range: NSRange)? {
            guard let match = pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
            return units.indices.first { match.range(at: $0 + 1).location != NSNotFound }.map { (units[$0], match.range) }
        }
    }
    private static let finder = Finder(units.filter { $0.language != .japanese }), japaneseFinder = Finder(units.filter { $0.language != .chinese })
    /// 二十節 is a speed only beside 航速 or 風速.
    private static let knots = Finder([unit("節", [("per h", "1.852"), ("m", "1852")], "[節节]")])

    /// $ and "dollars" are any of these, and 元 and 塊 the money of the place.
    private static let dollars = ["USD", "TWD", "HKD", "SGD", "AUD", "CAD", "NZD"], yuan = ["TWD", "CNY", "HKD"]

    /// How each is written after a number, and before one.
    private static let currencies: [(code: String, after: String, before: String)] = [
        ("USD", "美[金元圓圆]|US ?\\$|USD|US dollars?|米ドル|미국 ?달러", before: "美[金元圓圆]|U\\.?S\\.? ?\\$|USD|미화"),
        ("TWD", "新?[台臺][幣币]|NT ?\\$|NTD?|TWD|(?:New )?Taiwan dollars?|台湾ドル|대만 ?달러", before: "新?[台臺][幣币]|NT ?\\$|NTD?|TWD"),
        ("CNY", "人民[幣币元]|RMB|CNY|yuan|renminbi|위안(?!부)", before: "人民[幣币]|RMB|CNY|CN¥"),
        ("HKD", "港[幣币元紙纸]|HK ?\\$|HKD|Hong Kong dollars?|香港ドル|홍콩 ?달러", before: "港[幣币]|HK ?\\$|HKD"),
        ("JPY", "日[圓圆元幣币]|JPY|円(?![形卓盤周高安])|yen|엔(?![진드터지딩])", before: "日[圓圆幣币]|JPY|JP¥"),
        ("KRW", "[韓韩][元幣币圜圓圆]|KRW|ウォン|원(?![칙소룸형탁])|won", before: "[韓韩][元幣币圜]|KRW|₩"),
        ("EUR", "[歐欧]元|€(?! ?[0-9])|EUR|euros?|ユーロ|유로(?![파존])", before: "[歐欧]元|€|EUR"),
        ("GBP", "英[鎊镑磅]|£(?! ?[0-9])|GBP|pounds? sterling|quid|英ポンド", before: "英[鎊镑磅]|£|GBP"),
        ("SGD", "新加坡[幣币元]|[新坡][幣币]|SGD|Singapore dollars?", before: "新加坡[幣币]|[新坡][幣币]|S\\$|SGD"),
        ("AUD", "澳[幣币元]|AUD|Australian dollars?|豪ドル", before: "澳[幣币元]|AU?\\$|AUD"),
        ("CAD", "加[幣币元]|CAD|Canadian dollars?", before: "加[幣币元]|CA?\\$|CAD"),
        ("THB", "泰[銖铢]|THB|baht|バーツ|바트", before: "泰[銖铢]|THB|฿"),
        ("NZD", "[紐纽](?:西[蘭兰])?[幣币元]|NZ ?\\$|NZD|New Zealand dollars?|ニュージーランドドル|뉴질랜드 ?달러", before: "[紐纽][幣币元]|NZ ?\\$|NZD"),
        ("MOP", "澳[門门][幣币元]|(?-i:MOP)|patacas?", before: "澳[門门][幣币]|(?-i:MOP)"),
        ("CHF", "瑞[郎朗]|瑞士法郎|CHF|(?:Swiss )?francs?|(?:スイス)?フラン|프랑", before: "瑞[郎朗]|CHF"),
        ("INR", "印度?[盧卢]比|INR|(?:Indian )?rupees?|ルピー|루피(?!아)", before: "₹|(?-i:INR)|Rs\\.?"),
        ("IDR", "印尼?盾|IDR|rupiahs?|ルピア|루피아", before: "IDR|Rp\\.?"),
        ("VND", "越南?盾|越[幣币]|VND|₫", before: "VND"),
        ("MYR", "[馬马][幣币]|令吉|林吉特|MYR|ringgits?|リンギット|링깃", before: "[馬马][幣币]|MYR|(?-i:RM)"),
        ("PHP", "菲律?[賓宾]?披索|披索|(?-i:PHP)", before: "₱|(?-i:PHP)"),
        ("RUB", "[盧卢]布|RUB|₽(?! ?[0-9])|rou?bles?|ルーブル|루블", before: "₽|RUB"),
        ("TRY", "(?:土耳其)?里拉|(?-i:TRY)|liras?|リラ(?!ッ)|리라", before: "₺|(?-i:TRY)"),
        ("BRL", "巴西[幣币]|雷[亞亚][爾尔]|BRL|reais|レアル|헤알", before: "R\\$|BRL"),
        ("AED", "迪拉姆|AED|dirhams?|ディルハム|디르함", before: "AED"),
        ("PLN", "[茲兹][羅罗]提|PLN|z[łl]oty(?:s|ch)?|ズウォティ|즈워티", before: "PLN"),
        ("BTC", "比特[幣币]|BTC|bitcoins?|ビットコイン|비트코인", before: "BTC|₿"),
        ("ETH", "以太[幣币坊]|(?-i:ETH)|イーサ(?:リアム)?|이더(?:리움)?", before: "(?-i:ETH)"),
    ]

    /// The first that fits counts, so 度C stands before 度.
    private static let units = money + others + times + data + areas + volumes + speeds + lengths + weights

    private static let money: [Unit] = currencies.map { unit($0.code, [($0.code, "1")], "(?:[塊块元圓圆][錢钱]? ?)?(?:\($0.after))", before: $0.before) } + [
        unit("$", dollars.map { ($0, "1") }, "\\$(?! ?[0-9])|dollars?|bucks?|ドル|달러", before: "\\$"),
        unit("¥", [("JPY", "1"), ("CNY", "1")], "[¥￥](?! ?[0-9])", before: "[¥￥]"),
        unit("元", yuan.map { ($0, "1") }, "[塊块]|元(?![旦件素老宵帥帅首朝始月気日年祖彼])|[圓圆](?![形桌餅饼滿满圈環环心])", in: .chinese),
        unit("毛", yuan.map { ($0, "0.1") }, "[毛角](?=[錢钱]|\\P{Han}|$)", in: .chinese),
        unit("美分", [("USD", "0.01")], "美分"),
        unit("cent", (dollars + ["EUR"]).map { ($0, "0.01") }, "cents?|¢|セント|센트"),
        unit("pence", [("GBP", "0.01")], "pence"),
        unit("peso", [("PHP", "1"), ("MXN", "1"), ("ARS", "1"), ("CLP", "1"), ("COP", "1")], "比索|pesos?|ペソ|페소"),
        unit("krone", [("SEK", "1"), ("NOK", "1"), ("DKK", "1")], "(?:瑞典|挪威|丹[麥麦])?克朗|kron(?:a|or|e|er)|(?-i:SEK|NOK|DKK)|クローナ|クローネ|크로[나네]"),
    ]

    /// What a longer word begins with stands first: 度電 before 度, 毫米汞柱 before 毫米.
    private static let others: [Unit] = [
        unit("GWh", [("J", "3600000000000")], "(?-i:GWh)|gigawatt[ -]hours?|吉瓦[時时]|ギガワット(?:時|アワー)|기가와트시"),
        unit("MWh", [("J", "3600000000")], "(?-i:MWh)|megawatt[ -]hours?|兆瓦[時时]|メガワット(?:時|アワー)|메가와트시"),
        unit("kWh", [("J", "3600000")], "kWh|kilowatt[ -]hours?|(?:千瓦|瓩)[時时]|度[電电]|キロワット(?:時|アワー)|킬로와트시"),
        unit("Wh", [("J", "3600")], "(?-i:Wh)|watt[ -]hours?|瓦[時时]|ワット(?:時|アワー)|와트시"),
        unit("GW", [("W", "1000000000")], "(?-i:GW)|gigawatts?|吉瓦|ギガワット|기가와트"),
        unit("MW", [("W", "1000000")], "(?-i:MW)|megawatts?|兆瓦|メガワット|메가와트"),
        unit("kW", [("W", "1000")], "kW|kilowatts?|千瓦|瓩|キロワット|킬로와트"),
        unit("mW", [("W", "0.001")], "(?-i:mW)|milliwatts?|毫瓦|ミリワット|밀리와트"),
        unit("W", [("W", "1")], "(?-i:W)|watts?|瓦特?(?![斯片解時时])|ワット|와트"),
        unit("hp", [("W", "745.69987158227022"), ("W", "735.49875")], "hp|horse ?power|匹?[馬马]力|마력"),
        // A phone's battery is often said in mA.
        unit("mAh", [("Ah", "0.001")], "mAh|milliamp(?:ere)?[ -]hours?|毫安小?[時时]|ミリアンペア(?:時|アワー)|밀리암페어시"),
        unit("Ah", [("Ah", "1")], "(?-i:Ah)|amp(?:ere)?[ -]hours?|安培?小?[時时]|アンペア(?:時|アワー)|암페어시"),
        unit("µA", [("A", "0.000001")], "(?-i:[µμ]A)|microamp(?:ere)?s?|微安培?|マイクロアンペア|마이크로암페어"),
        unit("mA", [("A", "0.001"), ("Ah", "0.001")], "mA|milliamp(?:ere)?s?|毫安培?|ミリアンペア|밀리암페어"),
        unit("A", [("A", "1")], "amp(?:ere)?s?|安培|アンペア|암페어"),
        unit("A?", [("A", "1")], "(?-i:A)", isLoose: true),
        unit("kV", [("V", "1000")], "kV|kilovolts?|千伏特?|キロボルト|킬로볼트"),
        unit("mV", [("V", "0.001")], "(?-i:mV)|millivolts?|毫伏特?|ミリボルト|밀리볼트"),
        unit("V", [("V", "1")], "(?-i:V)|volts?|伏特|伏(?![兵筆笔擊击])|ボルト|볼트"),
        unit("MΩ", [("Ω", "1000000")], "(?-i:M) ?[ΩΩ]|mega?-?ohms?|兆[歐欧]姆?|メガオーム|메가옴"),
        unit("kΩ", [("Ω", "1000")], "k ?[ΩΩ]|kilo-?ohms?|千[歐欧]姆?|キロオーム|킬로옴"),
        unit("Ω", [("Ω", "1")], "[ΩΩ]|ohms?|[歐欧]姆|オーム"),

        // 200 calories of food are 200 kcal.
        unit("kcal", [("J", "4184")], "kcals?|kilocalories|kilocalorie|[大千]卡(?:路里)?(?![車车])|キロカロリー|킬로칼로리"),
        unit("cal", [("J", "4184"), ("J", "4.184")], "cals?|calories|calorie|卡路里|カロリー|칼로리"),
        unit("卡", [("J", "4184"), ("J", "4.184")], "卡(?![車车片通路拉帶带其牌匣包])", in: .chinese, isLoose: true),
        unit("MJ", [("J", "1000000")], "(?-i:MJ)|megajoules?|兆焦耳?|メガジュール|메가줄"),
        unit("kJ", [("J", "1000")], "kJ|kilojoules?|千焦耳?|キロジュール|킬로줄"),
        unit("joule", [("J", "1")], "joules?|焦耳|ジュール"),
        unit("BTU", [("J", "1055.05585262")], "BTUs?"),
        unit("N·m", [("N·m", "1")], "(?-i:N[·⋅ ]?m)|newton[ -]met(?:er|re)s?|牛[頓顿]?[·⋅]?米|ニュートンメートル"),

        unit("kN", [("N", "1000")], "(?-i:kN)|kilonewtons?|千牛[頓顿]?|キロニュートン|킬로뉴턴"),
        unit("newton", [("N", "1")], "newtons?|牛[頓顿]|ニュートン|뉴턴"),

        unit("THz", [("Hz", "1000000000000")], "THz|terahertz|太赫[茲兹]?|テラヘルツ|테라헤르츠"),
        unit("GHz", [("Hz", "1000000000")], "GHz|gigahertz|G ?赫[茲兹]|吉赫[茲兹]?|千兆赫[茲兹]?|ギガヘルツ|기가헤르츠"),
        unit("MHz", [("Hz", "1000000")], "MHz|megahertz|兆赫[茲兹]?|メガヘルツ|메가헤르츠"),
        unit("kHz", [("Hz", "1000")], "kHz|kilohertz|千赫[茲兹]?|キロヘルツ|킬로헤르츠"),
        unit("Hz", [("Hz", "1")], "Hz|hertz|赫[茲兹]|ヘルツ|헤르츠"),
        unit("fps", [("fps", "1"), ("Hz", "1")], "fps|frames? (?:per|a) second|[幀帧]|フレーム|프레임"),
        unit("rpm", [("rpm", "1")], "rpm|revolutions (?:per|a) minute"),
        unit("dB", [("dB", "1")], "dBA?|decibels?|分[貝贝]|デシベル|데시벨"),

        unit("lumen", [("lm", "1")], "(?-i:lm)|lumens?|流明|ルーメン|루멘"),
        unit("lux", [("lx", "1")], "(?-i:lx)|lux|勒克斯|ルクス|럭스"),

        unit("mmHg", [("Pa", "133.322387415")], "mm ?Hg|毫米(?:汞柱|水[銀银]柱)|ミリ水銀柱"),
        unit("hPa", [("Pa", "100")], "hPa|hectopascals?|millibars?|mbar|ミリバール|百帕|ヘクトパスカル|헥토파스칼"),
        unit("kPa", [("Pa", "1000")], "kPa|kilopascals?|千帕|キロパスカル|킬로파스칼"),
        unit("GPa", [("Pa", "1000000000")], "(?-i:GPa)|gigapascals?|吉帕|ギガパスカル|기가파스칼"),
        unit("MPa", [("Pa", "1000000")], "(?-i:MPa)|megapascals?|兆帕|メガパスカル|메가파스칼"),
        unit("Pa", [("Pa", "1")], "(?-i:Pa)|pascals?|帕斯卡|パスカル|파스칼"),
        unit("psi", [("Pa", "6894.757293168")], "psi|pounds? per square inch"),
        unit("atm", [("Pa", "101325")], "(?-i:atm)|大[氣气][壓压]|気圧|기압"),
        unit("bar", [("Pa", "100000")], "bars?", isLoose: true),

        unit("MP", [("px", "1000000")], "(?-i:MP)|megapixels?|メガピクセル|메가픽셀"),
        unit("px", [("px", "1")], "px|pixels?|像素|[畫画]素|ピクセル|픽셀|화소"),
        unit("pt", [("pt", "1"), ("point", "1"), ("L", "0.473176473")], "pts?"),
        unit("rem", [("rem", "1")], "(?-i:rem)"),
        unit("em", [("em", "1")], "(?-i:em)(?! ?dash)"),
        unit("dpi", [("dpi", "1")], "dpi|ppi"),
        unit("ppm", [("ppm", "1")], "ppm|parts per million|百[萬万]分[點点]"),
        unit("ppb", [("ppm", "0.001")], "ppb|parts per billion"),
        unit("mmol", [("mol", "0.001")], "mmol|millimoles?|毫莫耳?|毫摩[爾尔]?|ミリモル|밀리몰"),
        unit("mSv", [("Sv", "0.001")], "(?-i:mSv)|millisieverts?|毫西弗|ミリシーベルト|밀리시버트"),
        unit("µSv", [("Sv", "0.000001")], "(?-i:[µμ]Sv)|microsieverts?|微西弗|マイクロシーベルト|마이크로시버트"),
        unit("IU", [("IU", "1")], "(?-i:IU)|international units?|[國国][際际][單单]位|国際単位|국제 ?단위"),
        // 25 basis points are a quarter of a point.
        unit("bp", [("point", "0.01")], "(?-i:bps?)|basis points?|[個个]?基[點点]|ベーシスポイント|베이시스 ?포인트"),
        unit("points", [("point", "1"), ("pt", "1")], "(?:percentage )?points?|pp(?![.])|[個个]?百分[點点]|(?:パーセント)?ポイント|(?:퍼센트 ?)?포인트|점(?![가-힣])|점(?=[을이은의에도]|입니다|이에요|정도|만점|짜리)"),

        unit("°C", [("°C", "1")], "℃|(?:°|度|도|degrees?) ?C|(?:(?:°|度|도|degrees?) ?)?(?:Celsius|centigrade|セルシウス)", before: "[攝摄摂セ]氏|섭씨"),
        unit("°F", [("°F", "1")], "℉|(?:°|度|도|degrees?) ?F|(?:(?:°|度|도|degrees?) ?)?Fahrenheit", before: "[華华カ]氏|화씨"),
        unit("C", [("°C", "1")], "(?-i:C)", isLoose: true),
        unit("F", [("°F", "1")], "(?-i:F)", isLoose: true),
        // The light of a lamp is often said in 度.
        unit("kelvin", [("K", "1"), ("°", "1")], "(?:(?:°|度|도|degrees?) ?)?(?:kelvins?|開[爾氏]文?度?|开[尔氏]文?度?|ケルビン|켈빈)"),
        // Power, gas and water come in 度 too.
        unit("度", [("°C", "1"), ("°F", "1"), ("°", "1"), ("J", "3600000"), ("L", "1000")], "度(?![目空])", in: .chinese),
        unit("°", [("°C", "1"), ("°F", "1"), ("°", "1")], "°|º|degrees?|度(?![目空])|도(?![시로면])"),
    ]

    private static let times: [Unit] = [
        unit("ns", [("l", "0.000000001")], "(?-i:ns)|nanoseconds?|[奈納纳]秒|ナノ秒|나노초"),
        unit("µs", [("l", "0.000001")], "(?-i:[µμu]s)|microseconds?|微秒|マイクロ秒|마이크로초"),
        unit("ms", [("l", "0.001")], "毫秒|ミリ秒|밀리초|ms|msecs?|milliseconds?"),
        // 三十分 is half an hour, 30 points or little money, and never 30 秒.
        unit("分", [("l", "60"), ("point", "1")] + yuan.map { ($0, "0.01") }, "分(?![之數数鐘钟類类店部組组手開开享別别貝贝])", in: .chinese),
    ]

    private static let data: [Unit] = [
        unit("Kbps", [("per s", "1000"), ("byte", "1000"), ("byte2", "1024")], "(?-i:Kb/s|kb/s)|kbps|kbit/s|kilobits?(?: per second|/s)"),
        unit("MB/s", [("per s", "8000000"), ("byte", "1000000"), ("byte2", "1048576")], "(?-i:MBps)"),
        unit("GB/s", [("per s", "8000000000"), ("byte", "1000000000"), ("byte2", "1073741824")], "(?-i:GBps)"),
        unit("mb/s", [("per s", "1000000"), ("per s", "8000000"), ("byte", "1000000"), ("byte2", "1048576")], "(?-i:mb/s)"),
        unit("gb/s", [("per s", "1000000000"), ("per s", "8000000000"), ("byte", "1000000000"), ("byte2", "1073741824")], "(?-i:gb/s)"),
        unit("Mbps", [("per s", "1000000"), ("byte", "1000000"), ("byte2", "1048576")], "(?-i:Mb/s)|Mbps|Mbit/s|megabits?(?: (?:per|a) second|/s)?|メガビット|메가비트"),
        unit("Gbps", [("per s", "1000000000"), ("byte", "1000000000"), ("byte2", "1073741824")], "(?-i:Gb/s)|Gbps|Gbit/s|gigabits?(?: (?:per|a) second|/s)?|ギガビット|기가비트"),
        unit("byte", [("byte", "1"), ("byte2", "1")], "[個个]? ?(?:bytes?|位元[組组]|字[節节](?![目日奏])|バイト|바이트)"),
        unit("bit", [("byte", "0.125"), ("byte2", "0.125")], "[個个]? ?(?:bits?|位元|比特(?![幣币])|ビット|비트(?!코인))"),
        unit("KB", [("byte", "1000"), ("byte2", "1024")], "KB|KiB|kilobytes?|千[字位]?[節节]|キロバイト|[킬키]로바이트"),
        unit("MB", [("byte", "1000000"), ("byte2", "1048576")], "[個个]? ?(?:MB|MiB|megabytes?|megs?|兆[字位][節节]|メガ(?:バイト)?|메가(?:바이트)?(?![박커헤와패스픽비]))"),
        unit("GB", [("byte", "1000000000"), ("byte2", "1073741824")], "[個个]? ?(?:GB|GiB|gigabytes?|gigs?|ギガ(?:バイト)?|기가(?:바이트)?(?![헤비와인]| ?막| ?차))"),
        unit("TB", [("byte", "1000000000000"), ("byte2", "1099511627776")], "[個个]? ?(?:TB|TiB|terabytes?|テラ(?:バイト)?|테라(?:바이트)?(?![스피헤]))"),
        unit("PB", [("byte", "1000000000000000"), ("byte2", "1125899906842624")], "[個个]? ?(?:PB|PiB|petabytes?|ペタバイト|페타바이트)"),
        unit("G", [("byte", "1000000000"), ("byte2", "1073741824"), ("g", "1")], "[個个]? ?G"),
        unit("T", [("byte", "1000000000000"), ("byte2", "1099511627776"), ("g", "1000000")], "[個个]? ?T(?![恤-])"),
    ]

    /// In 1/363 m², where 坪 (400/121 m²) and 畝 (2,000/3 m²) are whole numbers too.
    private static let areas: [Unit] = [
        unit("mm²", [("area", "0.000363")], "mm(?:²|2(?![0-9]))|平方(?:毫米|公[釐厘])|sq(?:uare|\\.)? ?(?:mm(?!\\p{L})|millimet(?:er|re)s?)|平方ミリ(?:メートル)?|(?:제곱|평방) ?밀리(?:미터)?"),
        unit("cm²", [("area", "0.0363")], "cm(?:²|2(?![0-9]))|平方(?:公分|[厘釐]米)|sq(?:uare|\\.)? ?(?:cm(?!\\p{L})|centimet(?:er|re)s?)|平方センチ(?:メートル)?|(?:제곱|평방) ?센[티치](?:미터)?"),
        unit("km²", [("area", "363000000")], "km(?:²|2(?![0-9]))|㎢|平方(?:公里|千米)|sq(?:uare|\\.)? ?(?:km(?!\\p{L})|kilomet(?:er|re)s?)|平方キロ(?:メートル)?|(?:제곱|평방) ?[킬키]로(?:미터)?"),
        unit("inch²", [("area", "0.23419308")], "in(?:²|2(?![0-9]))|平方(?:英?吋|英寸)|sq(?:uare|\\.)? ?(?:in(?!\\p{L})|inch(?:es)?)|平方インチ|(?:제곱|평방) ?인치"),
        unit("foot²", [("area", "33.72380352")], "ft(?:²|2(?![0-9]))|平方(?:英[尺呎]|呎)|sq(?:uare|\\.)? ?(?:ft(?!\\p{L})|foot|feet)|平方フィート|(?:제곱|평방) ?피트"),
        unit("yard²", [("area", "303.51423168")], "yd(?:²|2(?![0-9]))|平方碼|sq(?:uare|\\.)? ?(?:yd|yard)s?|平方ヤード|(?:제곱|평방) ?야드"),
        unit("mile²", [("area", "940165684.051968")], "mi(?:²|2(?![0-9]))|平方(?:英[里哩]|哩)|sq(?:uare|\\.)? ?(?:mi(?!\\p{L})|miles?)|平方マイル|(?:제곱|평방) ?마일"),
        unit("m²", [("area", "363")], "(?-i:m)(?:²|2(?![0-9]))|㎡|平方(?:公尺|米)?(?![根公英厘釐毫千尺寸呎吋哩里分])|平米|sqm|sq(?:uare|\\.)? ?(?:m(?!\\p{L})|met(?:er|re)s?)|平方メートル|(?:제곱|평방) ?미터"),
        unit("坪", [("area", "1200")], "坪(?![林頂顶])|평(?![가-힣])|평(?=이[에야었고라며니죠지나]|인|입|형|짜리|정도|대[의 ]|으로|까지|밖|[을은에쯤도](?![가-힣]))"),
        // Two mats are 1 坪.
        unit("畳", [("area", "588.06"), ("area", "600")], "[畳帖]", in: .japanese),
        unit("hectare", [("area", "3630000")], "公[頃顷]|ha|hectares?|ヘクタール|헥타르"),
        unit("are", [("area", "36300")], "公[畝亩]|アール"),
        unit("acre", [("area", "1469008.8813312")], "英[畝亩]|acres?|エーカー|에이커"),
        unit("畝", [("area", "242000")], "[畝亩]", in: .chinese),
        unit("甲", [("area", "3520800")], "甲(?=[地農农]|的?(?:土地|田|農|农|果園|果园))", in: .chinese),
    ]

    /// Cups, pints and gallons differ from country to country: a cup is 200 ml in Japan, and 237, 240 or 250 elsewhere.
    private static let volumes: [Unit] = [
        unit("cm³", [("L", "0.001")], "cm(?:³|3(?![0-9]))|立方(?:公分|[厘釐]米)|cubic (?:cm(?!\\p{L})|centimet(?:er|re)s?)|立方センチ(?:メートル)?|(?:세제곱|입방) ?센[티치](?:미터)?"),
        unit("foot³", [("L", "28.316846592")], "ft(?:³|3(?![0-9]))|立方(?:英[尺呎]|呎)|cu(?:bic|\\.)? ?(?:ft(?!\\p{L})|foot|feet)|立方フィート|(?:세제곱|입방) ?피트"),
        unit("inch³", [("L", "0.016387064")], "in(?:³|3(?![0-9]))|立方(?:英?吋|英寸)|cubic inch(?:es)?|立方インチ|(?:세제곱|입방) ?인치"),
        unit("yard³", [("L", "764.554857984")], "cubic yards?|立方碼|立方ヤード|(?:세제곱|입방) ?야드"),
        unit("m³", [("L", "1000")], "(?-i:m)(?:³|3(?![0-9]))|cbm|立方(?:公尺|米)|立米|公秉|cubic met(?:er|re)s?|kilolit(?:er|re)s?|kl|立方メートル|キロリットル|(?:세제곱|입방) ?미터|킬로리터"),

        unit("µL", [("L", "0.000001")], "[µμ]l|microlit(?:er|re)s?|微升|マイクロリットル|마이크로리터"),
        unit("ml", [("L", "0.001")], "ml|㎖|毫升|cc|㏄|c\\.c\\.|西西|公撮|millilit(?:er|re)s?|ミリリットル|シーシー|밀리리터|시시(?![콜각비])"),
        unit("mils", [("L", "0.001"), ("m", "0.001"), ("m", "0.0000254")], "mils"),
        unit("cl", [("L", "0.01")], "cl|[厘釐]升|centilit(?:er|re)s?|センチリットル|센티리터"),
        unit("dl", [("L", "0.1")], "dl|分升|decilit(?:er|re)s?|デシリットル|데시리터"),
        unit("L", [("L", "1")], "l|ℓ|公升|lit(?:er|re)s?|リットル|リッター|리터(?!치)"),
        unit("L", [("L", "1")], "升(?![級级職职學学等值溫温降起旗高到至為为成])", in: .chinese),
        unit("升", [("L", "1.8039"), ("L", "1.8")], "升(?!瓶)", in: .japanese),
        unit("合", [("L", "0.18039"), ("L", "0.18")], "合(?![目一計作同格弁院併金成])", in: .japanese),
        unit("gallon", [("L", "3.785411784"), ("L", "4.54609")], "gals?|gallons?|加[侖仑崙]|ガロン|갤런"),
        unit("quart", [("L", "0.946352946"), ("L", "1.1365225")], "qts?|quarts?|夸[脫脱]|クォート|クオート|쿼트"),
        unit("pint", [("L", "0.473176473"), ("L", "0.56826125")], "pints?|品[脫脱]|パイント|파인트"),
        unit("cup", [("L", "0.2365882365"), ("L", "0.24"), ("L", "0.25"), ("L", "0.2")], "cups?(?![ -](?:cakes?|holders?|noodles?|size))|cupfuls?|[個个]? ?量杯|カップ|컵(?!라)", before: "(?<![\\p{Katakana}ー])カップ"),
        unit("barrel", [("L", "158.987294928")], "bbls?|barrels?|バレル|배럴"),
        // A tablespoon is 15 ml, and 20 in Australia. Two of them are one fluid ounce.
        unit("tbsp", [("L", "0.015"), ("L", "0.02"), ("L", "0.01478676478125")], "大匙|大勺|[湯汤]匙|큰 ?술|테이블 ?스푼|tablespoons?|tablespoonfuls?|tbsps?|tbs", before: "大さじ"),
        unit("tsp", [("L", "0.005"), ("L", "0.00492892159375")], "[小茶]匙|小勺|작은 ?술|티 ?스푼|teaspoons?|teaspoonfuls?|tsps?", before: "小さじ"),
        unit("fl oz", [("L", "0.0295735295625"), ("L", "0.0284130625")], "fl\\.? ?oz|fluid ounces?|液[體体量]?盎司"),
    ]

    private static let speeds: [Unit] = [
        unit("km/h", [("per h", "1"), ("m", "1000")], "km/?hr?|kph|kmph"),
        unit("mile/h", [("per h", "1.609344"), ("m", "1609.344")], "mph"),
        unit("邁", [("per h", "1"), ("per h", "1.609344"), ("m", "1000"), ("m", "1609.344")], "[邁迈](?![入向進进步克])", in: .chinese),
        unit("knot", [("per h", "1.852"), ("m", "1852")], "knots?|kn|kts?|ノット|노트(?!북)"),
    ]

    private static let lengths: [Unit] = [
        unit("nm", [("m", "0.000000001")], "(?-i:nm)|[奈納纳]米|nanomet(?:er|re)s?|ナノ(?:メートル|メーター)?|나노(?:미터)?(?!기)"),
        unit("µm", [("m", "0.000001")], "[µμ]m|微米|micromet(?:er|re)s?|microns?|マイクロメートル|ミクロン|마이크로미터"),
        unit("mm", [("m", "0.001")], "mm|㎜|公釐|公厘|毫米|millimet(?:er|re)s?|ミリメートル|ミリメーター|밀리미터"),
        unit("cm", [("m", "0.01")], "cm|㎝|公分|[厘釐]米|centimet(?:er|re)s?|センチ(?:メートル|メーター)?|센[티치](?:미터)?(?![멘리])"),
        unit("km", [("m", "1000")], "km|㎞|公里|千米|kilo ?met(?:er|re)s?|キロメートル|[킬키]로미터"),
        unit("公尺", [("m", "1")], "公尺|met(?:er|re)s?|メートル|メーター|미터(?!기)"),
        unit("公尺", [("m", "1")], "米(?![其飯饭粉粒粥糕酒色白老奇蘭兰厘])", in: .chinese),
        unit("m", [("m", "1"), ("l", "60")], "(?-i:m)"),
        unit("inch", [("m", "0.0254")], "″|英?吋|英寸|inch(?:es)?|in(?=$|[.,;)]| ?[x×]| (?:wide|long|tall|high|deep|thick|across)(?!\\p{L}))|インチ|인치"),
        unit("寸", [("m", "0.0254"), ("寸", "1")], "寸(?![步土草])", in: .chinese),
        unit("foot", [("m", "0.3048")], "ft|英?呎|英尺|foot|feet|フィート|피트(?!니)"),
        // 5'6" and 1.5" are feet and inches, or minutes, seconds and quotation marks.
        unit("feet", [("m", "0.3048")], "['’′](?!['’′\\p{L}])", isLoose: true),
        unit("inches", [("m", "0.0254")], "[\"”]|''|’’|′′", isLoose: true),
        unit("尺", [("m", "0.3048"), ("尺", "1")], "尺(?![寸度])", in: .chinese),
        unit("yard", [("m", "0.9144")], "yds?|yards?|ヤード|야드"),
        unit("mile", [("m", "1609.344")], "mi|miles?|英[里哩]|哩|マイル|마일(?![리스])"),
        unit("nautical mile", [("m", "1852")], "海[里哩浬]|浬|nautical miles?|nmi|해리(?![가-힣])|해리(?=[를은이의에])"),
        unit("light year", [("m", "9460730472580800")], "光年|light[ -]years?|광년"),
        // 十里 is no 10 公里, but 里 and 碼 are other words too.
        unit("里", [("m", "500")], "里(?![長长民程巷面頭头外路])", in: .chinese, isLoose: true),
        unit("碼", [("m", "0.9144")], "[碼码](?![頭头])", in: .chinese, isLoose: true),
    ]

    private static let weights: [Unit] = [
        unit("ng", [("g", "0.000000001")], "(?-i:ng)|nanograms?|[奈納纳]克|ナノグラム|나노그램"),
        unit("µg", [("g", "0.000001")], "mcg|[µμ]g|微克|micrograms?|マイクログラム|마이크로그램"),
        unit("mg", [("g", "0.001")], "mg|㎎|毫克|milligrams?|ミリグラム|밀리그램"),
        unit("kg", [("g", "1000")], "kgs?|㎏|公斤|千克|kilo ?grams?|kilos?(?! ?(?:met|byte|lit|watt))|キログラム|[킬키]로그램"),
        unit("g", [("g", "1")], "gm|grams?|公克|克(?![拉里服隆萊莱羅罗力])|グラム|그램(?!마)"),
        // 六兩茶葉, but 6 兩個 is no weight.
        unit("兩", [("g", "37.5"), ("g", "50")], "[兩两](?![個个天次年月日點点時时位人本張张件條条歲岁倍名題题頁页台臺部週周回種种家間间隻只套組组層层樓楼句篇場场輪轮步里箱包瓶趟遍代階阶行頓顿餐晚夜杯岸性邊边旁側侧者國国輛辆隊队方面端極极棲栖三千百萬万])", in: .chinese),
        unit("台斤", [("g", "600")], "[台臺]斤"),
        unit("市斤", [("g", "500")], "市斤"),
        unit("斤", [("g", "500"), ("g", "600")], "斤(?!斤)", in: .chinese),
        // 600 g of meat, and 375 or 400 g of vegetables.
        unit("근", [("g", "600"), ("g", "400"), ("g", "375")], "근(?![거무본처대로육력황간교사접])"),
        unit("tonne", [("g", "1000000")], "公[噸吨]|tonnes?|metric tons?"),
        unit("ton", [("g", "1000000"), ("g", "907184.74")], "[噸吨]|tons?|トン|톤(?!즈)"),
        unit("lb", [("g", "453.59237")], "lbs?|磅"),
        unit("pound", [("g", "453.59237"), ("GBP", "1")], "pounds?|ポンド|파운드"),
        unit("oz", [("g", "28.349523125"), ("L", "0.0295735295625")], "oz|ounces?|盎司|盎斯|安士|オンス|온스"),
        // キロ is kg or km, and ミリ mm, ml or mg.
        unit("キロ", [("g", "1000"), ("m", "1000")], "キロ|[킬키]로(?![바그미와칼헤볼톤])"),
        unit("ミリ", [("m", "0.001"), ("L", "0.001"), ("g", "0.001")], "ミリ|[밀미]리(?![그미리초바볼암언])"),
        unit("stone", [("g", "6350.29318")], "stones?|英石"),
        unit("carat", [("g", "0.2"), ("karat", "1")], "carats?|karats?|克拉|カラット|캐럿"),
    ]

    /// 100 km/h and 100 MB a second, or 時速 100 公里 with a few words between.
    private typealias Rate = (name: String, distance: Decimal, isSecond: Bool, after: NSRegularExpression, before: NSRegularExpression)
    private static let rates: [Rate] = [
        ("h", "0.001", "h(?:(?:ou)?rs?)?|小[時时]|時間?|时|[鐘钟][頭头]|시간?", "[時时]速|시속|[每毎][個个]?(?:小?[時时]|[鐘钟][頭头])|매시간?"),
        ("min", "0.06", "min(?:ute)?s?|分[鐘钟]?|분", "分速|분속|[每毎]分[鐘钟]?|매분"),
        ("s", "3.6", "s(?:ec(?:ond)?s?)?|秒[鐘钟]?|초", "秒速|초속|[每毎]秒[鐘钟]?|매초"),
    ].map { name, distance, after, before in
        (name, Decimal(string: distance, locale: Locale(identifier: "en_US_POSIX"))!, name == "s",
         make("^(?: ?/ ?| per | an? | ?[每毎])(?:\(after))(?!\\p{Latin})"), make("(?:\(before))[^0-9，。、；：！？,.;:!?\\n]{0,6}$"))
    }

    /// Longer numbers are IDs. No amount up to here is rounded when it is worked out in another unit.
    static let limit = Decimal(sign: .plus, exponent: 15, significand: 1)

    /// Whether a reading tells how fast something is.
    static func isRate(_ reading: String) -> Bool { reading.hasPrefix("per ") }

    /// English units one can have "a" of: a pound and a half.
    static let english = ["pound", "ounce", "ton", "tonne", "gram", "kilogram", "kilo", "milligram", "inch", "foot", "yard", "mile", "meter", "metre", "centimeter", "centimetre",
                          "millimeter", "millimetre", "kilometer", "kilometre", "acre", "hectare", "gallon", "quart", "pint", "cup", "barrel", "liter", "litre", "milliliter", "millilitre", "tablespoon", "teaspoon",
                          "gigabyte", "gig", "megabyte", "meg", "terabyte", "petabyte", "kilobyte", "byte", "watt", "kilowatt", "volt", "amp", "calorie", "carat", "stone", "dollar", "buck", "euro", "cent"]

    /// Whether a unit of the list comes right after a number.
    static func follows(_ rest: String, japanese: Bool) -> Bool {
        (japanese ? japaneseFinder : finder).unit(after: String(rest.prefix(24)))?.unit.isLoose == false
    }

    /// Half a mile and a quarter of a mile are lengths, and twenty a gallon a price. nil where no unit follows.
    static func withoutArticle(_ rest: String, after value: Decimal) -> String? {
        guard let article = rest.range(of: "^[ -]?(?:of )?an? ", options: [.regularExpression, .caseInsensitive]) else { return rest }
        return value < 1 ? String(rest[article.upperBound...]) : nil
    }

    /// The unit right after the number, or right before it for money and temperatures. `values` are what the number
    /// can be, both texts the few characters beside it, and `named` the money the text names anywhere: 這台美金報價，總共五百塊.
    static func quantity(of values: [Decimal], before rest: String, after preceding: String, japanese: Bool, named: () -> [String]) -> Quantity? {
        let whole = (rest as NSString).length, rest = values.first.flatMap { withoutArticle(rest, after: $0) } ?? "", article = whole - (rest as NSString).length
        let finder = japanese ? japaneseFinder : finder, last = NSRange(location: 0, length: (preceding as NSString).length)
        let before = finder.unit(before: preceding), prefix = before?.unit, found = finder.unit(after: rest) ?? (!japanese && preceding.contains("速") ? knots.unit(after: rest) : nil), suffix = found?.unit
        guard let unit = suffix ?? prefix else { return nil }
        var sizes = unit.sizes, name = unit.name
        if name == "元" { sizes += named().filter { code in !sizes.contains { $0.kind == code } }.map { (kind: $0, size: 1) } }
        // $500 美元 is US dollars, and so is 美金五百塊.
        if suffix != nil, let prefix {
            let common = sizes.filter { size in prefix.sizes.contains { $0.kind == size.kind } }
            if common.isEmpty || prefix.sizes.count < sizes.count { name = prefix.name }
            sizes = common.isEmpty ? prefix.sizes : common
        }
        var (after, start) = (found.map { NSMaxRange($0.range) } ?? 0, before?.range.location ?? last.length)
        let remainder = (rest as NSString).substring(from: after), whatFollows = NSRange(location: 0, length: (remainder as NSString).length)
        func rate(_ pattern: (Rate) -> NSRegularExpression, in text: String, _ range: NSRange) -> (rate: Rate, range: NSRange)? {
            for rate in rates { if let match = pattern(rate).firstMatch(in: text, range: range) { return (rate, match.range) } }
            return nil
        }
        let perTime = suffix == nil || sizes.contains { isRate($0.kind) } ? nil : rate(\.after, in: remainder, whatFollows)
        if suffix != nil, !sizes.contains(where: { isRate($0.kind) }), let (rate, range) = perTime ?? rate(\.before, in: preceding, last) {
            let speeds = sizes.compactMap { kind, size -> (kind: String, size: Decimal)? in
                kind == "m" ? ("per h", size * rate.distance) : kind == "byte" && rate.isSecond ? ("per s", size * 8) : nil
            }
            if !speeds.isEmpty {
                if perTime != nil { after += NSMaxRange(range) } else { start = min(start, range.location) }
                (name, sizes) = (name + "/" + rate.name, speeds + sizes.filter { ["m", "byte", "byte2"].contains($0.kind) })
            }
        }
        var quantity = measured(name, values, sizes)
        quantity?.isLoose = unit.isLoose
        quantity?.lengthAfter = after > 0 ? article + after : 0
        quantity?.lengthBefore = last.length - start
        return quantity
    }

    /// The letters K and M where the other text may name a file size. 5K is also a run of 5 km, and 4,000 K the light of a lamp.
    private static let letters: [Character: [(kind: String, size: Decimal)]] = ["K": [("byte", 1_000), ("byte2", 1_024), ("m", 1_000), ("K", 1), ("°", 1)],
                                                                                "M": [("byte", 1_000_000), ("byte2", 1_048_576)]]
    static func letter(_ letter: Character, after values: [Decimal]) -> Quantity? {
        var found = letters[letter].flatMap { measured("\(letter)", values, $0) }
        found?.isLoose = true
        return found
    }

    private static func measured(_ name: String, _ values: [Decimal], _ sizes: [(kind: String, size: Decimal)]) -> Quantity? {
        guard !values.isEmpty, values.allSatisfy({ !$0.isNaN && $0.magnitude < limit }) else { return nil }
        let readings = values.flatMap { value in
            // 37°C is 98.6°F, and 300 K 80.33.
            sizes.map { kind, size in
                kind == "°C" ? "°F:\(rounded(value * 9 / 5 + 32))" : kind == "K" ? "°F:\(rounded((value * 180 - 45_967) / 100))" : "\(kind):\(rounded(value * size))"
            }
        }
        return Quantity(unit: name, readings: Set(readings))
    }

    /// A third of a cup is 0.0788627455 litres, whichever way it is worked out.
    private static func rounded(_ value: Decimal) -> Decimal {
        var value = value, result = Decimal()
        NSDecimalRound(&result, &value, 20, .plain)
        return result
    }

    /// 六塊七英鎊 names its money after the decimals.
    static func startsWithMoney(_ text: String) -> Bool { moneyName.firstMatch(in: text, range: NSRange(location: 0, length: min(16, (text as NSString).length))) != nil }
    private static let moneyName = make("^ ?(?:" + currencies.map(\.after).joined(separator: "|") + ")\(end)")

    private static let names = currencies.map { ($0.code, make("(?<!\\p{Latin})(?:\($0.after))\(end)")) }

    /// The money a text names anywhere.
    static func currencies(in text: String) -> [String] {
        names.filter { $0.1.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil }.map(\.0)
    }
}
