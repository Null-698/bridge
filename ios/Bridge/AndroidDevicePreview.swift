import SceneKit
import SwiftUI
import UIKit

struct AndroidDevicePreview: View {
    @State private var yaw = Double.pi * 0.83
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        HandsetScene(yaw: yaw + Double(drag) * 0.025)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .updating($drag) { value, drag, _ in
                        drag = horizontalDistance(value.translation)
                    }
                    .onEnded { value in
                        rotate(by: Double(horizontalDistance(value.translation)) * 0.025)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("3D Android phone")
            .accessibilityHint("Swipe up or down to rotate")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: rotate(by: .pi / 4)
                case .decrement: rotate(by: -.pi / 4)
                @unknown default: break
                }
            }
    }

    private func horizontalDistance(_ translation: CGSize) -> CGFloat {
        abs(translation.width) > abs(translation.height) ? translation.width : 0
    }

    private func rotate(by amount: Double) {
        yaw = (yaw + amount).truncatingRemainder(dividingBy: 2 * .pi)
    }
}

private struct HandsetScene: UIViewRepresentable {
    let yaw: Double

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        let scene = SCNScene()
        view.backgroundColor = .clear
        scene.background.contents = UIColor.clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.antialiasingMode = .multisampling4X
        view.scene = scene

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 1.60
        camera.position = SCNVector3(0, 0, 6)
        scene.rootNode.addChildNode(camera)
        view.pointOfView = camera

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 650
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 950
        key.eulerAngles = SCNVector3(-0.5, -0.45, 0)
        scene.rootNode.addChildNode(key)

        let handset = makeHandset()
        handset.name = "handset"
        scene.rootNode.addChildNode(handset)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let handset = view.scene?.rootNode.childNode(withName: "handset", recursively: false)
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        handset?.eulerAngles = SCNVector3(0.12, Float(yaw), -0.13)
        SCNTransaction.commit()
    }

    private func makeHandset() -> SCNNode {
        let handset = SCNNode()
        let metal = UIColor(red: 0.36, green: 0.40, blue: 0.44, alpha: 1)
        let back = UIColor(red: 0.47, green: 0.52, blue: 0.57, alpha: 1)
        let glass = UIColor(red: 0.07, green: 0.085, blue: 0.10, alpha: 1)

        handset.addChildNode(panel(width: 1.31, height: 2.65, radius: 0.15, depth: 0.16, color: metal))
        let rear = panel(width: 1.27, height: 2.61, radius: 0.14, depth: 0.025, color: back)
        rear.position.z = -0.082
        handset.addChildNode(rear)

        let screen = panel(width: 1.22, height: 2.55, radius: 0.13, depth: 0.025, color: glass)
        screen.position.z = 0.082
        handset.addChildNode(screen)

        let cameraBump = panel(width: 0.39, height: 0.72, radius: 0.11, depth: 0.07, color: metal)
        cameraBump.position = SCNVector3(0.35, 0.80, -0.115)
        handset.addChildNode(cameraBump)
        for y: Float in [0.96, 0.65] {
            handset.addChildNode(lens(radius: 0.129, color: glass, position: SCNVector3(0.35, y, -0.159)))
            handset.addChildNode(lens(radius: 0.075, color: .darkGray, position: SCNVector3(0.35, y, -0.174)))
        }
        handset.addChildNode(lens(radius: 0.026, color: .black, position: SCNVector3(0, 1.15, 0.10)))

        let rocker = SCNBox(width: 0.045, height: 0.33, length: 0.064, chamferRadius: 0.012)
        rocker.firstMaterial = material(metal)
        let buttons = SCNNode(geometry: rocker)
        buttons.position = SCNVector3(0.66, 0.50, 0)
        handset.addChildNode(buttons)

        return handset
    }

    private func panel(width: CGFloat, height: CGFloat, radius: CGFloat, depth: CGFloat, color: UIColor) -> SCNNode {
        let rect = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        let shape = SCNShape(path: UIBezierPath(roundedRect: rect, cornerRadius: radius), extrusionDepth: depth)
        shape.chamferRadius = min(depth * 0.3, 0.03)
        shape.firstMaterial = material(color)
        return SCNNode(geometry: shape)
    }

    private func lens(radius: CGFloat, color: UIColor, position: SCNVector3) -> SCNNode {
        let cylinder = SCNCylinder(radius: radius, height: 0.025)
        cylinder.firstMaterial = material(color)
        let node = SCNNode(geometry: cylinder)
        node.eulerAngles.x = .pi / 2
        node.position = position
        return node
    }

    private func material(_ color: UIColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = color
        material.specular.contents = UIColor(white: 0.20, alpha: 1)
        return material
    }
}
