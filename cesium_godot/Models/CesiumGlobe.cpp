#include "CesiumGlobe.h"
#include "Models/CesiumGDTileset.h"
#include "glm/ext/vector_double3.hpp"
#include "godot_cpp/core/math.hpp"
#include "godot_cpp/variant/vector3.hpp"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <optional>

#if defined(CESIUM_GD_EXT)
#include <godot_cpp/classes/viewport.hpp>
#include <godot_cpp/classes/camera3d.hpp>
#elif defined(CESIUM_GD_MODULE)
#include "scene/main/viewport.h"
#include "scene/3d/camera_3d.h"
#endif

#include "CesiumGeometry/IntersectionTests.h"
#include "CesiumGeometry/Ray.h"
#include "CesiumGeospatial/Cartographic.h"
#include "CesiumGeospatial/Ellipsoid.h"
#include "../Utils/CesiumMathUtils.h"

namespace {

using CesiumGeospatial::Cartographic;
using CesiumGeospatial::Ellipsoid;

/// The two conversions everything here goes through, in double precision: latitude and longitude in degrees, height in
/// metres above the WGS84 ellipsoid.
glm::dvec3 lla_of_ecef(const glm::dvec3& ecef) {
	const std::optional<glm::dvec3> ground = Ellipsoid::WGS84.scaleToGeodeticSurface(ecef);
	if (!ground) { // the centre of the Earth has no latitude
		return glm::dvec3(0.0, 0.0, -Ellipsoid::WGS84.getMaximumRadius());
	}
	// (Ellipsoid::cartesianToCartographic takes the arcsine, which is a centimetre off next to a pole)
	const glm::dvec3 up = Ellipsoid::WGS84.geodeticSurfaceNormal(*ground);
	const double height = glm::dot(ecef - *ground, up);
	return glm::dvec3(glm::degrees(std::atan2(up.z, std::hypot(up.x, up.y))), glm::degrees(std::atan2(up.y, up.x)), height);
}

glm::dvec3 ecef_of_lla(const glm::dvec3& lla) {
	return Ellipsoid::WGS84.cartographicToCartesian(Cartographic::fromDegrees(lla.y, lla.x, lla.z));
}

PackedFloat64Array packed(const glm::dvec3& v) {
	PackedFloat64Array out;
	out.resize(3);
	out.set(0, v.x);
	out.set(1, v.y);
	out.set(2, v.z);
	return out;
}

} // namespace

Transform3D CesiumGeoreference::get_tx_engine_to_ecef() const
{
	return this->get_global_transform().affine_inverse(); // (it may scale)
}

Transform3D CesiumGeoreference::get_tx_ecef_to_engine() const
{
	return this->get_global_transform();
}

Vector3 CesiumGeoreference::get_global_center_position()
{
	return this->get_global_position();
}

Vector3 CesiumGeoreference::get_mouse_pos_ecef()
{
	Viewport* viewport = this->get_viewport();
	Camera3D* cam = viewport->get_camera_3d();
	const Vector2 mousePos = viewport->get_mouse_position();

	ERR_FAIL_NULL_V(cam, Vector3(NAN, NAN, NAN));
	// The bare ellipsoid: Cesium3DTileset::raycast finds the terrain
	return this->ray_to_surface(cam->project_ray_origin(mousePos), cam->project_ray_normal(mousePos));
}

Vector3 CesiumGeoreference::get_ellipsoid_dimensions() const
{
	return CesiumMathUtils::from_glm_vec3(CesiumGeospatial::Ellipsoid::WGS84.getRadii());
}

int CesiumGeoreference::get_origin_type() const {
	return static_cast<int32_t>(this->m_originType);
}

CesiumGeoreference::OriginType CesiumGeoreference::get_origin_type_raw() const {
	return this->m_originType;
}

void CesiumGeoreference::set_origin_type(int type) {
	this->m_originType = static_cast<OriginType>(type);
	this->update_frame();
}

int CesiumGeoreference::get_frame_type() const {
	return static_cast<int32_t>(this->m_frameType);
}

