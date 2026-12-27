// Short connection toast: rotate a bundled 3D mesh when available,
// otherwise use a headphone glyph. Never substitute a headband mesh.
import SwiftUI
import AppKit
import SceneKit
import Combine

private final class HeadphoneToastPresentation: ObservableObject {
    @Published private(set) var model: SCNNode?
    @Published private(set) var animationKind: HeadphoneKind
    @Published var battery: Int?
    private(set) var hardwareIdentity: HeadphoneHardwareIdentity?

    init(device: HeadphoneDevice) {
        let hardware = HeadphoneKind.hardwareIdentity(model: device.modelUID)
        hardwareIdentity = hardware
        // A custom name containing AirPods is enough for a generic earbud
        // preview, but never enough to assert that it is an AirPods Max.
        let kind = hardware?.kind ?? (device.kind.isAirPods ? .airPods : .headphones)
        animationKind = kind
        HeadphoneDiagnostics.log("PRESENTATION alias=\(HeadphoneDiagnostics.safe(device.name)) coreAudioModel=\(HeadphoneDiagnostics.safe(device.modelUID)) detected=\(device.kind) hardware=\(hardware?.name ?? "unknown") animationKind=\(kind)")
        model = kind.isAirPods ? HeadphoneModelLoader.load(kind: kind) : nil
    }

    func apply(_ info: HeadphoneBluetoothInfo) {
        if let value = info.battery { battery = value }
        let vendor = info.vendorID.map { String(format: "0x%04X", $0) } ?? "unknown"
        let product = info.productID.map { String(format: "0x%04X", $0) } ?? "unknown"
        HeadphoneDiagnostics.log("HARDWARE vendor=\(vendor) product=\(product) model=\(info.hardware?.name ?? "unknown") battery=\(info.battery.map(String.init) ?? "unknown")")
        guard let hardware = info.hardware else { return }
        // A product ID read from the actual Bluetooth device outranks both
        // a CoreAudio driver name and the user's chosen display name.
        hardwareIdentity = hardware
        guard animationKind != hardware.kind else { return }
        let replacement = HeadphoneModelLoader.load(kind: hardware.kind)
        // Generic AirPods and Pro may resolve to the same bundled USDZ. Keep
        // its current animation alive if the hardware lookup changes only the kind.
        if model?.name != replacement?.name {
            model = replacement
        }
        animationKind = hardware.kind
        HeadphoneDiagnostics.log("HARDWARE selected animationKind=\(hardware.kind) model=\(hardware.name)")
    }

    var glyph: String {
        animationKind == .airPodsMax ? "airpodsmax" : animationKind.isAirPods ? "airpodspro" : "headphones"
    }
}

struct HeadphoneConnectionView: View {
    let connection: HeadphoneConnection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var presentation: HeadphoneToastPresentation
    private var battery: Int? { presentation.battery }
    private var model: SCNNode? { presentation.model }

    init(connection: HeadphoneConnection) {
        self.connection = connection
        _presentation = StateObject(wrappedValue: HeadphoneToastPresentation(device: connection.device))
    }

