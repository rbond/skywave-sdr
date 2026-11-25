import Foundation

enum SatelliteIllumination: String, Sendable, Equatable {
    case sunlit = "Sunlit"
    case penumbra = "Partial eclipse"
    case eclipsed = "Eclipsed"
}

struct SatelliteVisibility: Sendable, Equatable {
    let illumination: SatelliteIllumination
    let elevation: Double
    let sunElevation: Double
    var aboveHorizon: Bool { elevation > 0 }
    /// Geometric viewing opportunity, not a brightness/weather prediction.
    var potentiallyVisible: Bool { aboveHorizon && illumination != .eclipsed && sunElevation <= -6 }
    var visualDescription: String {
        if !aboveHorizon { return "Below your horizon" }
        if illumination == .eclipsed { return "In Earth's shadow" }
        if sunElevation > -6 { return "Sky too bright for this estimate" }
        return "Potentially visible"
    }
}

enum SatelliteSolarGeometry {
    static let earthRadiusKm = 6378.137
    static let sunRadiusKm = 695_700.0
    static let auKm = 149_597_870.7

    static func siderealAngle(julianDay jd: Double) -> Double {
        let t = (jd - 2451545) / 36525
        return (280.46061837 + 360.98564736629 * (jd - 2451545) + 0.000387933 * t * t - t * t * t / 38710000)
            .truncatingRemainder(dividingBy: 360) * .pi / 180
    }

    /// Low-accuracy solar equatorial direction of date, in the TEME approximation
    /// used for geometric pass planning. AU distance varies with Earth's orbit.
    static func sunPosition(julianDay jd: Double) -> Vector {
        let anomaly = (357.529 + 0.98560028 * (jd - 2451545)) * .pi / 180
        let distance = auKm * (1.00014 - 0.01671 * cos(anomaly) - 0.00014 * cos(2 * anomaly))
        let direction = solarCel(julianDays: jd)
        return Vector(direction.x * distance, direction.y * distance, direction.z * distance)
    }

    /// Finite solar/Earth disk geometry following Kelso's umbra/penumbra test:
    /// https://celestrak.org/columns/v03n01/
    /// Both input positions are geocentric vectors in the same equatorial frame.
    /// The spherical Earth model omits atmosphere/refraction and terrain.
    static func illumination(satellite: Vector, sun: Vector) throws -> SatelliteIllumination {
        let earthDistance = satellite.magnitude(), toSun = sun - satellite, sunDistance = toSun.magnitude()
        guard [satellite.x, satellite.y, satellite.z, sun.x, sun.y, sun.z].allSatisfy(\.isFinite),
              earthDistance.isFinite, sunDistance.isFinite, earthDistance > earthRadiusKm, sunDistance > sunRadiusKm else {
            throw SatellitePlannerError.invalid("Invalid solar-shadow geometry.")
        }
        let earthAngle = asin(earthRadiusKm / earthDistance)
        let sunAngle = asin(sunRadiusKm / sunDistance)
        let separation = acos(max(-1, min(1, -dotProduct(satellite, toSun) / (earthDistance * sunDistance))))
        if earthAngle >= sunAngle + separation { return .eclipsed }
        if separation < earthAngle + sunAngle { return .penumbra }
        return .sunlit
    }
}