void CesiumGeoreference::set_frame_type(int type) {
	this->m_frameType = static_cast<FrameType>(type);
	this->update_frame();
}

void CesiumGeoreference::set_origin_ecef(double x, double y, double z) {
	glm::dvec3 prevPos = this->m_ecefPosition;
	this->m_ecefPosition = glm::dvec3(x, y, z);
	this->move_origin(prevPos);
}

void CesiumGeoreference::set_origin_lla(double latitudeDeg, double longitudeDeg, double height) {
	glm::dvec3 prevPos = this->m_ecefPosition;
	this->m_ecefPosition = ecef_of_lla(glm::dvec3(latitudeDeg, longitudeDeg, height));
	this->move_origin(prevPos);
}

Basis CesiumGeoreference::get_ecef_to_engine_basis() const {
	if (this->m_frameType == FrameType::EarthFixed || this->m_originType == OriginType::TrueOrigin) {
		// Legacy: rotate -90 degrees about X (ECEF Z-up -> engine Y-up)
		Basis legacy;
		legacy.rows[0] = Vector3(1, 0, 0);
		legacy.rows[1] = Vector3(0, 0, 1);
		legacy.rows[2] = Vector3(0, -1, 0);
		return legacy;
	}
	// East / Up / South at the origin, computed in double precision.
	// Up is the geodetic (ellipsoid) normal, so "level" matches the terrain and the sky.
	const glm::dvec3 up = CesiumGeospatial::Ellipsoid::WGS84.geodeticSurfaceNormal(this->m_ecefPosition);
	glm::dvec3 east = glm::cross(glm::dvec3(0.0, 0.0, 1.0), up);
	const double eastLength = glm::length(east);
	east = eastLength > 1e-12 ? east / eastLength : glm::dvec3(0.0, 1.0, 0.0); // at the poles
	const glm::dvec3 south = glm::cross(east, up);
	Basis basis;
	basis.rows[0] = CesiumMathUtils::from_glm_vec3(east);
	basis.rows[1] = CesiumMathUtils::from_glm_vec3(up);
	basis.rows[2] = CesiumMathUtils::from_glm_vec3(south);
	return basis;
}

void CesiumGeoreference::update_frame() {
	Basis basis = this->get_ecef_to_engine_basis();
	basis.scale(Vector3(1, 1, 1) * this->m_scaleFactor);
	if (this->is_inside_tree()) {
		this->set_global_transform(Transform3D(basis, Vector3()));
	} else {
		this->set_transform(Transform3D(basis, Vector3()));
	}
}

double CesiumGeoreference::get_ecef_x() const
{
	return this->m_ecefPosition.x;
}

void CesiumGeoreference::set_ecef_x(double x)
{
	glm::dvec3 prevPos = this->m_ecefPosition;
	this->m_ecefPosition.x = x;
	this->move_origin(prevPos);
}

double CesiumGeoreference::get_ecef_y() const
{
	return this->m_ecefPosition.y;
}

void CesiumGeoreference::set_ecef_y(double y)
{
	glm::dvec3 prevPos = this->m_ecefPosition;
	this->m_ecefPosition.y = y;
	this->move_origin(prevPos);
}

double CesiumGeoreference::get_ecef_z() const
{
	return this->m_ecefPosition.z;
}

void CesiumGeoreference::set_ecef_z(double z)
{
	glm::dvec3 prevPos = this->m_ecefPosition;
	this->m_ecefPosition.z = z;
	this->move_origin(prevPos);
}

real_t CesiumGeoreference::get_scale_factor() const
{
	return this->m_scaleFactor;
}

void CesiumGeoreference::set_scale_factor(real_t factor)
{
	this->m_scaleFactor = factor;
	this->update_frame();
}

const glm::dvec3& CesiumGeoreference::get_ecef_position() const
{
	return this->m_ecefPosition;
}

void CesiumGeoreference::set_latitude(double lat) {
	glm::dvec3 lla = this->get_lla();
	lla.x = lat;
	this->set_origin_lla(lla.x, lla.y, lla.z);
}