    var body: some View {
        GeometryReader { geometry in
            let gap = PhysicalNotchSpacer.reservedWidth(on: ScreenMonitor.getNowScreen())
            let center = gap > 0 ? gap : 8
            let side = max(0, (geometry.size.width - center) / 2)
            let height = min(geometry.size.height, IslandTypeManager.NotchHeight)
            HStack(spacing: 0) {
                Group {
                    if let model {
                        AirPodsSpinView(importedModel: model,
                                       animated: !reduceMotion && InteractionPreferences.animationSeconds > 0)
                            .id(model.name)
                            .frame(width: min(side, 54), height: max(0, height))
                    } else {
                        Image(systemName: presentation.glyph)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: side, height: height)
                .accessibilityHidden(true)

                PhysicalNotchSpacer(width: center)

                HStack(spacing: 0) {
                    Text(battery.map { "\($0)%" } ?? "—")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    CustomBatteryView(level: .constant(CGFloat(battery ?? 0) / 100),
                                      isCharge: .constant(false), scale: 0.82)
                }
                .frame(width: side, height: height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            HeadphoneDiagnostics.log("VISIBLE id=\(connection.id) kind=\(presentation.animationKind) display=\(model == nil ? "SF Symbol " + presentation.glyph : "SceneKit USDZ") reduceMotion=\(reduceMotion)")
        }
        .task(id: connection.id) {
            presentation.battery = nil
            // One asynchronous Bluetooth report supplies both identity and
            // battery. The animation can start before the report is ready.
            let device = connection.device
            guard device.isBluetooth || device.kind.isAirPods else { return }
            for attempt in 0..<2 {
                let info = await Task.detached(priority: .utility) {
                    HeadphoneBatteryReader.readInfo(for: device)
                }.value
                guard !Task.isCancelled else { return }
                if let info {
                    presentation.apply(info)
                    if presentation.hardwareIdentity != nil && presentation.battery != nil { return }
                } else {
                    HeadphoneDiagnostics.log("HARDWARE report unavailable attempt=\(attempt + 1)")
                }
                if attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(connection.device.name) 已連線，電量 \(battery.map { "\($0)%" } ?? "未知")")
        .allowsHitTesting(false)
    }

}

// The scene exists only while the toast is visible and spins continuously
// at a constant speed. Models remain independent resources.
private struct AirPodsSpinView: NSViewRepresentable {
    let importedModel: SCNNode
    let animated: Bool

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .black
        view.preferredFramesPerSecond = 30
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = false
        view.rendersContinuously = false

        let scene = SCNScene()
        scene.background.contents = NSColor.black
        // Keep the original pair intact and orbit around its normalized
        // common center. The pitch is on the child, so the spin axis stays
        // vertical instead of wobbling as the pair turns.
        let spinPivot = HeadphoneModelLoader.sharedSpinPivot(from: importedModel)
        scene.rootNode.addChildNode(spinPivot)

        let camera = SCNNode()
        let lens = SCNCamera()
        lens.usesOrthographicProjection = true
        // The physical-notch toast is only about 30pt tall. Fill more of
        // that space with the detailed mesh instead of shrinking it to a glyph.
        lens.orthographicScale = importedModel.name == "airpods-max.usdz" ? 1.37 : 1.087
        camera.camera = lens
        camera.position = SCNVector3(0, 0, 6)
        scene.rootNode.addChildNode(camera)

        addLight(to: scene, type: .ambient, intensity: 420, position: SCNVector3Zero)
        addLight(to: scene, type: .omni, intensity: 950, position: SCNVector3(3, 4, 5))
        addLight(to: scene, type: .omni, intensity: 450, position: SCNVector3(-3, 1, -3))

        view.scene = scene
        view.pointOfView = camera
        view.isPlaying = animated
        let turnDuration: TimeInterval = 3.4
        HeadphoneDiagnostics.log("RENDER SceneKit animated=\(animated) spinPivots=1 independent=false timing=linear continuous=true turnDuration=\(turnDuration) \(HeadphoneModelLoader.geometrySummary(scene.rootNode))")
        if animated {
            let turn = SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: turnDuration)
            turn.timingMode = .linear
            spinPivot.runAction(SCNAction.repeatForever(turn))
        }
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        if view.isPlaying != animated { view.isPlaying = animated }
    }

    static func dismantleNSView(_ view: SCNView, coordinator: ()) {
        view.isPlaying = false
        view.scene?.rootNode.enumerateChildNodes { node, _ in node.removeAllActions() }
        view.scene = nil
    }

    private func addLight(to scene: SCNScene, type: SCNLight.LightType,
                          intensity: CGFloat, position: SCNVector3) {
        let node = SCNNode()
        let light = SCNLight()
        light.type = type
        light.intensity = intensity
        node.light = light
        node.position = position
        scene.rootNode.addChildNode(node)
    }

}
