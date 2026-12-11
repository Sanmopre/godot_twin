# Off-road 4x4

![Off-road 4x4](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `offroad.glb` (2.9 MB, glTF 2.0 binary, embedded textures) |
| Size | 3.939 m long, 1.96 m wide, 1.57 m high |
| Wheelbase / track | 2.321 m / 1.47 m |
| Triangles | 6502 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.735, 0.358, 1.222] | 0.715 | 0.301 |
| `wheel_front_right` | [-0.735, 0.358, 1.222] | 0.715 | 0.301 |
| `wheel_rear_left` | [0.735, 0.358, -1.099] | 0.715 | 0.301 |
| `wheel_rear_right` | [-0.735, 0.358, -1.099] | 0.715 | 0.301 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
offroad
  body
    body_body  (mesh Offroad_Body_Body_0)
    body_glass  (mesh Offroad_Body_Glass_0)
    body_optics  (mesh Offroad_Body_Optics_0)
  wheel_front_left
    wheel_front_left_wheel  (mesh Wheel_G_Wheel_0)
  wheel_front_right
    wheel_front_right_wheel  (mesh Wheel_G001_Wheel_0)
  wheel_rear_left
    wheel_rear_left_wheel  (mesh Wheel_G001_Wheel_0)
  wheel_rear_right
    wheel_rear_right_wheel  (mesh Wheel_G002_Wheel_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.68] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 398 KB, PNG 19 KB, JPEG 800 KB, PNG 1390 KB, PNG 54 KB (PNG and JPEG, embedded).

## Notes

Two wheel nodes of the pack were both named `Wheel_G001`; they are `wheel_front_left` and `wheel_rear_right` here.
