#include "geo.h"

#include <cmath>

namespace twin_traffic {

namespace {

constexpr double kA = 6378137.0;
constexpr double kF = 1.0 / 298.257223563;
constexpr double kE2 = kF * (2.0 - kF);

// Krueger series coefficients (Karney 2011), 4th order in n.
struct Series {
	double n, A, e, alpha[5], beta[5], delta[5];
	Series() {
		n = kF / (2.0 - kF);
		const double n2 = n * n, n3 = n2 * n, n4 = n3 * n;
		A = kA / (1.0 + n) * (1.0 + n2 / 4.0 + n4 / 64.0);
		e = std::sqrt(kE2);
		alpha[1] = n / 2 - 2 * n2 / 3 + 5 * n3 / 16 + 41 * n4 / 180;
		alpha[2] = 13 * n2 / 48 - 3 * n3 / 5 + 557 * n4 / 1440;
		alpha[3] = 61 * n3 / 240 - 103 * n4 / 140;
		alpha[4] = 49561 * n4 / 161280;
		beta[1] = n / 2 - 2 * n2 / 3 + 37 * n3 / 96 - n4 / 360;
		beta[2] = n2 / 48 + n3 / 15 - 437 * n4 / 1440;
		beta[3] = 17 * n3 / 480 - 37 * n4 / 840;
		beta[4] = 4397 * n4 / 161280;
		delta[1] = 2 * n - 2 * n2 / 3 - 2 * n3 + 116 * n4 / 45;
		delta[2] = 7 * n2 / 3 - 8 * n3 / 5 - 227 * n4 / 45;
		delta[3] = 56 * n3 / 15 - 136 * n4 / 35;
		delta[4] = 4279 * n4 / 630;
	}
};

const Series &series() {
	static const Series s;
	return s;
}

// Northing on the central meridian (lon = lon0) of a latitude, without the false origin.
void tm_raw(double lat, double dlon, double &x, double &y) {
	const Series &s = series();
	const double sl = std::sin(lat);
	const double t = std::sinh(std::atanh(sl) - s.e * std::atanh(s.e * sl));
	const double xi = std::atan2(t, std::cos(dlon));
	const double eta = std::atanh(std::sin(dlon) / std::sqrt(1.0 + t * t));
	double X = eta, Y = xi;
	for (int j = 1; j <= 4; ++j) {
		X += s.alpha[j] * std::cos(2 * j * xi) * std::sinh(2 * j * eta);
		Y += s.alpha[j] * std::sin(2 * j * xi) * std::cosh(2 * j * eta);
	}
	x = s.A * X;
	y = s.A * Y;
}

} // namespace

Vec3d geodetic_to_ecef(double lat, double lon, double h) {
	const double sl = std::sin(lat), cl = std::cos(lat);
	const double N = kA / std::sqrt(1.0 - kE2 * sl * sl);
	return {(N + h) * cl * std::cos(lon), (N + h) * cl * std::sin(lon), (N * (1.0 - kE2) + h) * sl};
}

Vec3d ecef_to_geodetic(const Vec3d &p) {
	const double lon = std::atan2(p[1], p[0]);
	const double r = std::hypot(p[0], p[1]);
	double lat = std::atan2(p[2], r * (1.0 - kE2));
	double h = 0.0;
	for (int i = 0; i < 6; ++i) {
		const double sl = std::sin(lat);
		const double N = kA / std::sqrt(1.0 - kE2 * sl * sl);
		h = r / std::cos(lat) - N;
		lat = std::atan2(p[2], r * (1.0 - kE2 * N / (N + h)));
	}
	return {lat, lon, h};
}

Vec3d ellipsoid_up(double lat, double lon) {
	return {std::cos(lat) * std::cos(lon), std::cos(lat) * std::sin(lon), std::sin(lat)};
}

Vec3d normalized(const Vec3d &a) {
	const double l = std::sqrt(dot(a, a));
	return l > 0 ? scale(a, 1.0 / l) : a;
}

TransverseMercator::TransverseMercator(double lat0, double lon0) : lat0_(lat0), lon0_(lon0) {
	double x;
	tm_raw(lat0, 0.0, x, y0_);
}

void TransverseMercator::forward(double lat, double lon, double &x, double &y) const {
	tm_raw(lat, lon - lon0_, x, y);
	y -= y0_;
}

void TransverseMercator::inverse(double x, double y, double &lat, double &lon) const {
	const Series &s = series();
	const double xi = (y + y0_) / s.A, eta = x / s.A;
	double xp = xi, ep = eta;
	for (int j = 1; j <= 4; ++j) {
		xp -= s.beta[j] * std::sin(2 * j * xi) * std::cosh(2 * j * eta);
		ep -= s.beta[j] * std::cos(2 * j * xi) * std::sinh(2 * j * eta);
	}
	const double chi = std::asin(std::sin(xp) / std::cosh(ep));
	lat = chi;
	for (int j = 1; j <= 4; ++j) lat += s.delta[j] * std::sin(2 * j * chi);
	lon = lon0_ + std::atan2(std::sinh(ep), std::cos(xp));
}

} // namespace twin_traffic
