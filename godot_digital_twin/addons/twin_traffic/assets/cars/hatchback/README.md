# Hatchback

![Hatchback](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `hatchback.glb` (3.7 MB, glTF 2.0 binary, embedded textures) |
| Size | 3.956 m long, 1.741 m wide, 1.352 m high |
| Wheelbase / track | 2.404 m / 1.383 m |
| Triangles | 6808 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.693, 0.3, 1.163] | 0.6 | 0.21 |
| `wheel_front_right` | [-0.69, 0.3, 1.163] | 0.6 | 0.21 |
| `wheel_rear_left` | [0.693, 0.3, -1.241] | 0.6 | 0.21 |
| `wheel_rear_right` | [-0.69, 0.3, -1.241] | 0.6 | 0.21 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
hatchback
  body
    body_body  (mesh Hatchback_Body_Body_0)
    body_glass  (mesh Hatchback_Body_Glass_0)
    body_optics  (mesh Hatchback_Body_Optics_0)
  wheel_front_left
    wheel_front_left_wheek  (mesh Wheel_B_Wheek_0)
  wheel_front_right
    wheel_front_right_wheek  (mesh Wheel_B002_Wheek_0)
  wheel_rear_left
    wheel_rear_left_wheek  (mesh Wheel_B001_Wheek_0)
  wheel_rear_right
    wheel_rear_right_wheek  (mesh Wheel_B003_Wheek_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.84] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 1090 KB, PNG 18 KB, JPEG 800 KB, PNG 1544 KB, PNG 67 KB (PNG and JPEG, embedded).
