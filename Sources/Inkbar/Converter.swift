import Foundation

/// An amount or a time in the units the reader uses.
struct Conversion: Equatable, Sendable {
    /// What was selected.
    let source: String
    /// The answer, as it is copied: "8.05 km".
    let result: String
    /// For a time: the city of this Mac's time zone.
    var place: String?
}

/// Turns a whole selection such as `5 miles`, `72 °F`, `5'11"`, `1 1/2 cups` or `3pm PST` into its
/// counterpart. Units go both ways between metric and imperial, a time goes to this Mac's time zone.
/// Foundation does the sums. Anything that is not clearly an amount returns nil, so ordinary text and
/// things that only look like one (`12 pt`, `5G`, `1st`) never show a result.
enum Converter {
    private struct Unit: Sendable {
        let from: Dimension
        let to: Dimension
        init(_ from: Dimension, _ to: Dimension) { self.from = from; self.to = to }
    }

    /// Spelled as people write them, in lower case. A unit whose case matters is in `exact`.
    private static let units: [String: Unit] = {
        var table: [String: Unit] = [:]
        func add(_ names: String, _ from: Dimension, _ to: Dimension) {
            for name in names.split(separator: "|") { table[String(name)] = Unit(from, to) }
        }
        add("mi|mile|miles", UnitLength.miles, UnitLength.kilometers)
        add("ft|foot|feet|'|′", UnitLength.feet, UnitLength.meters)
        add("in|inch|inches|\"|″|''", UnitLength.inches, UnitLength.centimeters)
        add("yd|yds|yard|yards", UnitLength.yards, UnitLength.meters)
        add("km|kilometer|kilometers|kilometre|kilometres", UnitLength.kilometers, UnitLength.miles)
        add("m|meter|meters|metre|metres", UnitLength.meters, UnitLength.feet)
        add("cm|centimeter|centimeters|centimetre|centimetres", UnitLength.centimeters, UnitLength.inches)
        add("mm|millimeter|millimeters|millimetre|millimetres", UnitLength.millimeters, UnitLength.inches)
        add("lb|lbs|pound|pounds", UnitMass.pounds, UnitMass.kilograms)
        add("oz|ounce|ounces", UnitMass.ounces, UnitMass.grams)
        add("kg|kgs|kilo|kilos|kilogram|kilograms", UnitMass.kilograms, UnitMass.pounds)
        add("g|gram|grams", UnitMass.grams, UnitMass.ounces)
        add("gal|gallon|gallons", UnitVolume.gallons, UnitVolume.liters)
        add("qt|quart|quarts", UnitVolume.quarts, UnitVolume.liters)
        add("pint|pints", UnitVolume.pints, UnitVolume.milliliters)
        add("cup|cups", UnitVolume.cups, UnitVolume.milliliters)
        add("fl oz|floz|fluid ounce|fluid ounces", UnitVolume.fluidOunces, UnitVolume.milliliters)
        add("tbsp|tablespoon|tablespoons", UnitVolume.tablespoons, UnitVolume.milliliters)
        add("tsp|teaspoon|teaspoons", UnitVolume.teaspoons, UnitVolume.milliliters)
        add("ml|milliliter|milliliters|millilitre|millilitres", UnitVolume.milliliters, UnitVolume.fluidOunces)
        add("l|liter|liters|litre|litres", UnitVolume.liters, UnitVolume.gallons)
        add("mph", UnitSpeed.milesPerHour, UnitSpeed.kilometersPerHour)
        add("km/h|kmh|kph", UnitSpeed.kilometersPerHour, UnitSpeed.milesPerHour)
        add("knot|knots|kt|kts", UnitSpeed.knots, UnitSpeed.kilometersPerHour)
        add("sq ft|sqft|ft²|ft2|square foot|square feet", UnitArea.squareFeet, UnitArea.squareMeters)
        add("sq m|sqm|qm|m²|m2|square meter|square meters|square metre|square metres", UnitArea.squareMeters, UnitArea.squareFeet)
        add("acre|acres", UnitArea.acres, UnitArea.hectares)
        add("ha|hectare|hectares", UnitArea.hectares, UnitArea.acres)
        add("°f|ºf|° f|fahrenheit|degrees fahrenheit", UnitTemperature.fahrenheit, UnitTemperature.celsius)
        add("°c|ºc|° c|celsius|degrees celsius", UnitTemperature.celsius, UnitTemperature.fahrenheit)
        add("psi", UnitPressure.poundsForcePerSquareInch, UnitPressure.bars)
        add("bar", UnitPressure.bars, UnitPressure.poundsForcePerSquareInch)
        add("kj", UnitEnergy.kilojoules, UnitEnergy.kilocalories)
        add("kcal", UnitEnergy.kilocalories, UnitEnergy.kilojoules)
        add("mpg", UnitFuelEfficiency.milesPerGallon, UnitFuelEfficiency.litersPer100Kilometers)
        add("l/100 km|l/100km", UnitFuelEfficiency.litersPer100Kilometers, UnitFuelEfficiency.milesPerGallon)
        return table
    }()

    /// Capital letters that mean a unit by themselves, and small ones that mean something else as capitals.
    private static let exact: [String: Unit] = ["F": Unit(UnitTemperature.fahrenheit, UnitTemperature.celsius),
                                                "C": Unit(UnitTemperature.celsius, UnitTemperature.fahrenheit)]
    private static let lowerOnly: Set<String> = ["m", "g"]

