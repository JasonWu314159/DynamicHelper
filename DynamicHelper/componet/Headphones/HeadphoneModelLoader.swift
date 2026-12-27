// Loads optional, locally bundled earbud meshes and normalizes their scale
// and pivot. Models are separate resources, not part of the connection logic.
import Foundation
import SceneKit
import OSLog

enum HeadphoneModelLoader {
    private static let logger = Logger(subsystem: "DynamicHelper", category: "HeadphoneModel")
    static func resourceName(for kind: HeadphoneKind) -> String? {
        switch kind {
        case .airPods: return "airpods"
        case .airPodsPro: return "airpods-pro"
        case .airPodsMax: return "airpods-max"
        case .headphones: return nil
        }
    }

    static func load(kind: HeadphoneKind, bundle: Bundle = .main) -> SCNNode? {
        guard let name = resourceName(for: kind) else { return nil }
        // Xcode's synchronized groups may copy files directly into the
        // resource root or preserve their folder, depending on file type.
        // Generic AirPods identification can also mean AirPods Pro with a
        // custom device name. Prefer a matching mesh when one is available.
        let candidates = kind == .airPods ? [name, "airpods-pro"] : [name]
        HeadphoneDiagnostics.log("LOOKUP kind=\(kind) candidates=\(candidates) bundledUSDZ=\(((bundle.urls(forResourcesWithExtension: "usdz", subdirectory: nil) ?? []) + (bundle.urls(forResourcesWithExtension: "usdz", subdirectory: "HeadphoneModels") ?? [])).map(\.lastPathComponent))")
        for candidate in candidates {
            guard let url = bundle.url(forResource: candidate, withExtension: "usdz", subdirectory: "HeadphoneModels")
                ?? bundle.url(forResource: candidate, withExtension: "usdz") else {
                HeadphoneDiagnostics.log("RESOURCE missing \(candidate).usdz")
                continue
            }
            HeadphoneDiagnostics.log("RESOURCE found \(url.lastPathComponent) bytes=\((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)")
            if let model = load(url: url) {
                model.name = url.lastPathComponent
                logger.info("Loaded bundled model: \(url.lastPathComponent, privacy: .public)")
                HeadphoneDiagnostics.log("RESOURCE selected \(url.lastPathComponent)")
                return model
            }
        }
        logger.error("No usable USDZ for \(name, privacy: .public)")
        HeadphoneDiagnostics.log("RESOURCE no usable asset for \(name)")
        return nil
    }

    static func load(url: URL) -> SCNNode? {
        do {
            let scene = try SCNScene(url: url, options: nil)
            if let model = normalizedModel(from: scene.rootNode) {
                HeadphoneDiagnostics.log("LOAD OK \(url.lastPathComponent) \(geometrySummary(model))")
                return model
            }
            logger.error("No usable geometry in \(url.lastPathComponent, privacy: .public)")
            HeadphoneDiagnostics.log("LOAD FAIL \(url.lastPathComponent) no usable geometry")
        } catch {
            logger.error("USDZ load failed: \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            HeadphoneDiagnostics.log("LOAD FAIL \(url.lastPathComponent) error=\(HeadphoneDiagnostics.safe(error.localizedDescription))")
        }
        return nil
    }

    static func geometrySummary(_ root: SCNNode) -> String {
        var meshes = 0
        var earbuds = Set<String>()
        root.enumerateChildNodes { node, _ in
            if node.geometry != nil { meshes += 1 }
            if let name = node.name, name.hasPrefix("earbuds_") { earbuds.insert(name) }
        }
        return "meshes=\(meshes) earbudNodes=\(earbuds.sorted()) bounds=\(root.boundingBox)"
    }

    // Keep the model's original geometry and materials but discard bundled
    // cameras, lights and animation tracks: the toast owns those.
    static func normalizedModel(from source: SCNNode) -> SCNNode? {
        let content = SCNNode()
        content.addChildNode(source.clone())
        var hasGeometry = false
        content.enumerateChildNodes { node, _ in
            node.camera = nil
            node.light = nil
            node.removeAllActions()
            node.removeAllAnimations()
            if node.geometry != nil && !node.isHidden { hasGeometry = true }
        }
        guard hasGeometry else { return nil }

        let bounds = content.boundingBox
        let min = bounds.min
        let max = bounds.max
        let size = [max.x - min.x, max.y - min.y, max.z - min.z]
        guard size.allSatisfy({ $0.isFinite && $0 >= 0 }),
              let longest = size.max(), longest > 0.000_001 else { return nil }

        // Fit the existing orthographic camera, rotate around the object's
        // center rather than the arbitrary origin of the downloaded mesh.
        let scale = 2.05 / longest
        content.position = SCNVector3(
            -(min.x + max.x) / 2,
            -(min.y + max.y) / 2,
            -(min.z + max.z) / 2
        )
        let scaled = SCNNode()
        scaled.scale = SCNVector3(scale, scale, scale)
        scaled.addChildNode(content)
        let pivot = SCNNode()
        pivot.addChildNode(scaled)
        return pivot
    }

    /// The normalized model has its origin at the common center of the pair.
    /// Rotate the parent while preserving both earbud assemblies and their
    /// authored relative geometry. Clone so a rebuilt view cannot steal the
    /// original model from a previous SceneKit scene.
    static func sharedSpinPivot(from normalized: SCNNode) -> SCNNode {
        let content = normalized.clone()
        // The bundled Pro mesh's stems already lean forward in its authored
        // pose. Counter that lean by about 20° while keeping the natural
        // mirrored outward angle of the two earbuds.
        content.eulerAngles.x = normalized.name == "airpods-max.usdz" ? -0.12 : 0.35
        let pivot = SCNNode()
        pivot.name = "shared-earbud-spin"
        pivot.eulerAngles.y = -0.35
        pivot.addChildNode(content)
        return pivot
    }
}