void CesiumGeoreference::set_longitude(double longitude) {
	glm::dvec3 lla = this->get_lla();
	lla.y = longitude;
	this->set_origin_lla(lla.x, lla.y, lla.z);
}

void CesiumGeoreference::set_altitude(double alt) {
	glm::dvec3 lla = this->get_lla();
	lla.z = alt;
	this->set_origin_lla(lla.x, lla.y, lla.z);
}

double CesiumGeoreference::get_latitude() const {
	return this->get_lla().x;
}

double CesiumGeoreference::get_longitude() const {
	return this->get_lla().y;
}

double CesiumGeoreference::get_altitude() const {
	return this->get_lla().z;
}

glm::dvec3 CesiumGeoreference::get_lla() const {
	return lla_of_ecef(this->m_ecefPosition);
}

PackedFloat64Array CesiumGeoreference::ecef_to_lla(double x, double y, double z) {
	return packed(lla_of_ecef(glm::dvec3(x, y, z)));
}

PackedFloat64Array CesiumGeoreference::lla_to_ecef(double latitudeDeg, double longitudeDeg, double height) {
	return packed(ecef_of_lla(glm::dvec3(latitudeDeg, longitudeDeg, height)));
}

Vector3 CesiumGeoreference::ecef_to_lat_lon_alt_rad(const EcefVector3& ecef) const {
	const glm::dvec3 lla = lla_of_ecef(CesiumMathUtils::to_glm_dvec3(ecef));
	return Vector3(glm::radians(lla.x), glm::radians(lla.y), lla.z);
}

Vector3 CesiumGeoreference::ecef_to_lat_lon_alt_deg(const EcefVector3& ecef) const {
	return CesiumMathUtils::from_glm_vec3(lla_of_ecef(CesiumMathUtils::to_glm_dvec3(ecef)));
}

EcefVector3 CesiumGeoreference::lat_lon_alt_rad_to_ecef(const Vector3& lla) const {
	return CesiumMathUtils::from_glm_vec3(ecef_of_lla(glm::dvec3(glm::degrees(static_cast<double>(lla.x)), glm::degrees(static_cast<double>(lla.y)), lla.z)));
}

void CesiumGeoreference::register_tileset_to_move_origin(Cesium3DTileset* tileset) {
	if (std::find(this->m_trackedTilesets.begin(), this->m_trackedTilesets.end(), tileset) == this->m_trackedTilesets.end()) {
		this->m_trackedTilesets.push_back(tileset);
	}
}

void CesiumGeoreference::unregister_tileset(Cesium3DTileset* tileset) {
	this->m_trackedTilesets.erase(std::remove(this->m_trackedTilesets.begin(), this->m_trackedTilesets.end(), tileset), this->m_trackedTilesets.end());
}

glm::dvec3 CesiumGeoreference::engine_to_ecef(const Vector3& position) const {
	// The node only turns (and scales) the engine frame: its (0, 0, 0) is the origin's ECEF position
	const glm::dvec3 offset = CesiumMathUtils::to_glm_dvec3(this->get_tx_engine_to_ecef().basis.xform(position));
	return this->m_originType == OriginType::TrueOrigin ? offset : this->m_ecefPosition + offset;
}

void CesiumGeoreference::move_origin(glm::dvec3 previousPosition)
{
	// Callers set the origin every frame; re-placing every tile for no change costs time
	if (previousPosition == this->m_ecefPosition && this->m_frameApplied) {
		return;
	}
	this->m_frameApplied = true;
	// The local horizontal frame follows the origin: one node transform for all tiles
	this->update_frame();
	// Tiles keep their ECEF anchor in double precision and are re-placed relative to the origin
	const glm::dvec3 origin = this->m_originType == OriginType::TrueOrigin ? glm::dvec3(0.0) : this->m_ecefPosition;
	for (Cesium3DTileset* tileset : this->m_trackedTilesets) {
		tileset->move_origin(origin);
	}
}

