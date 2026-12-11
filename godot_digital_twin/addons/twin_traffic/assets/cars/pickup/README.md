# Pickup truck

![Pickup truck](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `pickup.glb` (3.3 MB, glTF 2.0 binary, embedded textures) |
| Size | 5.18 m long, 2.068 m wide, 1.698 m high |
| Wheelbase / track | 3.194 m / 1.458 m |
| Triangles | 6918 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.729, 0.376, 1.716] | 0.752 | 0.317 |
| `wheel_front_right` | [-0.729, 0.376, 1.716] | 0.752 | 0.317 |
| `wheel_rear_left` | [0.729, 0.376, -1.478] | 0.752 | 0.317 |
| `wheel_rear_right` | [-0.729, 0.376, -1.478] | 0.752 | 0.317 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
pickup
  body
    body_body  (mesh Pickup_Body_Body_0)
    body_glass  (mesh Pickup_Body_Glass_0)
    body_optics  (mesh Pickup_Body_Optics_0)
  wheel_front_left
    wheel_front_left_wheel  (mesh Wheel_E_Wheel_0)
  wheel_front_right
    wheel_front_right_wheel  (mesh Wheel_E002_Wheel_0)
  wheel_rear_left
    wheel_rear_left_wheel  (mesh Wheel_E001_Wheel_0)
  wheel_rear_right
    wheel_rear_right_wheel  (mesh Wheel_E003_Wheel_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.85] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 746 KB, PNG 14 KB, JPEG 800 KB, PNG 1452 KB, PNG 73 KB (PNG and JPEG, embedded).
