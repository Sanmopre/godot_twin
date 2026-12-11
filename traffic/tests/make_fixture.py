"""Writes the test tileset of the traffic module: traffic/tests/fixture/ (committed; re-run after changing this file).

A town laid out like the generator's road layer (sumo.md, "What the tileset holds"): an area tileset.json whose child
is a roads layer tileset (asset.extras.layer = "roads") with one GLB of road ribbons. Each ribbon has its centreline
at u = 0 (TEXCOORD_0), v = distance / texture length, a cap half a width beyond each end, ECEF positions (glTF y-up)
relative to the node's translation, and one feature per OSM way (EXT_mesh_features -> EXT_structural_metadata table
with osm_id, highway, oneway, name, lanes).

Streets: a 5 x 5 grid, 200 m apart, 1100 m long, centred on 40 N 3 W; the middle east-west street is a 4-lane
primary, one north-south street is one-way, the rest are residential. They share a vertex at every crossing.

    python -I traffic/tests/make_fixture.py
"""
import json
import math
import os
import struct

LAT0, LON0 = 40.0, -3.0
SPACING, LENGTH, TEX = 200.0, 1100.0, 10.0
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixture")

A, F = 6378137.0, 1 / 298.257223563
E2 = F * (2 - F)


def ecef(lat_deg, lon_deg, h=0.0):
    lat, lon = math.radians(lat_deg), math.radians(lon_deg)
    n = A / math.sqrt(1 - E2 * math.sin(lat) ** 2)
    return ((n + h) * math.cos(lat) * math.cos(lon), (n + h) * math.cos(lat) * math.sin(lon),
            (n * (1 - E2) + h) * math.sin(lat))


def enu_to_ecef(e, n, u=0.0):
    # local tangent plane at the centre: good to centimetres over a kilometre, and only the generator's shape matters
    lat, lon = math.radians(LAT0), math.radians(LON0)
    east = (-math.sin(lon), math.cos(lon), 0.0)
    north = (-math.sin(lat) * math.cos(lon), -math.sin(lat) * math.sin(lon), math.cos(lat))
    up = (math.cos(lat) * math.cos(lon), math.cos(lat) * math.sin(lon), math.sin(lat))
    c = ecef(LAT0, LON0)
    return tuple(c[i] + e * east[i] + n * north[i] + u * up[i] for i in range(3)), up


def gltf(p):  # ECEF -> glTF y-up
    return (p[0], p[2], -p[1])


def ways():
    out = []
    k = 0
    offsets = [(-2 + i) * SPACING for i in range(5)]
    for i, y in enumerate(offsets):  # east-west
        primary = i == 2
        out.append(dict(osm_id=f"w{100 + i}", highway="primary" if primary else "residential", oneway="",
                        name=f"Calle {i + 1}", lanes=4 if primary else -1, half=7.0 if primary else 4.0,
                        pts=[(x, y) for x in [-LENGTH / 2] + offsets + [LENGTH / 2]]))
    for i, x in enumerate(offsets):  # north-south
        oneway = i == 1
        out.append(dict(osm_id=f"w{200 + i}", highway="residential", oneway="yes" if oneway else "",
                        name=f"Avenida {i + 1}", lanes=-1, half=4.0,
                        pts=[(x, y) for y in [-LENGTH / 2] + offsets + [LENGTH / 2]]))
    return out


