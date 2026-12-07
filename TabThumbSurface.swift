// Copyright (c) 2026 SHTM
// SPDX-License-Identifier: MIT

import MetalKit
import SwiftUI
import UIKit

struct TabThumbGlyph: Equatable {
    var title: String
    var symbol: String
    var center: CGFloat
}

@MainActor
final class TabThumbRenderer {
    static let shared = LiquidGlassRenderer.shared.flatMap { TabThumbRenderer(glass: $0) }

    let glass: LiquidGlassRenderer
    let pipeline: MTLRenderPipelineState
    let edrPipeline: MTLRenderPipelineState?
    let lensPipeline: MTLRenderPipelineState
    let restHorizontalPipeline: MTLRenderPipelineState
    let platterPipeline: MTLRenderPipelineState
    let textures: MTKTextureLoader

    private init?(glass: LiquidGlassRenderer) {
        guard let url = Bundle.module.url(forResource: "TabThumb", withExtension: "msl"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        do {
            let library = try glass.device.makeLibrary(source: source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Tab Thumb"
            descriptor.vertexFunction = library.makeFunction(name: "tabThumbVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "tabThumbFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try glass.device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.label = "Tab Thumb Refraction"
            descriptor.fragmentFunction = library.makeFunction(name: "tabThumbRefraction")
            descriptor.colorAttachments[0].pixelFormat = .rgba16Float
            lensPipeline = try glass.device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.label = "Tab Thumb Horizontal Blur"
            descriptor.fragmentFunction = library.makeFunction(name: "tabThumbRestHorizontal")
            restHorizontalPipeline = try glass.device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.label = "Tab Bar Platter"
            descriptor.fragmentFunction = library.makeFunction(name: "tabPlatter")
            platterPipeline = try glass.device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.label = "Extended Range Tab Thumb"
            descriptor.fragmentFunction = library.makeFunction(name: "tabThumbEDRFragment")
            edrPipeline = try? glass.device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            return nil
        }
        self.glass = glass
        textures = MTKTextureLoader(device: glass.device)
    }
}

@MainActor
struct TabThumbSurface: UIViewRepresentable {
    static let padding: CGFloat = 48
    // Display headroom reported with the native light Tab Bar on 24A446.
    private static let edrHeadroom: Float = 1.2

    let renderer: TabThumbRenderer
    var barSize: CGSize
    var backdrop: BackdropInput?
    var sourceSize: CGSize
    var barOrigin: CGPoint
    var glyphs: [TabThumbGlyph]
    var spacing: CGFloat
    var target: TabThumbMotion.Target?
    var contact: CGPoint?
    var selectedIndex: Int?
    var dark: Bool
    var reduceMotion: Bool

    var shellRect: CGRect {
        CGRect(origin: CGPoint(x: Self.padding, y: Self.padding), size: barSize)
    }

    var sourceOrigin: CGPoint {
        CGPoint(x: barOrigin.x - Self.padding, y: barOrigin.y - Self.padding)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Container: UIView {
        let metal: GlassMetalPlane.Surface
        let liveShell = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        var prefersEDR = false {
            didSet {
                if prefersEDR != oldValue { updateDisplayMode() }
            }
        }

        init(device: MTLDevice) {
            metal = GlassMetalPlane.Surface(frame: .zero, device: device)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            liveShell.layer.cornerCurve = .continuous
            liveShell.layer.masksToBounds = true
            liveShell.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
            addSubview(liveShell)
            addSubview(metal)
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateDisplayMode()
        }

        private func updateDisplayMode() {
            guard #available(iOS 16.0, *), let layer = metal.layer as? CAMetalLayer else { return }
            let screen = window?.windowScene?.screen
            let extendedSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            let extended = prefersEDR && (screen?.potentialEDRHeadroom ?? 1) > 1 && extendedSpace != nil
            let format: MTLPixelFormat = extended ? .rgba16Float : .bgra8Unorm
            guard metal.colorPixelFormat != format else { return }
            layer.colorspace = extended ? extendedSpace : CGColorSpace(name: CGColorSpace.sRGB)
            if #available(iOS 26.0, *) {
                layer.preferredDynamicRange = extended ? .constrainedHigh : .standard
                layer.contentsHeadroom = extended ? CGFloat(TabThumbSurface.edrHeadroom) : 0
            }
            layer.wantsExtendedDynamicRangeContent = extended
            metal.colorPixelFormat = format
            metal.setNeedsDisplay()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            metal.frame = bounds
        }
    }

    func makeUIView(context: Context) -> Container {
        let container = Container(device: renderer.glass.device)
        let view = container.metal
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator
        context.coordinator.liveShell = container.liveShell
        return container
    }

    func updateUIView(_ view: Container, context: Context) {
        view.prefersEDR = !dark && backdrop != nil && renderer.edrPipeline != nil
        context.coordinator.update(self, view: view.metal)
    }

    struct Uniforms {
        var surface: SIMD4<Float>
        var backdrop: SIMD4<Float>
        var lens: SIMD4<Float>
        var material: SIMD4<Float>
        var glyphTransform: SIMD4<Float>
        var glyphLayout: SIMD4<Float>
    }

    struct PlatterUniforms {
        var bounds: SIMD4<Float>
        var backdrop: SIMD4<Float>
        var pixelsPerPoint: Float
        var dark: Float
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private var configuration: TabThumbSurface?
        private var source: MTLTexture?
        private var sourceRevision: UInt64?
        private var shell: MTLTexture?
        private var shellNeedsUpdate = true
        private var movingShell: MTLTexture?
        private var refracted: MTLTexture?
        private var restHorizontal: MTLTexture?
        private var glyphs: MTLTexture?
        private var firstGlyphCenter: CGFloat = 0
        private var motion = TabThumbMotion()
        private var platterMotion = TabPlatterMotion()
        weak var liveShell: UIVisualEffectView?

        func update(_ next: TabThumbSurface, view: MTKView) {
            let previous = configuration
            if previous?.backdrop != next.backdrop {
                previous?.backdrop?.live?.detach(view)
                next.backdrop?.live?.attach(view)
                source = next.backdrop?.texture(for: next.renderer.glass)
                sourceRevision = next.backdrop?.live?.revision
                shell = nil
            }
            if previous?.barSize != next.barSize || previous?.dark != next.dark ||
                previous?.sourceSize != next.sourceSize || previous?.barOrigin != next.barOrigin {
                shell = nil
            }
            if previous?.dark != next.dark { movingShell = nil }
            if previous?.barSize != next.barSize || previous?.spacing != next.spacing ||
                previous?.glyphs != next.glyphs {
                glyphs = nil
                firstGlyphCenter = (next.glyphs.map(\.center).min() ?? 0) + TabThumbSurface.padding
            }
            configuration = next
            liveShell?.isHidden = source != nil

            let now = CACurrentMediaTime()
            let changedTab = previous.map { $0.selectedIndex != next.selectedIndex && $0.barSize == next.barSize } ?? false
            platterMotion.update(contact: next.contact, selectedNewTab: changedTab, at: now, reduceMotion: next.reduceMotion)
            if let target = next.target {
                if previous?.reduceMotion != next.reduceMotion {
                    motion.reset(target, at: now)
                } else {
                    motion.update(target, at: now, reduceMotion: next.reduceMotion)
                }
                motion.updateContact(next.contact != nil, at: now, reduceMotion: next.reduceMotion)
            } else {
                motion = TabThumbMotion()
            }

            let animating = motion.isAnimating(at: now) || platterMotion.isAnimating(at: now)
            view.isPaused = !animating
            view.enableSetNeedsDisplay = !animating
            if !animating { view.setNeedsDisplay() }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            shell = nil
            movingShell = nil
            refracted = nil
            restHorizontal = nil
            glyphs = nil
            view.setNeedsDisplay()
        }

        func draw(in view: MTKView) {
            guard let config = configuration, view.bounds.width > 0, view.bounds.height > 0,
                  let buffer = config.renderer.glass.queue.makeCommandBuffer(),
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            if let live = config.backdrop?.live, sourceRevision != live.revision {
                source = live.texture
                sourceRevision = live.revision
                shellNeedsUpdate = true
                liveShell?.isHidden = source != nil
            }
            let resolution = CGSize(width: drawable.texture.width, height: drawable.texture.height)
            let scale = CGFloat(drawable.texture.width) / view.bounds.width
            let now = CACurrentMediaTime()
            let platter = platterMotion.frame(at: now)
            let pivot = CGPoint(x: config.shellRect.midX, y: config.shellRect.midY)
            let shellRect = platter.transform(config.shellRect, around: pivot)
            if source == nil, let liveShell {
                liveShell.frame = shellRect
                liveShell.layer.cornerRadius = shellRect.height / 2
                liveShell.layer.borderWidth = 1 / scale
            }
            guard let shell = prepareShell(config, rect: shellRect, resolution: resolution,
                                           scale: scale, buffer: buffer),
                  let glyphs = prepareGlyphs(config, size: view.bounds.size, scale: scale) else { return }
            let bounds = config.shellRect.offsetBy(dx: -TabThumbSurface.padding, dy: 0)
            let frame = motion.frame(at: now, centerY: bounds.midY, reduceMotion: config.reduceMotion,
                                     barBounds: bounds)
            let lens = frame.map { platter.transform($0.rect.offsetBy(dx: TabThumbSurface.padding, dy: 0),
                                                     around: pivot) } ?? .zero
            let radius = min(lens.width / 2, lens.height / 2, (frame?.radius ?? 0) * platter.scale.height)
            let origin = config.sourceOrigin
            let inverseX = 1 / platter.scale.width
            let inverseY = 1 / platter.scale.height
            var uniforms = Uniforms(
                surface: SIMD4(Float(view.bounds.width), Float(view.bounds.height), Float(scale), source == nil ? 0 : 1),
                backdrop: SIMD4(Float(origin.x), Float(origin.y), Float(config.sourceSize.width), Float(config.sourceSize.height)),
                lens: SIMD4(Float(lens.midX), Float(lens.midY), Float(lens.width / 2), Float(lens.height / 2)),
                material: SIMD4(Float(frame?.lift ?? 0), config.dark ? 1 : 0, Float(radius), Float(platter.press)),
                glyphTransform: SIMD4(Float(inverseX), Float(inverseY),
                                      Float(pivot.x - (pivot.x + platter.offset.x) * inverseX),
                                      Float(pivot.y - (pivot.y + platter.offset.y) * inverseY)),
                glyphLayout: SIMD4(Float(firstGlyphCenter), Float(config.spacing), Float(pivot.y),
                                   Float(1 / (frame?.contentScale ?? 1)))
            )
            let extended = drawable.texture.pixelFormat == .rgba16Float
            var lensInput = shell
            var restInput = shell
            if let source, uniforms.material.x < 1, lens.height > 0 {
                guard let horizontal = prepareRestHorizontal(config, lens: lens, resolution: resolution,
                                                             scale: scale, uniforms: &uniforms,
                                                             shell: shell, source: source, buffer: buffer) else { return }
                restInput = horizontal
            }
            if uniforms.material.x > 0 {
                guard let refraction = prepareRefraction(config, lens: lens, resolution: resolution, scale: scale,
                                                        uniforms: &uniforms, shell: shell, glyphs: glyphs,
                                                        extended: extended, buffer: buffer) else { return }
                lensInput = refraction
            }
            guard let pipeline = extended ? config.renderer.edrPipeline : config.renderer.pipeline,
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.label = "Tab Thumb Composition"
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            if extended {
                var headroom = TabThumbSurface.edrHeadroom
                encoder.setFragmentBytes(&headroom, length: MemoryLayout<Float>.stride, index: 1)
            }
            encoder.setFragmentTexture(shell, index: 0)
            encoder.setFragmentTexture(glyphs, index: 2)
            encoder.setFragmentTexture(lensInput, index: 3)
            encoder.setFragmentTexture(restInput, index: 4)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
            if !view.isPaused && !motion.isAnimating(at: now) && !platterMotion.isAnimating(at: now) {
                view.isPaused = true
                view.enableSetNeedsDisplay = true
            }
        }

        private func prepareShell(_ config: TabThumbSurface, rect: CGRect, resolution: CGSize, scale: CGFloat,
                                  buffer: MTLCommandBuffer) -> MTLTexture? {
            let fixed = rect == config.shellRect || source == nil
            if fixed, !shellNeedsUpdate, let shell { return shell }
            guard let texture = (fixed ? shell : movingShell)
                ?? makeTarget(config, size: resolution, format: .rgba16Float, label: "Tab Bar Platter"),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: targetPass(texture)) else { return nil }
            if let source, config.sourceSize.width > 0, config.sourceSize.height > 0 {
                let origin = config.sourceOrigin
                var uniforms = PlatterUniforms(
                    bounds: SIMD4(Float(rect.midX), Float(rect.midY), Float(rect.width / 2), Float(rect.height / 2)),
                    backdrop: SIMD4(Float(origin.x), Float(origin.y), Float(config.sourceSize.width), Float(config.sourceSize.height)),
                    pixelsPerPoint: Float(scale),
                    dark: config.dark ? 1 : 0
                )
                encoder.setRenderPipelineState(config.renderer.platterPipeline)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PlatterUniforms>.stride, index: 0)
                encoder.setFragmentTexture(source, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            encoder.endEncoding()
            if fixed {
                shell = texture
                shellNeedsUpdate = false
            } else {
                movingShell = texture
            }
            return texture
        }

        private func prepareRefraction(_ config: TabThumbSurface, lens: CGRect, resolution: CGSize, scale: CGFloat,
                                       uniforms: inout Uniforms, shell: MTLTexture, glyphs: MTLTexture,
                                       extended: Bool, buffer: MTLCommandBuffer) -> MTLTexture? {
            guard let texture = refracted ?? makeTarget(config, size: resolution, format: .rgba16Float,
                                                       label: "Tab Lens Refracted Input") else { return nil }
            let bounds = lens.insetBy(dx: -6, dy: -6)
                .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
                .intersection(CGRect(origin: .zero, size: resolution))
            guard !bounds.isEmpty,
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: targetPass(texture)) else { return nil }
            encoder.label = "Tab Thumb Refraction"
            encoder.setScissorRect(MTLScissorRect(x: Int(bounds.minX), y: Int(bounds.minY),
                                                  width: Int(bounds.width), height: Int(bounds.height)))
            encoder.setRenderPipelineState(config.renderer.lensPipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            // Cosines of the 24A446 background filter's 90 and 120 degree spreads.
            var rimSpreadCosine: Float = extended ? 0 : -0.5
            encoder.setFragmentBytes(&rimSpreadCosine, length: MemoryLayout<Float>.stride, index: 1)
            encoder.setFragmentTexture(shell, index: 0)
            encoder.setFragmentTexture(source ?? shell, index: 1)
            encoder.setFragmentTexture(glyphs, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            refracted = texture
            return texture
        }

        private func prepareRestHorizontal(_ config: TabThumbSurface, lens: CGRect, resolution: CGSize, scale: CGFloat,
                                           uniforms: inout Uniforms, shell: MTLTexture, source: MTLTexture,
                                           buffer: MTLCommandBuffer) -> MTLTexture? {
            let bounds = lens.insetBy(dx: -1, dy: -8)
                .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
                .intersection(CGRect(origin: .zero, size: resolution))
            guard !bounds.isEmpty,
                  let texture = restHorizontal ?? makeTarget(config, size: resolution, format: .rgba16Float,
                                                              label: "Tab Thumb Horizontal Blur"),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: targetPass(texture)) else { return nil }
            encoder.label = "Tab Thumb Horizontal Blur"
            encoder.setScissorRect(MTLScissorRect(x: Int(bounds.minX), y: Int(bounds.minY),
                                                  width: Int(bounds.width), height: Int(bounds.height)))
            encoder.setRenderPipelineState(config.renderer.restHorizontalPipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentTexture(shell, index: 0)
            encoder.setFragmentTexture(source, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            restHorizontal = texture
            return texture
        }

        private func makeTarget(_ config: TabThumbSurface, size: CGSize, format: MTLPixelFormat, label: String) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: Int(size.width), height: Int(size.height), mipmapped: false
            )
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget, .shaderRead]
            guard let texture = config.renderer.glass.device.makeTexture(descriptor: descriptor) else { return nil }
            texture.label = label
            return texture
        }

        private func targetPass(_ texture: MTLTexture) -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .store
            return pass
        }

        private func prepareGlyphs(_ config: TabThumbSurface, size: CGSize, scale: CGFloat) -> MTLTexture? {
            if let glyphs { return glyphs }
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.preferredRange = .standard
            let centerY = config.shellRect.midY
            // One mask for every tab. The shader can recolor and bend it without re-rasterizing text.
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                for glyph in config.glyphs {
                    let x = glyph.center + TabThumbSurface.padding
                    let symbolStyle = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
                    if let symbol = UIImage(systemName: glyph.symbol, withConfiguration: symbolStyle) {
                        let fit = min(1, min(34 / symbol.size.width, 28 / symbol.size.height))
                        let width = symbol.size.width * fit
                        let height = symbol.size.height * fit
                        symbol.withTintColor(.white, renderingMode: .alwaysOriginal)
                            .draw(in: CGRect(x: x - width / 2, y: centerY - 7 - height / 2,
                                             width: width, height: height))
                    }
                    let title = glyph.title as NSString
                    let font = UIFont.systemFont(ofSize: 10, weight: .medium)
                    let measured = title.size(withAttributes: [.font: font]).width
                    let available = max(1, config.spacing)
                    let textFont = font.withSize(font.pointSize * max(0.75, min(1, available / max(1, measured))))
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    paragraph.lineBreakMode = .byTruncatingTail
                    title.draw(in: CGRect(x: x - available / 2, y: centerY + 8, width: available, height: 14),
                               withAttributes: [.font: textFont, .foregroundColor: UIColor.white, .paragraphStyle: paragraph])
                }
            }
            guard let bitmap = image.cgImage else { return nil }
            let texture = try? config.renderer.textures.newTexture(cgImage: bitmap, options: [.SRGB: false])
            texture?.label = "Cached Tab Labels"
            glyphs = texture
            return texture
        }
    }
}