Vector3 CesiumGeoreference::ray_to_surface(const Vector3& origin, const Vector3& direction) const
{
	const Vector3 directionEcef = this->get_tx_engine_to_ecef().basis.xform(direction);
	if (directionEcef.length_squared() <= 0.0f) {
		return Vector3(NAN, NAN, NAN);
	}
	const CesiumGeometry::Ray ray(this->engine_to_ecef(origin), glm::normalize(CesiumMathUtils::to_glm_dvec3(directionEcef)));
	const std::optional<glm::dvec2> t = CesiumGeometry::IntersectionTests::rayEllipsoid(ray, Ellipsoid::WGS84.getRadii());
	if (!t || t->y < 0.0) {
		return Vector3(NAN, NAN, NAN);
	}
	// From inside the ellipsoid (the ground lies below it in places) the surface is where the ray leaves it
	return CesiumMathUtils::from_glm_vec3(ray.pointFromDistance(t->x > 0.0 ? t->x : t->y));
}

Vector3 CesiumGeoreference::get_normal_at_surface_pos(const EcefVector3& ecef) const
{
	const CesiumGeospatial::Ellipsoid& wgs84 = CesiumGeospatial::Ellipsoid::WGS84;
	glm::dvec3 surfaceNormal = wgs84.geodeticSurfaceNormal(CesiumMathUtils::to_glm_dvec3(ecef));
	Vector3 gdNormal = CesiumMathUtils::from_glm_vec3(surfaceNormal);
	gdNormal = this->get_tx_ecef_to_engine().basis.xform(gdNormal).normalized();
	return gdNormal;
}