def main():
    os.makedirs(os.path.join(OUT, "roads"), exist_ok=True)
    centre, up = enu_to_ecef(0, 0)
    origin = gltf(centre)
    up_g = gltf(up)
    pos, uv, nor, fid, idx = [], [], [], [], []
    road = ways()
    for f, w in enumerate(road):
        pts, half = w["pts"], w["half"]
        s = [0.0]
        for a, b in zip(pts, pts[1:]):
            s.append(s[-1] + math.dist(a, b))
        dx, dy = pts[-1][0] - pts[0][0], pts[-1][1] - pts[0][1]
        d = math.hypot(dx, dy)
        dx, dy = dx / d, dy / d
        lx, ly = -dy, dx  # left

        def vert(e, n, u, v):
            p, _ = enu_to_ecef(e, n)
            g = gltf(p)
            pos.append(tuple(g[i] - origin[i] for i in range(3)))
            uv.append((u, v))
            nor.append(up_g)
            fid.append(float(f))
            return len(pos) - 1

        rows = []
        for (e, n), si in zip(pts, s):
            rows.append([vert(e + lx * c * half, n + ly * c * half, c * half / TEX, si / TEX) for c in (-1, 0, 1)])
        for r0, r1 in zip(rows, rows[1:]):
            for c in range(2):
                idx += [r0[c], r0[c + 1], r1[c], r0[c + 1], r1[c + 1], r1[c]]
        # caps: a tip on the centreline half a width beyond each end
        e0, n0 = pts[0]
        tip0 = vert(e0 - dx * half, n0 - dy * half, 0.0, -half / TEX)
        idx += [rows[0][0], tip0, rows[0][1], rows[0][1], tip0, rows[0][2]]
        e1, n1 = pts[-1]
        tip1 = vert(e1 + dx * half, n1 + dy * half, 0.0, (s[-1] + half) / TEX)
        idx += [rows[-1][1], tip1, rows[-1][0], rows[-1][2], tip1, rows[-1][1]]

    bin_ = bytearray()
    views, accessors = [], []

    def add_view(data: bytes, target=None):
        while len(bin_) % 4:
            bin_.append(0)
        v = {"buffer": 0, "byteOffset": len(bin_), "byteLength": len(data)}
        if target:
            v["target"] = target
        bin_.extend(data)
        views.append(v)
        return len(views) - 1

    def add_accessor(values, ctype, comp, fmt, target=34962, minmax=False):
        flat = [c for v in values for c in (v if isinstance(v, tuple) else (v,))]
        view = add_view(struct.pack("<%d%s" % (len(flat), fmt), *flat), target)
        a = {"bufferView": view, "componentType": ctype, "count": len(values), "type": comp}
        if minmax:
            n = len(values[0])
            a["min"] = [min(v[i] for v in values) for i in range(n)]
            a["max"] = [max(v[i] for v in values) for i in range(n)]
        accessors.append(a)
        return len(accessors) - 1

    a_pos = add_accessor(pos, 5126, "VEC3", "f", minmax=True)
    a_nor = add_accessor(nor, 5126, "VEC3", "f")
    a_uv = add_accessor(uv, 5126, "VEC2", "f")
    a_fid = add_accessor(fid, 5126, "SCALAR", "f")
    a_idx = add_accessor(idx, 5125, "SCALAR", "I", target=34963)

    def strings(vals):
        data = b"".join(v.encode() for v in vals)
        offs = [0]
        for v in vals:
            offs.append(offs[-1] + len(v.encode()))
        return {"values": add_view(data), "stringOffsets": add_view(struct.pack("<%dI" % len(offs), *offs)),
                "stringOffsetType": "UINT32"}

    props = {name: strings([w[name] for w in road]) for name in ("osm_id", "highway", "oneway", "name")}
    props["lanes"] = {"values": add_view(struct.pack("<%db" % len(road), *[w["lanes"] for w in road]))}
    doc = {
        "asset": {"version": "2.0", "generator": "traffic/tests/make_fixture.py"},
        "extensionsUsed": ["EXT_mesh_features", "EXT_structural_metadata"],
        "extensions": {"EXT_structural_metadata": {
            "schema": {"id": "roads", "classes": {"road": {"properties": {
                "osm_id": {"type": "STRING"}, "highway": {"type": "STRING"}, "oneway": {"type": "STRING"},
                "name": {"type": "STRING"},
                "lanes": {"type": "SCALAR", "componentType": "INT8", "noData": -1}}}}},
            "propertyTables": [{"class": "road", "count": len(road), "properties": props}]}},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "translation": list(origin)}],
        "materials": [{"name": "road", "pbrMetallicRoughness": {"baseColorFactor": [0.2, 0.2, 0.2, 1]}}],
        "meshes": [{"primitives": [{
            "attributes": {"POSITION": a_pos, "NORMAL": a_nor, "TEXCOORD_0": a_uv, "_FEATURE_ID_0": a_fid},
            "indices": a_idx, "material": 0,
            "extensions": {"EXT_mesh_features": {"featureIds": [
                {"featureCount": len(road), "attribute": 0, "propertyTable": 0}]}}}]}],
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(bin_)}],
    }
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    while len(bin_) % 4:
        bin_.append(0)
    glb = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bin_))
    glb += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(bin_), 0x004E4942) + bytes(bin_)
    with open(os.path.join(OUT, "roads", "roads.glb"), "wb") as f:
        f.write(glb)

    m = (LENGTH / 2 + 50) / 111320.0
    region = [math.radians(LON0 - m / math.cos(math.radians(LAT0))), math.radians(LAT0 - m),
              math.radians(LON0 + m / math.cos(math.radians(LAT0))), math.radians(LAT0 + m), -10.0, 30.0]
    layer = {"asset": {"version": "1.1", "extras": {"layer": "roads"}}, "geometricError": 50,
             "root": {"boundingVolume": {"region": region}, "geometricError": 0, "refine": "ADD",
                      "content": {"uri": "roads.glb"}}}
    area = {"asset": {"version": "1.1"}, "geometricError": 500,
            "root": {"boundingVolume": {"region": region}, "geometricError": 100, "refine": "ADD",
                     "children": [{"boundingVolume": {"region": region}, "geometricError": 50,
                                   "content": {"uri": "roads/tileset.json"}}]}}
    for path, value in ((os.path.join(OUT, "roads", "tileset.json"), layer), (os.path.join(OUT, "tileset.json"), area)):
        with open(path, "w", newline="\n") as f:
            json.dump(value, f, indent=1)
            f.write("\n")
    print(f"{OUT}: {len(road)} ways, {len(pos)} vertices, {len(glb)} bytes")


if __name__ == "__main__":
    main()
