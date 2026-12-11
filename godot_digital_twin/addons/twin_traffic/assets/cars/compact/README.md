# Compact

![Compact](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `compact.glb` (3.5 MB, glTF 2.0 binary, embedded textures) |
| Size | 3.257 m long, 1.607 m wide, 1.315 m high |
| Wheelbase / track | 2.083 m / 1.092 m |
| Triangles | 7257 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.546, 0.243, 0.972] | 0.486 | 0.185 |
| `wheel_front_right` | [-0.546, 0.243, 0.972] | 0.486 | 0.185 |
| `wheel_rear_left` | [0.546, 0.243, -1.111] | 0.486 | 0.185 |
| `wheel_rear_right` | [-0.546, 0.243, -1.111] | 0.486 | 0.185 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
compact
  body
    body_body  (mesh Compact_Body_Body_0)
    body_glass  (mesh Compact_Body_Glass_0)
    body_optics  (mesh Compact_Body_Optics_0)
  wheel_front_left
    wheel_front_left_wheel  (mesh Wheel_C_Wheel_0)
  wheel_front_right
    wheel_front_right_wheel  (mesh Wheel_C003_Wheel_0)
  wheel_rear_left
    wheel_rear_left_wheel  (mesh Wheel_C001_Wheel_0)
  wheel_rear_right
    wheel_rear_right_wheel  (mesh Wheel_C002_Wheel_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.58] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 980 KB, PNG 16 KB, JPEG 800 KB, PNG 1406 KB, PNG 91 KB (PNG and JPEG, embedded).
