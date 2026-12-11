#include "glb.h"

#include <algorithm>
#include <cstring>
#include <fstream>
#include <iterator>

namespace twin_traffic {

namespace {

uint32_t u32(const uint8_t *p) {
	uint32_t v;
	std::memcpy(&v, p, 4);
	return v;
}

int component_size(int type) {
	switch (type) {
		case 5120: case 5121: return 1;  // BYTE, UNSIGNED_BYTE
		case 5122: case 5123: return 2;  // SHORT, UNSIGNED_SHORT
		case 5125: case 5126: return 4;  // UNSIGNED_INT, FLOAT
		default: return 0;
	}
}

int components_of(const std::string &type) {
	if (type == "SCALAR") return 1;
	if (type == "VEC2") return 2;
	if (type == "VEC3") return 3;
	if (type == "VEC4") return 4;
	if (type == "MAT4") return 16;
	return 0;
}

// Bytes of a buffer view, or {nullptr, 0}.
std::pair<const uint8_t *, size_t> view_bytes(const Glb &glb, int view) {
	const json::Value &v = glb.doc["bufferViews"][size_t(view)];
	if (!v.is_object()) return {nullptr, 0};
	const size_t off = size_t(v["byteOffset"].integer(0));
	const size_t len = size_t(v["byteLength"].integer(0));
	if (off + len > glb.bin.size()) return {nullptr, 0};
	return {glb.bin.data() + off, len};
}

double read_component(const uint8_t *p, const std::string &ct) {
	if (ct == "FLOAT32") { float f; std::memcpy(&f, p, 4); return f; }
	if (ct == "FLOAT64") { double d; std::memcpy(&d, p, 8); return d; }
	if (ct == "UINT8") return *p;
	if (ct == "INT8") return int8_t(*p);
	if (ct == "UINT16") { uint16_t v; std::memcpy(&v, p, 2); return v; }
	if (ct == "INT16") { int16_t v; std::memcpy(&v, p, 2); return v; }
	if (ct == "UINT32") { uint32_t v; std::memcpy(&v, p, 4); return v; }
	if (ct == "INT32") { int32_t v; std::memcpy(&v, p, 4); return v; }
	if (ct == "UINT64") { uint64_t v; std::memcpy(&v, p, 8); return double(v); }
	if (ct == "INT64") { int64_t v; std::memcpy(&v, p, 8); return double(v); }
	return 0.0;
}

size_t metadata_size(const std::string &ct) {
	if (ct == "INT8" || ct == "UINT8") return 1;
	if (ct == "INT16" || ct == "UINT16") return 2;
	if (ct == "INT32" || ct == "UINT32" || ct == "FLOAT32") return 4;
	if (ct == "INT64" || ct == "UINT64" || ct == "FLOAT64") return 8;
	return 0;
}

} // namespace

bool load_glb(const std::string &path, Glb &out, std::string &error) {
	std::ifstream f(path, std::ios::binary);
	if (!f) { error = "cannot open " + path; return false; }
	std::vector<uint8_t> data((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
	if (data.size() < 20 || u32(data.data()) != 0x46546C67u) { error = path + ": not a GLB"; return false; }
	size_t p = 12;
	bool have_json = false;
	out.bin.clear();
	while (p + 8 <= data.size()) {
		const uint32_t len = u32(&data[p]);
		const uint32_t kind = u32(&data[p + 4]);
		if (p + 8 + len > data.size()) { error = path + ": truncated chunk"; return false; }
		if (kind == 0x4E4F534Au) {  // JSON
			try {
				out.doc = json::parse(std::string_view(reinterpret_cast<const char *>(&data[p + 8]), len));
			} catch (const std::exception &e) {
				error = path + ": " + e.what();
				return false;
			}
			have_json = true;
		} else if (kind == 0x004E4942u) {  // BIN
			out.bin.assign(data.begin() + long(p + 8), data.begin() + long(p + 8 + len));
		}
		p += 8 + ((len + 3u) & ~3u);
	}
	if (!have_json) { error = path + ": no JSON chunk"; return false; }
	return true;
}

std::vector<float> accessor_floats(const Glb &glb, int accessor, int &components) {
	std::vector<float> out;
	components = 0;
	const json::Value &a = glb.doc["accessors"][size_t(accessor)];
	if (!a.is_object() || !a.find("bufferView")) return out;
	const int ct = int(a["componentType"].integer());
	const int cs = component_size(ct);
	const int nc = components_of(a["type"].str());
	const size_t count = size_t(a["count"].integer());
	if (!cs || !nc) return out;
	const int view = int(a["bufferView"].integer());
	const json::Value &v = glb.doc["bufferViews"][size_t(view)];
	auto [base, len] = view_bytes(glb, view);
	if (!base) return out;
	const size_t elem = size_t(cs * nc);
	const size_t stride = v.find("byteStride") ? size_t(v["byteStride"].integer()) : elem;
	const size_t off = size_t(a["byteOffset"].integer(0));
	if (count && off + (count - 1) * stride + elem > len) return out;
	const bool normalized = a["normalized"].flag(false);
	out.resize(count * size_t(nc));
	for (size_t i = 0; i < count; ++i) {
		const uint8_t *e = base + off + i * stride;
		for (int c = 0; c < nc; ++c) {
			const uint8_t *q = e + c * cs;
			float x = 0;
			switch (ct) {
				case 5126: std::memcpy(&x, q, 4); break;
				case 5121: x = normalized ? q[0] / 255.0f : q[0]; break;
				case 5120: x = normalized ? std::max(int8_t(q[0]) / 127.0f, -1.0f) : int8_t(q[0]); break;
				case 5123: { uint16_t s; std::memcpy(&s, q, 2); x = normalized ? s / 65535.0f : s; break; }
				case 5122: { int16_t s; std::memcpy(&s, q, 2); x = normalized ? std::max(s / 32767.0f, -1.0f) : s; break; }
				case 5125: { uint32_t s; std::memcpy(&s, q, 4); x = float(s); break; }
			}
			out[i * size_t(nc) + size_t(c)] = x;
		}
	}
	components = nc;
	return out;
}

std::array<double, 16> node_matrix(const json::Value &node) {
	std::array<double, 16> m{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
	if (const json::Value *mv = node.find("matrix"); mv && mv->size() == 16) {
		for (size_t i = 0; i < 16; ++i) m[i] = (*mv)[i].num();
		return m;
	}
	const json::Value &t = node["translation"], &r = node["rotation"], &s = node["scale"];
	const double qx = r[0].num(0), qy = r[1].num(0), qz = r[2].num(0), qw = r.size() == 4 ? r[3].num(1) : 1.0;
	const double sx = s.size() == 3 ? s[0].num(1) : 1, sy = s.size() == 3 ? s[1].num(1) : 1, sz = s.size() == 3 ? s[2].num(1) : 1;
	const double R[3][3] = {{1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy - qz * qw), 2 * (qx * qz + qy * qw)},
			{2 * (qx * qy + qz * qw), 1 - 2 * (qx * qx + qz * qz), 2 * (qy * qz - qx * qw)},
			{2 * (qx * qz - qy * qw), 2 * (qy * qz + qx * qw), 1 - 2 * (qx * qx + qy * qy)}};
	const double S[3] = {sx, sy, sz};
	for (int c = 0; c < 3; ++c)
		for (int row = 0; row < 3; ++row) m[size_t(c * 4 + row)] = R[row][c] * S[c];
	m[12] = t[0].num();
	m[13] = t[1].num();
	m[14] = t[2].num();
	return m;
}

std::array<double, 3> transform_point(const std::array<double, 16> &m, double x, double y, double z) {
	return {m[0] * x + m[4] * y + m[8] * z + m[12], m[1] * x + m[5] * y + m[9] * z + m[13],
			m[2] * x + m[6] * y + m[10] * z + m[14]};
}

PropertyTable::PropertyTable(const Glb &glb, int table_index) : glb_(glb) {
	const json::Value &meta = glb.doc["extensions"]["EXT_structural_metadata"];
	const json::Value &t = meta["propertyTables"][size_t(table_index)];
	if (!t.is_object()) return;
	table_ = &t;
	count_ = size_t(t["count"].integer());
	const json::Value &k = meta["schema"]["classes"][t["class"].str()];
	if (k.is_object()) klass_ = &k;
}

bool PropertyTable::has(const std::string &name) const {
	return table_ && (*table_)["properties"].find(name) != nullptr;
}

std::vector<std::string> PropertyTable::strings(const std::string &name) const {
	std::vector<std::string> out(count_);
	if (!has(name)) return out;
	const json::Value &p = (*table_)["properties"][name];
	auto [vals, vlen] = view_bytes(glb_, int(p["values"].integer(-1)));
	auto [offs, olen] = view_bytes(glb_, int(p["stringOffsets"].integer(-1)));
	if (!vals || !offs) return out;
	const std::string ot = p.find("stringOffsetType") ? p["stringOffsetType"].str() : "UINT32";
	const size_t os = metadata_size(ot);
	if (!os || olen < (count_ + 1) * os) return out;
	for (size_t i = 0; i < count_; ++i) {
		const size_t a = size_t(read_component(offs + i * os, ot));
		const size_t b = size_t(read_component(offs + (i + 1) * os, ot));
		if (a <= b && b <= vlen) out[i].assign(reinterpret_cast<const char *>(vals + a), b - a);
	}
	return out;
}

std::vector<double> PropertyTable::numbers(const std::string &name, double fallback) const {
	std::vector<double> out(count_, fallback);
	if (!has(name) || !klass_) return out;
	const json::Value &p = (*table_)["properties"][name];
	const json::Value &def = (*klass_)["properties"][name];
	auto [vals, vlen] = view_bytes(glb_, int(p["values"].integer(-1)));
	if (!vals) return out;
	if (def["type"].str() == "BOOLEAN") {  // bitstream, LSB first
		for (size_t i = 0; i < count_ && i / 8 < vlen; ++i) out[i] = (vals[i / 8] >> (i % 8)) & 1;
		return out;
	}
	const std::string ct = def["componentType"].str();
	const size_t cs = metadata_size(ct);
	if (!cs || vlen < count_ * cs) return out;
	const bool has_no_data = def.find("noData") != nullptr;
	const double no_data = def["noData"].num();
	for (size_t i = 0; i < count_; ++i) {
		const double v = read_component(vals + i * cs, ct);
		out[i] = (has_no_data && v == no_data) ? fallback : v;
	}
	return out;
}

} // namespace twin_traffic
