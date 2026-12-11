# Sports car

![Sports car](preview.png)

From the "Generic passenger car pack" by Comrade1280 (CC BY 4.0, see `LICENSE`).

| | |
|---|---|
| File | `sport.glb` (3.9 MB, glTF 2.0 binary, embedded textures) |
| Size | 3.912 m long, 1.768 m wide, 1.04 m high |
| Wheelbase / track | 2.452 m / 1.388 m |
| Triangles | 6268 |
| Frame | metres, +Y up, +Z forward (glTF), +X to the car's left; origin on the ground (y = 0) under the centre of the body |

## Bones and moving parts

No skeleton, no skins, no animations, no morph targets. The moving parts are separate nodes:

| Node | Pivot (m, car frame) | Diameter (m) | Width (m) |
|---|---|---|---|
| `wheel_front_left` | [0.694, 0.3, 1.103] | 0.599 | 0.272 |
| `wheel_front_right` | [-0.694, 0.3, 1.103] | 0.599 | 0.272 |
| `wheel_rear_left` | [0.677, 0.319, -1.349] | 0.633 | 0.287 |
| `wheel_rear_right` | [-0.677, 0.319, -1.349] | 0.633 | 0.287 |

Each wheel node's origin is the wheel centre on its axle: a wheel spins about the car's X axis through it, and a
front wheel steers about the car's Y axis through it. The wheel nodes are children of the root, not of the body, so
the body can be moved (suspension, roll) without moving them.

## Nodes

```
sport
  body
    body_body  (mesh Sport_body_Body_0)
    body_glass  (mesh Sport_body_Glass_0)
    body_optics  (mesh Sport_body_Optics_0)
  wheel_front_left
    wheel_front_left_wheel  (mesh Wheel_H_Wheel_0)
  wheel_front_right
    wheel_front_right_wheel  (mesh Wheel_H002_Wheel_0)
  wheel_rear_left
    wheel_rear_left_wheel  (mesh Wheel_H001_Wheel_0)
  wheel_rear_right
    wheel_rear_right_wheel  (mesh Wheel_H003_Wheel_0)
```

## Materials

| Material | |
|---|---|
| `Body` | base colour texture, metallic-roughness texture |
| `Glass` | alpha blended, colour [0, 0, 0, 0.38] |
| `Optics` | base colour texture |
| `Wheel` | base colour texture, metallic-roughness texture |

Textures: PNG 834 KB, PNG 16 KB, JPEG 800 KB, PNG 1931 KB, PNG 74 KB (PNG and JPEG, embedded).

## Notes

Front and rear wheels differ (rear: wider and taller).
