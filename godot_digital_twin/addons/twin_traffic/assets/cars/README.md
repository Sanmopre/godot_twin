# Traffic cars

The car models `TrafficSimulation` draws (its `cars_dir` and `car_models` properties). One folder per car:
`<name>.glb` (glTF 2.0 binary, textures embedded), `README.md` (size, frame, wheel nodes), `preview.png`, `LICENSE`.

All of them: metres, +Y up, +Z forward, +X to the car's left, origin on the ground under the centre of the body. The
simulation reads each model's bounding box for its SUMO vehicle length and width.

| Car | | Size |
|---|---|---|
| [`compact`](compact/README.md) | Compact | 3.257 m long, 1.607 m wide, 1.315 m high |
| [`coupe`](coupe/README.md) | Coupe | 4.239 m long, 1.884 m wide, 1.278 m high |
| [`hatchback`](hatchback/README.md) | Hatchback | 3.956 m long, 1.741 m wide, 1.352 m high |
| [`minivan`](minivan/README.md) | Minivan | 4.609 m long, 1.868 m wide, 1.763 m high |
| [`offroad`](offroad/README.md) | Off-road 4x4 | 3.939 m long, 1.96 m wide, 1.57 m high |
| [`pickup`](pickup/README.md) | Pickup truck | 5.18 m long, 2.068 m wide, 1.698 m high |
| [`sedan`](sedan/README.md) | Sedan | 4.359 m long, 1.942 m wide, 1.342 m high |
| [`sport`](sport/README.md) | Sports car | 3.912 m long, 1.768 m wide, 1.04 m high |
| [`suv`](suv/README.md) | SUV | 4.611 m long, 2.068 m wide, 1.733 m high |
| [`wagon`](wagon/README.md) | Station wagon | 4.383 m long, 1.95 m wide, 1.38 m high |

**Licence:** "Generic passenger car pack" (https://skfb.ly/6sUFy) by Comrade1280, CC BY 4.0
(http://creativecommons.org/licenses/by/4.0/). See `LICENSE`; credit the author.
