# Earbud model assets
DynamicHelper uses local USDZ meshes for AirPods connection animation when available.
The project does not download third-party model assets at runtime. If a file is
missing or invalid, a matching headphone glyph is displayed instead of
substituting an unrelated procedural 3D model. Model load success/failure is logged in the
`HeadphoneModel` category instead of silently showing the old earbuds.

Place licensed, upright models in `DynamicHelper/HeadphoneModels/`:

| Filename | Model family |
|---|---|
| `airpods.usdz` | AirPods |
| `airpods-pro.usdz` | AirPods Pro |
| `airpods-max.usdz` | AirPods Max |

For earbuds, export the left and right earbuds together without the charging
case, floor, lights, or camera. Keep the original materials and textures
embedded in the USDZ. The loader automatically centers and scales the mesh.
## Bundled model: AirPods Pro

- Runtime asset: `DynamicHelper/HeadphoneModels/airpods-pro.usdz`
- Original download: `AssetsSource/HeadphoneModels/Apple_AirPods__Realistic_3D_Model.usdz`
- Title: Apple AirPods | Realistic 3D Model
- Author: [Taohid Animation](https://sketchfab.com/taohidanimation)
- Source: [Sketchfab model](https://sketchfab.com/3d-models/apple-airpods-realistic-3d-model-df042b48654d4deebe120f4527c2d2cc)
- License: [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)
- Changes: removed seven charging-case mesh nodes, retaining fourteen earbud
  mesh nodes (two earbuds), their original transforms, and materials. Applied
  MaterialBindingAPI and removed redundant constant occlusion values to pass
  USD validation. The original download is unmodified and outside the app target.

The Pro asset also serves as the temporary fallback for generic AirPods
identification until a separate `airpods.usdz` is added. The model family is
resolved from the CoreAudio hardware model UID first, and from the matching
connected Bluetooth device's Apple vendor/product ID when the asynchronous
battery report arrives. Product IDs take precedence over driver strings and
custom device names. Unverified AirPods aliases get a generic earbud preview;
confirmed AirPods Max use a dedicated Max asset if available or a Max glyph.
The product ID table is based on the system CoreTypes model tags and the
[Bluetooth PID list](https://theapplewiki.com/wiki/Bluetooth_PIDs).
Other headphones retain their glyph. Attribution ships with the app.
