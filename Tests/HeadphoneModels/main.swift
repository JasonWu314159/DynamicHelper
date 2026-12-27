// Test scale, center, and removal of imported cameras/lights on an original
// synthetic mesh. Does not require downloading any third-party model.
import Foundation
import SceneKit

precondition(HeadphoneModelLoader.resourceName(for: .headphones) == nil)
precondition(HeadphoneModelLoader.resourceName(for: .airPods) == "airpods")
precondition(HeadphoneModelLoader.resourceName(for: .airPodsPro) == "airpods-pro")
precondition(HeadphoneModelLoader.resourceName(for: .airPodsMax) == "airpods-max")
precondition(HeadphoneModelLoader.normalizedModel(from: SCNNode()) == nil)

let source = SCNNode()
let geometry = SCNNode(geometry: SCNBox(width: 10, height: 4, length: 2, chamferRadius: 0))
geometry.position = SCNVector3(100, -30, 4)
source.addChildNode(geometry)
let camera = SCNNode()
camera.camera = SCNCamera()
source.addChildNode(camera)
let light = SCNNode()
light.light = SCNLight()
source.addChildNode(light)

guard let model = HeadphoneModelLoader.normalizedModel(from: source) else {
    fatalError("Valid mesh failed to load")
}
let bounds = model.boundingBox
let longest = max(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y, bounds.max.z - bounds.min.z)
precondition(abs(longest - 2.05) < 0.001)
precondition(abs(bounds.max.x + bounds.min.x) < 0.001)
precondition(abs(bounds.max.y + bounds.min.y) < 0.001)
precondition(abs(bounds.max.z + bounds.min.z) < 0.001)
model.enumerateChildNodes { node, _ in
    precondition(node.camera == nil && node.light == nil)
}
precondition(camera.camera != nil && light.light != nil)
print("PASS mesh scale, centered rotation pivot, resource names, camera/light cleanup")

// Optionally verify the actual bundled asset, without depending on runtime UI.
if CommandLine.arguments.count > 1 {
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    guard let imported = HeadphoneModelLoader.load(url: url) else {
        fatalError("Bundled earbud model failed to load")
    }
    var geometryCount = 0
    var earbuds = Set<String>()
    imported.enumerateChildNodes { node, _ in
        if node.geometry != nil { geometryCount += 1 }
        if let name = node.name, name.hasPrefix("earbuds_") { earbuds.insert(name) }
    }
    precondition(geometryCount == 14 && earbuds.count == 2)
    let bounds = imported.boundingBox
    precondition(abs(max(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y, bounds.max.z - bounds.min.z) - 2.05) < 0.001)
    precondition(abs(bounds.max.x + bounds.min.x) < 0.001)
    precondition(abs(bounds.max.y + bounds.min.y) < 0.001)
    precondition(abs(bounds.max.z + bounds.min.z) < 0.001)
    print("PASS bundled USDZ: two earbuds, 14 meshes, centered rotation pivot")

    let pivot = HeadphoneModelLoader.sharedSpinPivot(from: imported)
    var assemblies: [SCNNode] = []
    var meshes = 0
    pivot.enumerateChildNodes { node, _ in
        if node.geometry != nil { meshes += 1 }
        if node.name?.hasPrefix("earbuds_") == true { assemblies.append(node) }
    }
    precondition(pivot.childNodes.count == 1 && meshes == 14 && assemblies.count == 2)
    let before = assemblies.map { $0.worldPosition }
    func distance(_ a: SCNVector3, _ b: SCNVector3) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y, dz = a.z - b.z
        return CGFloat((dx * dx + dy * dy + dz * dz).squareRoot())
    }
    pivot.eulerAngles.y += .pi / 2
    let after = assemblies.map { $0.worldPosition }
    precondition(distance(before[0], after[0]) > 0.1)
    precondition(distance(before[1], after[1]) > 0.1)
    precondition(abs(distance(before[0], before[1]) - distance(after[0], after[1])) < 0.001)
    precondition(imported.parent == nil)
    print("PASS shared spin pivot: both original earbuds orbit one axis, fixed separation")
}