void CesiumGeoreference::_bind_methods()
{
	ClassDB::bind_method(D_METHOD("get_tx_engine_to_ecef"), &CesiumGeoreference::get_tx_engine_to_ecef);
	ClassDB::bind_method(D_METHOD("get_tx_ecef_to_engine"), &CesiumGeoreference::get_tx_ecef_to_engine);

	ClassDB::bind_static_method("CesiumGeoreference", D_METHOD("ecef_to_lla", "x", "y", "z"), &CesiumGeoreference::ecef_to_lla);
	ClassDB::bind_static_method("CesiumGeoreference", D_METHOD("lla_to_ecef", "latitude", "longitude", "height"), &CesiumGeoreference::lla_to_ecef);
	ClassDB::bind_method(D_METHOD("ecef_to_lat_lon_alt_deg", "ecef"), &CesiumGeoreference::ecef_to_lat_lon_alt_deg);
	ClassDB::bind_method(D_METHOD("ecef_to_lat_lon_alt_rad", "ecef"), &CesiumGeoreference::ecef_to_lat_lon_alt_rad);
	ClassDB::bind_method(D_METHOD("lat_lon_alt_rad_to_ecef", "lla"), &CesiumGeoreference::lat_lon_alt_rad_to_ecef);
	ClassDB::bind_method(D_METHOD("get_global_center_position"), &CesiumGeoreference::get_global_center_position);
	ClassDB::bind_method(D_METHOD("get_mouse_pos_ecef"), &CesiumGeoreference::get_mouse_pos_ecef);
	ClassDB::bind_method(D_METHOD("ray_to_surface", "origin", "direction"), &CesiumGeoreference::ray_to_surface);
	ClassDB::bind_method(D_METHOD("get_ellipsoid_dimensions"), &CesiumGeoreference::get_ellipsoid_dimensions);
	ClassDB::bind_method(D_METHOD("get_normal_at_surface_pos"), &CesiumGeoreference::get_normal_at_surface_pos);

	ClassDB::bind_method(D_METHOD("get_ecef_x"), &CesiumGeoreference::get_ecef_x);
	ClassDB::bind_method(D_METHOD("set_ecef_x", "ecefX"), &CesiumGeoreference::set_ecef_x);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "ecefX"), "set_ecef_x", "get_ecef_x");

	ClassDB::bind_method(D_METHOD("get_ecef_y"), &CesiumGeoreference::get_ecef_y);
	ClassDB::bind_method(D_METHOD("set_ecef_y", "ecefY"), &CesiumGeoreference::set_ecef_y);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "ecefY"), "set_ecef_y", "get_ecef_y");

	ClassDB::bind_method(D_METHOD("get_ecef_z"), &CesiumGeoreference::get_ecef_z);
	ClassDB::bind_method(D_METHOD("set_ecef_z", "ecefZ"), &CesiumGeoreference::set_ecef_z);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "ecefZ"), "set_ecef_z", "get_ecef_z");

	ClassDB::bind_method(D_METHOD("get_scale_factor"), &CesiumGeoreference::get_scale_factor);
	ClassDB::bind_method(D_METHOD("set_scale_factor", "scale_factor"), &CesiumGeoreference::set_scale_factor);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "scale_factor"), "set_scale_factor", "get_scale_factor");
		

	ClassDB::bind_method(D_METHOD("set_latitude", "latitude"), &CesiumGeoreference::set_latitude);
	ClassDB::bind_method(D_METHOD("get_latitude"), &CesiumGeoreference::get_latitude);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "latitude"), "set_latitude", "get_latitude");

	// Longitude
	ClassDB::bind_method(D_METHOD("set_longitude", "longitude"), &CesiumGeoreference::set_longitude);
	ClassDB::bind_method(D_METHOD("get_longitude"), &CesiumGeoreference::get_longitude);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "longitude"), "set_longitude", "get_longitude");

	// Altitude
	ClassDB::bind_method(D_METHOD("set_altitude", "altitude"), &CesiumGeoreference::set_altitude);
	ClassDB::bind_method(D_METHOD("get_altitude"), &CesiumGeoreference::get_altitude);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "altitude"), "set_altitude", "get_altitude");
	
	
	ClassDB::bind_method(D_METHOD("get_origin_type"), &CesiumGeoreference::get_origin_type);
	ClassDB::bind_method(D_METHOD("set_origin_type", "data_source"), &CesiumGeoreference::set_origin_type);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "origin_type", PROPERTY_HINT_ENUM, "Cartographic Origin,True Origin"), "set_origin_type", "get_origin_type");
	ClassDB::bind_integer_constant(get_class_static(), "OriginType", "CartographicOrigin", static_cast<int32_t>(OriginType::CartographicOrigin));
	ClassDB::bind_integer_constant(get_class_static(), "OriginType", "TrueOrigin", static_cast<int32_t>(OriginType::TrueOrigin));

	ClassDB::bind_method(D_METHOD("get_frame_type"), &CesiumGeoreference::get_frame_type);
	ClassDB::bind_method(D_METHOD("set_frame_type", "frame_type"), &CesiumGeoreference::set_frame_type);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "frame_type", PROPERTY_HINT_ENUM, "Local Horizontal (East-Up-South),Earth Fixed (legacy)"), "set_frame_type", "get_frame_type");
	ClassDB::bind_integer_constant(get_class_static(), "FrameType", "LocalHorizontal", static_cast<int32_t>(FrameType::LocalHorizontal));
	ClassDB::bind_integer_constant(get_class_static(), "FrameType", "EarthFixed", static_cast<int32_t>(FrameType::EarthFixed));

	ClassDB::bind_method(D_METHOD("set_origin_ecef", "x", "y", "z"), &CesiumGeoreference::set_origin_ecef);
	ClassDB::bind_method(D_METHOD("set_origin_lla", "latitude", "longitude", "height"), &CesiumGeoreference::set_origin_lla);
	ClassDB::bind_method(D_METHOD("get_ecef_to_engine_basis"), &CesiumGeoreference::get_ecef_to_engine_basis);
	ClassDB::bind_method(D_METHOD("update_frame"), &CesiumGeoreference::update_frame);
}

void CesiumGeoreference::_enter_tree() {
	// The transform is derived from the frame type and the origin, whatever the scene saved
	this->update_frame();
}
	
