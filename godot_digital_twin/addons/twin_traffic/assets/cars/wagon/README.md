# Station wagon

![Station wagon](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `wagon.glb` (2.9 MB, glTF 2.0 binary, embedded textures) |
| Size | 4.383 m long, 1.95 m wide, 1.38 m high |
| Wheelbase / track | 2.634 m / 1.4 m |
| Triangles | 6982 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.7, 0.304, 1.336] | 0.609 | 0.235 |
| `wheel_front_right` | [-0.7, 0.304, 1.336] | 0.609 | 0.235 |
| `wheel_rear_left` | [0.7, 0.304, -1.298] | 0.609 | 0.235 |
| `wheel_rear_right` | [-0.7, 0.304, -1.298] | 0.609 | 0.235 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
wagon
  body
    body_body  (mesh Wagon_Body_Body_0)
    body_glass  (mesh Wagon_Body_Glass_0)
    body_optics  (mesh Wagon_Body_Optics_0)
  wheel_front_left
    wheel_front_left_wheel  (mesh Wheel_A_Wheel_0)
  wheel_front_right
    wheel_front_right_wheel  (mesh Wheel_A002_Wheel_0)
  wheel_rear_left
    wheel_rear_left_wheel  (mesh Wheel_A001_Wheel_0)
  wheel_rear_right
    wheel_rear_right_wheel  (mesh Wheel_A003_Wheel_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.64] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 1217 KB, PNG 18 KB, JPEG 800 KB, PNG 558 KB, PNG 33 KB (PNG and JPEG, embedded).