    static func convert(_ text: String) -> Conversion? {
        guard text.count <= 32, text.contains(where: { $0.isNumber }) else { return nil }
        let height = /^(\d{1,2})\s*(?:'|′|ft|feet|foot)\s*(\d{1,2}(?:\.\d+)?)\s*(?:"|″|''|in|inch|inches)?$/
        // Digits by name: \d also takes ½.
        let amount = /^([-−]?)([0-9.,\u{00A0} ’']*[0-9])?\s*([¼½¾⅓⅔⅛⅜⅝⅞]|([0-9]+)\/([0-9]+))?\s*([^0-9\/\s¼½¾⅓⅔⅛⅜⅝⅞].*)$/
        let plain = text.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "”", with: "\"")
        if let match = plain.wholeMatch(of: height), let feet = Double(match.1), let inches = Double(match.2), inches < 12 {
            let whole = Measurement(value: feet * 12 + inches, unit: UnitLength.inches)
            return Conversion(source: text, result: described(whole.converted(to: .centimeters)))
        }
        guard let match = plain.wholeMatch(of: amount) else { return nil }
        let name = String(match.6).trimmingCharacters(in: .whitespaces)
        let bare = name.count > 1 && name.hasSuffix(".") ? String(name.dropLast()) : name
        guard let unit = exact[bare] ?? (lowerOnly.contains(bare.lowercased()) && bare != bare.lowercased() ? nil : units[bare.lowercased()]) else { return nil }
        var value = 0.0
        var parsed = false
        var digits = match.2.map(String.init)
        if let top = match.4.flatMap({ Double($0) }), let bottom = match.5.flatMap({ Double($0) }) {
            guard bottom > 0 else { return nil }
            value += top / bottom
            parsed = true
        } else if let sign = match.3 {
            value += fractions[String(sign)] ?? 0
            parsed = true
        }
        digits = digits?.trimmingCharacters(in: .whitespaces)
        if let digits, !digits.isEmpty {
            guard let number = number(digits) else { return nil }
            value += number
            parsed = true
        }
        guard parsed else { return nil }
        if !match.1.isEmpty { value = -value }
        guard value >= 0 || unit.from is UnitTemperature else { return nil }
        let result = Measurement(value: value, unit: unit.from).converted(to: unit.to)
        guard result.value.isFinite else { return nil }
        // A person's height reads as feet and inches.
        if unit.from === UnitLength.centimeters, (120...230).contains(value) {
            let inches = (result.value).rounded()
            return Conversion(source: text, result: "\(Int(inches) / 12) ft \(Int(inches) % 12) in")
        }
        return Conversion(source: text, result: described(result))
    }

    /// A time with a zone that is not this Mac's: what the clock says here at that moment.
    static func convert(time: Date, zone: TimeZone, source: String, here: TimeZone = .current, now: Date = Date()) -> Conversion? {
        guard zone.secondsFromGMT(for: time) != here.secondsFromGMT(for: time) else { return nil }
        let sameDay = Calendar.current.isDate(time, inSameDayAs: now)
        let clock = time.formatted(date: .omitted, time: .shortened)
        let day = time.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let city = here.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") }
        return Conversion(source: source, result: sameDay ? clock : "\(clock), \(day)", place: city)
    }

    private static let fractions: [String: Double] = ["¼": 0.25, "½": 0.5, "¾": 0.75, "⅓": 1.0 / 3, "⅔": 2.0 / 3, "⅛": 0.125, "⅜": 0.375, "⅝": 0.625, "⅞": 0.875]

    /// "1,000", "5,5", "1.234,5" and "1 000" as people in different countries write them. Where a single
    /// mark could be either, this Mac's region decides.
    static func number(_ text: String, decimal: String = Locale.current.decimalSeparator ?? ".") -> Double? {
        var s = text.filter { !$0.isWhitespace && $0 != "'" }
        let dots = s.filter { $0 == "." }.count, commas = s.filter { $0 == "," }.count
        func groups(_ mark: Character) -> Bool {
            let parts = s.split(separator: mark, omittingEmptySubsequences: false)
            return parts.count > 1 && (1...3).contains(parts[0].count) && parts.dropFirst().allSatisfy { $0.count == 3 }
        }
        if dots > 0, commas > 0 {
            let last: Character = s.lastIndex(of: ".")! > s.lastIndex(of: ",")! ? "." : ","
            s = s.filter { $0 != (last == "." ? "," : ".") }.replacingOccurrences(of: ",", with: ".")
        } else if commas > 0 {
            s = commas > 1 || groups(",") && decimal != "," ? s.filter { $0 != "," } : s.replacingOccurrences(of: ",", with: ".")
        } else if dots > 1 || dots == 1 && groups(".") && decimal == "," {
            s = s.filter { $0 != "." }
        }
        return Double(s)
    }

    /// As exact as the amount deserves: "473 ml", "22.2 °C", "8.05 km".
    private static func described(_ m: Measurement<some Dimension>) -> String {
        let size = abs(m.value)
        let digits = size >= 100 ? 0 : size >= 10 ? 1 : size >= 1 ? 2 : 3
        let number = m.value.formatted(.number.precision(.fractionLength(0...digits)))
        let symbol = names[m.unit.symbol] ?? m.unit.symbol
        return "\(number == "-0" ? "0" : number) \(symbol)"
    }

    /// Where Foundation's symbol is not what people write.
    private static let names = ["kph": "km/h", "ft²": "sq ft", "mL": "ml", "L/100km": "l/100 km", "lbf/in²": "psi", "kCal": "kcal"]
}
