# SUV

![SUV](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `suv.glb` (3.0 MB, glTF 2.0 binary, embedded textures) |
| Size | 4.611 m long, 2.068 m wide, 1.733 m high |
| Wheelbase / track | 2.73 m / 1.448 m |
| Triangles | 7951 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.724, 0.376, 1.432] | 0.752 | 0.317 |
| `wheel_front_right` | [-0.724, 0.376, 1.432] | 0.752 | 0.317 |
| `wheel_rear_left` | [0.724, 0.376, -1.298] | 0.752 | 0.317 |
| `wheel_rear_right` | [-0.724, 0.376, -1.298] | 0.752 | 0.317 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
suv
  body
    body_body  (mesh SUV_Body_Body_0)
    body_glass  (mesh SUV_Body_Glass_0)
    body_optics  (mesh SUV_Body_Optics_0)
  wheel_front_left
    wheel_front_left_wheel  (mesh Wheel_E_Wheel_0)
    wheel_front_left_body  (mesh Wheel_E_Body_0)
  wheel_front_right
    wheel_front_right_wheel  (mesh Wheel_E002_Wheel_0)
    wheel_front_right_body  (mesh Wheel_E002_Body_0)
  wheel_rear_left
    wheel_rear_left_wheel  (mesh Wheel_E001_Wheel_0)
    wheel_rear_left_body  (mesh Wheel_E001_Body_0)
  wheel_rear_right
    wheel_rear_right_wheel  (mesh Wheel_E003_Wheel_0)
    wheel_rear_right_body  (mesh Wheel_E003_Body_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.71] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 388 KB, PNG 15 KB, JPEG 800 KB, PNG 1452 KB, PNG 73 KB (PNG and JPEG, embedded).

## Notes

Each wheel has a second mesh (`*_body`: the hub cap, Body material) besides the tyre and rim.
