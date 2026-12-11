# Coupe

![Coupe](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `coupe.glb` (3.7 MB, glTF 2.0 binary, embedded textures) |
| Size | 4.239 m long, 1.884 m wide, 1.278 m high |
| Wheelbase / track | 2.412 m / 1.326 m |
| Triangles | 6022 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.663, 0.3, 1.19] | 0.601 | 0.279 |
| `wheel_front_right` | [-0.663, 0.3, 1.19] | 0.601 | 0.279 |
| `wheel_rear_left` | [0.663, 0.3, -1.222] | 0.601 | 0.279 |
| `wheel_rear_right` | [-0.663, 0.3, -1.222] | 0.601 | 0.279 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
coupe
  body
    body_body  (mesh Coupe_Body_Body_0)
    body_glass  (mesh Coupe_Body_Glass_0)
    body_optics  (mesh Coupe_Body_Optics_0)
  wheel_front_left
    wheel_front_left_wheel  (mesh Wheel_F_Wheel_0)
  wheel_front_right
    wheel_front_right_wheel  (mesh Wheel_F002_Wheel_0)
  wheel_rear_left
    wheel_rear_left_wheel  (mesh Wheel_F001_Wheel_0)
  wheel_rear_right
    wheel_rear_right_wheel  (mesh Wheel_F003_Wheel_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.78] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 1038 KB, PNG 11 KB, JPEG 800 KB, PNG 1550 KB, PNG 116 KB (PNG and JPEG, embedded).

## Notes

Modelled facing -Z in the pack: turned 180 degrees so it faces +Z like the others.
