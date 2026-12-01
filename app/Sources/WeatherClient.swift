import CoreLocation
import Security
import WeatherKit

struct WeatherSnapshot {
    let city: String
    let temperature: Measurement<UnitTemperature>
    let apparentTemperature: Measurement<UnitTemperature>
    let condition: String
    let symbolName: String
    let date: Date
    let attributionURL: URL
    let lightMarkURL: URL
    let darkMarkURL: URL

    static func displayTemperature(_ value: Measurement<UnitTemperature>, locale: Locale) -> String {
        value.formatted(.measurement(width: .abbreviated, usage: .weather, hidesScaleName: false,
                                     numberFormatStyle: .number.precision(.fractionLength(0))).locale(locale))
    }
}

enum WeatherLookupError: Error { case cityNotFound }

/// The WeatherKit values DockGrove shows, separated from WeatherKit types so tests can supply them.
struct WeatherReading {
    let temperature: Measurement<UnitTemperature>
    let apparentTemperature: Measurement<UnitTemperature>
    let condition: String
    let symbolName: String
    let date: Date
    let attributionURL: URL
    let lightMarkURL: URL
    let darkMarkURL: URL
}

enum AppleWeatherClient {
    // Read the entitlement of the running, signed process. A capability listed in the
    // Xcode project does not grant access to an independently distributed review build.
    static let hasEntitlement = SecTaskCreateFromSelf(nil).flatMap { task in
        SecTaskCopyValueForEntitlement(task, "com.apple.developer.weatherkit" as CFString, nil) as? Bool
    } == true
    static let unavailableMessage = String(localized: "Apple Weather isn’t available in this build.")
    typealias Geocode = (String) async throws -> [CLPlacemark]
    typealias Current = (CLLocation) async throws -> WeatherReading
    /// Apple's geocoder and WeatherKit. Tests replace these with local fixtures.
    static var geocode: Geocode = { try await CLGeocoder().geocodeAddressString($0) }
    static var current: Current = AppleWeatherClient.liveCurrent
    @MainActor static func fetch(city: String, enabled: Bool = hasEntitlement,
                                 geocode: Geocode = geocode, current: Current = current) async throws -> WeatherSnapshot {
        guard enabled else { throw WeatherError.permissionDenied }
        // Geocode only the entered city; never request the device's location.
        let places: [CLPlacemark]
        do { places = try await geocode(city) }
        catch let error as CLError where error.code == .geocodeFoundNoResult { throw WeatherLookupError.cityNotFound }
        guard let place = places.first(where: { $0.location != nil }), let location = place.location else {
            throw WeatherLookupError.cityNotFound
        }
        let weather = try await current(location)
        let name = [place.locality ?? place.name, place.administrativeArea, place.country]
            .compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: ", ")
        return WeatherSnapshot(city: name.isEmpty ? city : name,
            temperature: weather.temperature, apparentTemperature: weather.apparentTemperature,
            condition: weather.condition, symbolName: weather.symbolName, date: weather.date,
            attributionURL: weather.attributionURL, lightMarkURL: weather.lightMarkURL,
            darkMarkURL: weather.darkMarkURL)
    }
    /// WeatherKit current conditions and the attribution it requires.
    static func liveCurrent(_ location: CLLocation) async throws -> WeatherReading {
        let service = WeatherService.shared
        async let current = service.weather(for: location, including: .current)
        async let attribution = service.attribution
        let (weather, credit) = try await (current, attribution)
        return WeatherReading(temperature: weather.temperature, apparentTemperature: weather.apparentTemperature,
            condition: weather.condition.description, symbolName: weather.symbolName, date: weather.date,
            attributionURL: credit.legalPageURL, lightMarkURL: credit.combinedMarkLightURL, darkMarkURL: credit.combinedMarkDarkURL)
    }
}
