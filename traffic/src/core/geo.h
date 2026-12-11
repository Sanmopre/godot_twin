// WGS84 geodesy for the traffic module: geodetic <-> ECEF, and a transverse Mercator projection centred on the
// traffic area (SUMO works in a plane; metric and conformal, scale error < 1e-6 within ~10 km of the centre).
#pragma once

#include <array>

namespace twin_traffic {

using Vec3d = std::array<double, 3>;

constexpr double kPi = 3.14159265358979323846;
constexpr double kDeg = kPi / 180.0;

// Latitude and longitude in radians, height in metres above the ellipsoid.
Vec3d geodetic_to_ecef(double lat, double lon, double h);
// Returns {lat, lon, h} (radians, metres).
Vec3d ecef_to_geodetic(const Vec3d &ecef);
// Unit normal of the ellipsoid (geodetic up) at a latitude / longitude (radians).
Vec3d ellipsoid_up(double lat, double lon);

// Transverse Mercator (Krueger series, 4th order) with its central meridian and origin at (lat0, lon0), scale 1.
// x east, y north, metres; (0, 0) at the centre.
class TransverseMercator {
public:
	TransverseMercator() = default;
	TransverseMercator(double lat0, double lon0);
	void forward(double lat, double lon, double &x, double &y) const;
	void inverse(double x, double y, double &lat, double &lon) const;
	double lat0() const { return lat0_; }
	double lon0() const { return lon0_; }

private:
	double lat0_ = 0, lon0_ = 0, y0_ = 0;
};

inline Vec3d sub(const Vec3d &a, const Vec3d &b) { return {a[0] - b[0], a[1] - b[1], a[2] - b[2]}; }
inline Vec3d add(const Vec3d &a, const Vec3d &b) { return {a[0] + b[0], a[1] + b[1], a[2] + b[2]}; }
inline Vec3d scale(const Vec3d &a, double s) { return {a[0] * s, a[1] * s, a[2] * s}; }
inline double dot(const Vec3d &a, const Vec3d &b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
inline Vec3d cross(const Vec3d &a, const Vec3d &b) {
	return {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]};
}
Vec3d normalized(const Vec3d &a);

} // namespace twin_traffic
