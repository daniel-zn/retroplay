// SPDX-License-Identifier: GPL-3.0-or-later
import RealityKit
import RetroPlayCore
import SwiftUI
import UIKit

/// The Cover Flow row drawn as a RealityKit scene: one rounded box mesh per game, its front,
/// spine and top as textures (drawn once per game and kept), seen through one camera. Each
/// frame only moves the boxes to where the scroll puts them; nothing in SwiftUI redraws. The
/// invisible scroll view in front of it takes the swipes, taps and VoiceOver.
struct CoverFlowStageView: View {
    let scene: CoverFlowScene
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            stage
                // The camera is set from the size the scene is really drawn at.
                .onChange(of: geo.size, initial: true) { _, size in scene.viewSize = size }
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var stage: some View {
        RealityView { content in
            content.camera = .virtual
            content.add(scene.root)
            scene.subscription = content.subscribe(to: SceneEvents.Update.self) { [scene] _ in
                MainActor.assumeIsolated { scene.frame() }
            }
        } update: { _ in
            #if DEBUG
            LibraryWorkProbe.stage += 1
            #endif
            scene.frame()
        }
    }
}

/// What the scene draws and how far the row is scrolled; the library view keeps it up to date.
@MainActor
final class CoverFlowScene {
    /// Scene units per point (RealityKit works in metres; a row hundreds of points wide is
    /// kept to a few units).
    static let unit: Float = 0.01

    let root = Entity()
    private let camera = Entity()
    var subscription: EventSubscription?

    struct Input: Equatable {
        var games: [LibraryGame]
        var gamesRevision: Int?
        var stage: CoverFlow.Stage
        /// The view the scene is drawn in.
        var size: CGSize
        var missing: Set<UUID>
        var liveIndex: Int
        var dark: Bool
        /// Bumped when covers change on disk (box art downloaded).
        var artRevision: Int

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.liveIndex == rhs.liveIndex,
                  lhs.artRevision == rhs.artRevision,
                  lhs.dark == rhs.dark,
                  lhs.size == rhs.size,
                  lhs.stage == rhs.stage,
                  lhs.missing == rhs.missing
            else { return false }
            if let l = lhs.gamesRevision, let r = rhs.gamesRevision {
                return l == r
            }
            return lhs.games == rhs.games
        }
    }

    var input: Input? {
        didSet {
            guard input != oldValue else { return }
            if input?.size != oldValue?.size || input?.stage != oldValue?.stage || input?.dark != oldValue?.dark {
                clear()
            } else if input?.artRevision != oldValue?.artRevision || input?.missing != oldValue?.missing {
                // Only the boxes whose cover (or missing mark) changed are drawn again; box
                // art downloads one cover at a time, and redrawing every box each time made
                // the row stutter while it came in.
                needsCoverCheck = true
                dropSpares()
            }
            placeCamera()
            needsTint = true
            placedAt = nil
        }
    }

    /// The size the scene's view is really drawn at (its camera is fitted to it).
    var viewSize: CGSize = .zero {
        didSet {
            guard viewSize != oldValue else { return }
            placeCamera()
        }
    }

    /// The scroll position (content offset from the first cover centred).
    var offset: () -> Double = { 0 }
    var artwork: (LibraryGame) -> CoverArt? = { _ in nil }

    /// Boxes in view, and the ones that left it lately (kept, out of the scene, so a swipe
    /// back doesn't draw them again; a box costs three rendered pictures).
    private var boxes: [UUID: CoverBoxEntity] = [:]
    private var spares: [UUID: CoverBoxEntity] = [:]
    static let spareLimit = 40
    private var needsTint = true
    private var needsCoverCheck = false
    /// The offset the boxes were last placed for: a frame where the row hasn't moved (at rest,
    /// or while the page is pulled down) leaves them as they are.
    private var placedAt: Double?

    init() {
        root.addChild(camera)
        camera.components.set(PerspectiveCameraComponent(near: 0.05, far: 400, fieldOfViewInDegrees: 30))
    }

    private func placeCamera() {
        guard let input else { return }
        let stage = input.stage
        let u = Self.unit
        camera.position = [0, Float(stage.eyeHeight) * u, Float(stage.eyeDistance) * u]
        var lens = camera.components[PerspectiveCameraComponent.self] ?? PerspectiveCameraComponent()
        let height = viewSize.height > 0 ? viewSize.height : input.size.height
        lens.fieldOfViewInDegrees = Float(stage.fieldOfView(height: Double(height)))
        lens.fieldOfViewOrientation = .vertical
        lens.far = Float(stage.eyeDistance * 4) * u
        camera.components.set(lens)
        // The view is centred on the eye, which is level with the slot's top.
        root.position = .zero
    }

    private func clear() {
        for box in boxes.values {
            box.cancelTextures()
            box.entity.removeFromParent()
        }
        for box in spares.values { box.cancelTextures() }
        boxes.removeAll()
        spares.removeAll()
        placedAt = nil
    }

    private func dropSpares() {
        for box in spares.values { box.cancelTextures() }
        spares.removeAll()
    }

    /// Keeps the spares nearest to `index`, at most `spareLimit`.
    private func trimSpares(around index: Int) {
        guard spares.count > Self.spareLimit else { return }
        let farthest = spares.sorted { abs($0.value.index - index) > abs($1.value.index - index) }
        for (id, box) in farthest.prefix(spares.count - Self.spareLimit) {
            box.cancelTextures()
            spares[id] = nil
        }
    }

    /// Moves every box to where the scroll puts it this frame; builds the ones coming into
    /// view and drops the ones that left.
    func frame() {
        Perf.measure("CoverFlowFrame") { placeBoxes() }
    }

    private func placeBoxes() {
        guard let input, !input.games.isEmpty else {
            clear()
            return
        }
        let stage = input.stage
        let metrics = stage.metrics
        let offset = offset()
        guard offset != placedAt || needsTint else { return }
        placedAt = offset
        let window = stage.window(offset: offset, count: input.games.count, width: Double(input.size.width))
        let wanted = Set(window.map { input.games[$0].id })
        for (id, box) in boxes where !wanted.contains(id) {
            box.entity.removeFromParent()
            boxes[id] = nil
            if box.isTextured {
                spares[id] = box
            } else {
                box.cancelTextures()
            }
        }
        let u = Self.unit
        for index in window {
            let game = input.games[index]
            var kept = boxes[game.id]
            let entering = kept == nil
            if kept == nil, let spare = spares.removeValue(forKey: game.id) {
                root.addChild(spare.entity)
                kept = spare
            }
            if let built = kept, needsCoverCheck,
               built.cover !== artwork(game)?.image || built.missing != input.missing.contains(game.id) {
                built.cancelTextures()
                built.entity.removeFromParent()
                kept = nil
            }
            let box = kept ?? makeBox(game, input: input)
            box.index = index
            boxes[game.id] = box
            let place = stage.place(distance: Double(index) * metrics.step - offset,
                                    height: box.size.height, depth: box.size.depth)
            box.entity.position = [Float(place.x) * u, Float(place.y) * u, Float(place.z) * u]
            box.entity.scale = SIMD3(repeating: Float(place.scale))
            box.entity.orientation = simd_quatf(angle: Float(CoverFlow.pitch * .pi / 180), axis: [1, 0, 0])
                * simd_quatf(angle: Float(place.yaw * .pi / 180), axis: [0, 1, 0])
            if needsTint || entering || kept == nil {
                box.tint(dimming: metrics.pose(distance: Double(index - input.liveIndex) * metrics.step).dimming)
            }
        }
        needsTint = false
        needsCoverCheck = false
        trimSpares(around: window.lowerBound + window.count / 2)
    }

    private func makeBox(_ game: LibraryGame, input: Input) -> CoverBoxEntity {
        let box = Perf.measure("CoverBox") { CoverBoxEntity(
            game: game,
            cover: artwork(game),
            missing: input.missing.contains(game.id),
            metrics: input.stage.metrics,
            dark: input.dark
        ) }
        root.addChild(box.entity)
        return box
    }
}

/// One game's box: a rounded box mesh with its six faces textured.
@MainActor
final class CoverBoxEntity {
    let entity: ModelEntity
    /// Points: as wide and tall as the cover, as deep as its system's box.
    let size: (width: Double, height: Double, depth: Double)
    /// What it was drawn from, to tell when it must be drawn again.
    let cover: UIImage?
    let missing: Bool
    /// Its place in the row when last placed.
    var index = 0
    /// True once asynchronous face textures have been applied; untextured boxes are never kept in spares.
    private(set) var isTextured = false
    private var faces: [UnlitMaterial]
    private var dimming: Double?
    private var textureTask: Task<Void, Never>?

    /// Faces of `MeshResource.generateBox(splitFaces: true)`, in its order.
    enum Face: Int, CaseIterable {
        case front, top, back, bottom, right, left
    }

    init(game: LibraryGame, cover: CoverArt?, missing: Bool, metrics: CoverFlow.Metrics, dark: Bool) {
        let aspect = Double(CoverArt.aspect(cover, game: game))
        let drawn = metrics.coverSize(aspect: aspect)
        let depth = (metrics.coverWidth * CoverFlow.boxDepth(game.systemID)).rounded()
        size = (drawn.width, drawn.height, depth)
        self.cover = cover?.image
        self.missing = missing
        let package = RetailPackage.of(game.systemID)
        let radius = min(depth * package.edgeRounding, depth / 2, drawn.width / 5)
        let u = CoverFlowScene.unit
        let mesh = CoverBoxTextures.mesh(width: Float(drawn.width) * u, height: Float(drawn.height) * u,
                                         depth: Float(depth) * u, radius: Float(radius) * u)
        let textures = CoverBoxTextures(game: game, cover: cover, missing: missing,
                                        size: CGSize(width: drawn.width, height: drawn.height),
                                        depth: depth, radius: radius, dark: dark)
        let cachedTop = textures.cachedTopMaterial()
        let side = UIColor(textures.colors.side)
        let topPlaceholder = cachedTop ?? UnlitMaterial(color: UIColor(textures.colors.top))
        let spinePlaceholderColor = package.spineColor.map { UIColor($0.color) }
            ?? textures.leftEdge
            ?? side
        var back = UnlitMaterial(color: side)
        back.color.tint = UIColor(white: 0.8, alpha: 1)
        var bottom = UnlitMaterial(color: side)
        bottom.color.tint = UIColor(white: 0.6, alpha: 1)
        var right = UnlitMaterial(color: side)
        right.color.tint = UIColor(white: 0.8, alpha: 1)
        faces = [
            UnlitMaterial(color: side),
            topPlaceholder,
            back,
            bottom,
            right,
            UnlitMaterial(color: spinePlaceholderColor),
        ]
        entity = ModelEntity(mesh: mesh, materials: faces)
        startTextures(textures: textures, cachedTop: cachedTop)
    }

    func cancelTextures() {
        textureTask?.cancel()
        textureTask = nil
    }

    private func startTextures(textures: CoverBoxTextures, cachedTop: UnlitMaterial?) {
        // Rare ROM icon without downloaded box art: keep SwiftUI blurred icon fill for the front.
        if let cover = textures.cover, !cover.isBoxArt {
            faces[Face.front.rawValue] = textures.romIconFrontMaterial()
            let job = textures.makeRenderJob(needFront: false, needTop: cachedTop == nil)
            let topKey = textures.reusableTopCacheKey()
            textureTask = Task { [weak self] in
                let rendered = await Task.detached(priority: .userInitiated) { job.render() }.value
                guard !Task.isCancelled, let self else { return }
                await self.applyRendered(rendered, topCacheKey: topKey)
            }
            return
        }
        let job = textures.makeRenderJob(needFront: true, needTop: cachedTop == nil)
        let topKey = textures.reusableTopCacheKey()
        textureTask = Task { [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) { job.render() }.value
            guard !Task.isCancelled, let self else { return }
            await self.applyRendered(rendered, topCacheKey: topKey)
        }
    }

    private func applyRendered(_ rendered: CoverBoxTextures.RenderedFaces, topCacheKey: NSString?) async {
        let options = TextureResource.CreateOptions(semantic: .color)
        var frontMat: UnlitMaterial?
        var topMat: UnlitMaterial?
        var spineMat: UnlitMaterial?
        if let cg = rendered.front, let tex = try? await TextureResource(image: cg, options: options) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: .white, texture: .init(tex))
            frontMat = mat
        }
        guard !Task.isCancelled else { return }
        if let cg = rendered.top {
            if let topCacheKey, let cached = CoverBoxTextures.topMaterialCacheLookup(topCacheKey) {
                topMat = cached
            } else if let tex = try? await TextureResource(image: cg, options: options) {
                var mat = UnlitMaterial()
                mat.color = .init(tint: .white, texture: .init(tex))
                if let topCacheKey {
                    CoverBoxTextures.topMaterialCacheStore(mat, forKey: topCacheKey)
                }
                topMat = mat
            }
        }
        guard !Task.isCancelled else { return }
        if let cg = rendered.spine, let tex = try? await TextureResource(image: cg, options: options) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: .white, texture: .init(tex))
            spineMat = mat
        }
        guard !Task.isCancelled else { return }
        if let frontMat { faces[Face.front.rawValue] = frontMat }
        if let topMat { faces[Face.top.rawValue] = topMat }
        if let spineMat { faces[Face.left.rawValue] = spineMat }
        isTextured = true
        textureTask = nil
        applyCurrentTint()
    }

    /// Darkens a box far from the middle.
    func tint(dimming: Double) {
        // The six materials are set again only when the shade changes (a swipe moves the
        // middle cover, which changes it for a few boxes, not all of them).
        guard dimming != self.dimming else { return }
        self.dimming = dimming
        applyCurrentTint()
    }

    private func applyCurrentTint() {
        let shade = UIColor(white: CGFloat(1 - (dimming ?? 0)), alpha: 1)
        entity.model?.materials = faces.map { face in
            var material = face
            material.color.tint = shade
            return material
        }
    }
}

/// Draws a box's faces as pictures for its RealityKit materials: CoreGraphics directly off the
/// main thread for box art, spines, tops and templated no-art fronts, with asynchronous
/// RealityKit texture uploads and cached reusable top materials so swiping never stalls frames.
@MainActor
struct CoverBoxTextures {
    let game: LibraryGame
    let cover: CoverArt?
    let missing: Bool
    let size: CGSize
    let depth: Double
    let radius: Double
    let dark: Bool
    let package: RetailPackage
    let colors: BoxEdgeColors
    let leftEdge: UIColor?

    private final class MaterialBox {
        let material: UnlitMaterial
        init(_ material: UnlitMaterial) { self.material = material }
    }

    private static let meshes = NSCache<NSString, MeshResource>()
    private static let frontTemplates = NSCache<NSString, UIImage>()
    private static let topMaterials = NSCache<NSString, MaterialBox>()

    struct RenderedFaces: Sendable {
        let front: CGImage?
        let top: CGImage?
        let spine: CGImage?
    }

    init(
        game: LibraryGame,
        cover: CoverArt?,
        missing: Bool,
        size: CGSize,
        depth: Double,
        radius: Double,
        dark: Bool
    ) {
        self.game = game
        self.cover = cover
        self.missing = missing
        self.size = size
        self.depth = depth
        self.radius = radius
        self.dark = dark
        let package = RetailPackage.of(game.systemID)
        self.package = package
        let leftEdge = cover.flatMap { $0.isBoxArt ? CoverEdgeColor.left(of: $0.image) : nil }
        self.leftEdge = leftEdge
        self.colors = BoxEdgeColors(system: game.systemID, package: package, cover: cover, leftEdge: leftEdge)
    }

    static func mesh(width: Float, height: Float, depth: Float, radius: Float) -> MeshResource {
        let key = "\(width)x\(height)x\(depth)r\(radius)" as NSString
        if let known = meshes.object(forKey: key) { return known }
        let mesh = MeshResource.generateBox(width: width, height: height, depth: depth,
                                            cornerRadius: radius, splitFaces: true)
        meshes.setObject(mesh, forKey: key)
        return mesh
    }

    static func topMaterialCacheLookup(_ key: NSString) -> UnlitMaterial? {
        topMaterials.object(forKey: key)?.material
    }

    static func topMaterialCacheStore(_ material: UnlitMaterial, forKey key: NSString) {
        topMaterials.setObject(MaterialBox(material), forKey: key)
    }

    func reusableTopCacheKey() -> NSString? {
        let boxArt = cover.flatMap { $0.isBoxArt ? $0.image : nil }
        let cardboard = package.material == .cardboard
        let reusable = !(boxArt != nil && cardboard) && (package.spineColor != nil || boxArt == nil)
        guard reusable else { return nil }
        return "\(game.systemID.rawValue)_\(Int((size.width * 2).rounded()))x\(Int((depth * 2).rounded()))_r\(Int((radius * 2).rounded()))" as NSString
    }

    func cachedTopMaterial() -> UnlitMaterial? {
        guard let key = reusableTopCacheKey() else { return nil }
        return Self.topMaterials.object(forKey: key)?.material
    }

    func romIconFrontMaterial() -> UnlitMaterial {
        let renderer = ImageRenderer(
            content: GameArtworkView(game: game, artwork: cover?.image, isBoxArt: false,
                                     cornerRadius: 0, labelTitleSize: 16)
                .opacity(missing ? 0.45 : 1)
                .padding(radius)
                .background(colors.side)
                .frame(width: size.width, height: size.height)
        )
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let texture = try? TextureResource(image: image, options: .init(semantic: .color))
        else {
            return UnlitMaterial(color: .darkGray)
        }
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        return material
    }

    func makeRenderJob(needFront: Bool, needTop: Bool) -> RenderJob {
        RetroPlayFont.registerBundledFont()
        let templateCG: CGImage? = (needFront && cover == nil)
            ? frontTemplateImage(width: size.width, height: size.height)?.cgImage
            : nil
        let boxArtCG = cover.flatMap { $0.isBoxArt ? $0.image.cgImage : nil }
        return RenderJob(
            displayName: game.displayName,
            package: package,
            boxArtCG: boxArtCG,
            missing: missing,
            size: size,
            depth: depth,
            radius: radius,
            sideColor: UIColor(colors.side),
            topColor: UIColor(colors.top),
            leftEdge: leftEdge,
            cardStrokeColor: UIColor(RetroPlayTheme.cardStroke(for: dark ? .dark : .light)),
            systemTintColor: UIColor(RetroPlayTheme.systemTint(game.systemID).opacity(0.9)),
            systemShadeColor: UIColor(RetroPlayTheme.systemShade(game.systemID)),
            frontTemplateCG: templateCG,
            needFront: needFront,
            needTop: needTop
        )
    }

    private func frontTemplateImage(width: Double, height: Double) -> UIImage? {
        let key = "\(game.systemID.rawValue)_\(Int((width * 2).rounded()))x\(Int((height * 2).rounded()))_r\(Int((radius * 2).rounded()))_\(dark ? 1 : 0)" as NSString
        if let cached = Self.frontTemplates.object(forKey: key) { return cached }
        let view = GameArtworkView(game: game, artwork: nil, isBoxArt: false,
                                   cornerRadius: 0, labelTitleSize: 16, omitLabelTitle: true)
            .padding(radius)
            .background(colors.side)
            .environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: width, height: height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        let image = UIImage(cgImage: cg, scale: 2, orientation: .up)
        Self.frontTemplates.setObject(image, forKey: key)
        return image
    }

    /// Pure-CoreGraphics off-main-thread renderer for a box's front, top and spine textures.
    struct RenderJob: Sendable {
        let displayName: String
        let package: RetailPackage
        let boxArtCG: CGImage?
        let missing: Bool
        let size: CGSize
        let depth: Double
        let radius: Double
        let sideColor: UIColor
        let topColor: UIColor
        let leftEdge: UIColor?
        let cardStrokeColor: UIColor
        let systemTintColor: UIColor
        let systemShadeColor: UIColor
        let frontTemplateCG: CGImage?
        let needFront: Bool
        let needTop: Bool

        nonisolated func render() -> RenderedFaces {
            let front = needFront ? renderFront() : nil
            let top = needTop ? renderTop() : nil
            let spine = renderSpine()
            return RenderedFaces(front: front, top: top, spine: spine)
        }

        private nonisolated func renderFront() -> CGImage? {
            let w = size.width, h = size.height
            guard w > 0, h > 0 else { return nil }
            if let boxArtCG {
                return renderBitmap(width: w, height: h) { ctx, bounds in
                    sideColor.setFill()
                    ctx.fill(bounds)
                    let inner = bounds.insetBy(dx: radius, dy: radius)
                    Self.drawScaledToFill(boxArtCG, in: inner, hAlign: .center, vAlign: .center,
                                          alpha: missing ? 0.45 : 1, ctx: ctx)
                    cardStrokeColor.withAlphaComponent(missing ? 0.45 : 1).setStroke()
                    ctx.setLineWidth(1)
                    ctx.stroke(inner.insetBy(dx: 0.5, dy: 0.5))
                }
            }
            return renderBitmap(width: w, height: h) { ctx, bounds in
                if missing || frontTemplateCG == nil {
                    sideColor.setFill()
                    ctx.fill(bounds)
                }
                if let template = frontTemplateCG {
                    UIImage(cgImage: template).draw(in: bounds, blendMode: .normal, alpha: missing ? 0.45 : 1)
                }
                drawFrontLabelTitle(in: bounds, ctx: ctx)
            }
        }

        private nonisolated func drawFrontLabelTitle(in bounds: CGRect, ctx: CGContext) {
            let inner = bounds.insetBy(dx: radius, dy: radius)
            let w = inner.width, h = inner.height
            let band = package.frontBand
            let thick = band.edge == .leading ? w * band.thickness : h * band.thickness
            let inset = package.frontFrame == nil ? 0 : min(w, h) * 0.05
            let windowRect: CGRect
            switch band.edge {
            case .top:
                windowRect = CGRect(x: inner.minX + inset, y: inner.minY + thick,
                                    width: max(w - 2 * inset, 1), height: max(h - thick - inset, 1))
            case .bottom:
                windowRect = CGRect(x: inner.minX + inset, y: inner.minY + inset,
                                    width: max(w - 2 * inset, 1), height: max(h - thick - inset, 1))
            case .leading:
                windowRect = CGRect(x: inner.minX + thick, y: inner.minY + inset,
                                    width: max(w - thick - inset, 1), height: max(h - 2 * inset, 1))
            }
            let textRect = windowRect.insetBy(dx: 8, dy: 8)
            guard textRect.width > 4, textRect.height > 4 else { return }
            let alpha: CGFloat = missing ? 0.45 : 1
            let maxHeight = max(textRect.height - 4, 1)
            let baseSize: CGFloat = 19
            let minSize = baseSize * 0.6
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .left
            paragraph.lineBreakMode = .byTruncatingTail
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.5 * alpha)
            shadow.shadowOffset = CGSize(width: 1, height: 1)
            shadow.shadowBlurRadius = 0
            var chosenFont = Self.fixedFont(baseSize)
            var measuredHeight: CGFloat = 0
            let nsTitle = displayName as NSString
            var fontSize = baseSize
            while fontSize >= minSize {
                let font = Self.fixedFont(fontSize)
                let maxLinesHeight = ceil(font.lineHeight * 4)
                let box = nsTitle.boundingRect(
                    with: CGSize(width: textRect.width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font, .paragraphStyle: paragraph],
                    context: nil
                )
                chosenFont = font
                measuredHeight = min(ceil(box.height), min(maxLinesHeight, maxHeight))
                if box.height <= min(maxLinesHeight, maxHeight) || fontSize <= minSize {
                    break
                }
                fontSize = max(minSize, fontSize - 1.5)
            }
            let drawRect = CGRect(
                x: textRect.minX,
                y: textRect.maxY - measuredHeight,
                width: textRect.width,
                height: measuredHeight
            )
            let attrs: [NSAttributedString.Key: Any] = [
                .font: chosenFont,
                .foregroundColor: UIColor.white.withAlphaComponent(alpha),
                .paragraphStyle: paragraph,
                .shadow: shadow,
            ]
            ctx.saveGState()
            ctx.clip(to: textRect)
            nsTitle.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
                         attributes: attrs, context: nil)
            ctx.restoreGState()
        }

        private nonisolated func renderTop() -> CGImage? {
            let w = size.width, h = depth
            guard w > 0, h > 0 else { return nil }
            let cardboard = package.material == .cardboard
            return renderBitmap(width: w, height: h) { ctx, bounds in
                topColor.setFill()
                ctx.fill(bounds)
                let inner = bounds.insetBy(dx: radius * 0.5, dy: radius * 0.5)
                ctx.saveGState()
                ctx.clip(to: inner)
                if let boxArtCG, cardboard {
                    Self.drawScaledToFill(boxArtCG, in: inner, hAlign: .center, vAlign: .top, alpha: 1, ctx: ctx)
                } else if let color = package.spineColor {
                    Self.uiColor(color).setFill()
                    ctx.fill(inner)
                } else if let leftEdge {
                    leftEdge.setFill()
                    ctx.fill(inner)
                } else {
                    systemTintColor.setFill()
                    ctx.fill(inner)
                }
                Self.drawLinearGradient(
                    ctx: ctx,
                    stops: [
                        (0.0, UIColor.black.withAlphaComponent(0.28)),
                        (0.6, UIColor.clear),
                        (1.0, UIColor.white.withAlphaComponent(cardboard ? 0.18 : 0.26)),
                    ],
                    start: CGPoint(x: inner.midX, y: inner.minY),
                    end: CGPoint(x: inner.midX, y: inner.maxY)
                )
                ctx.restoreGState()
            }
        }

        private nonisolated func renderSpine() -> CGImage? {
            let totalW = depth, totalH = size.height
            guard totalW > 0, totalH > 0 else { return nil }
            let cardboard = package.material == .cardboard
            let inner = CGRect(x: 0, y: radius, width: totalW, height: max(totalH - 2 * radius, 1))
            let w = inner.width, h = inner.height
            let nameLength = CGFloat(package.spineBand.label.count) * w * 0.3 + w * 0.5
            let band = min(max(h * package.spineBand.thickness, nameLength), h * 0.3)
            let insertArt = !cardboard && boxArtCG != nil ? h * 0.26 : 0
            let titleLength = max(h - band - insertArt, 1)
            let artBehindTitle = cardboard && boxArtCG != nil
            let edgeRGB: RetailPackage.RGB? = leftEdge.map { ui in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                return RetailPackage.RGB(Double(r), Double(g), Double(b))
            }
            let lightTitle = artBehindTitle || package.spineTitleIsLight(edge: edgeRGB)
            return renderBitmap(width: totalW, height: totalH) { ctx, bounds in
                sideColor.setFill()
                ctx.fill(bounds)
                ctx.saveGState()
                ctx.clip(to: inner)
                if let boxArtCG, cardboard {
                    Self.drawScaledToFill(boxArtCG, in: inner, hAlign: .leading, vAlign: .center, alpha: 1, ctx: ctx)
                } else if let spineColor = package.spineColor {
                    Self.uiColor(spineColor).setFill()
                    ctx.fill(inner)
                } else if let leftEdge {
                    leftEdge.setFill()
                    ctx.fill(inner)
                } else {
                    Self.drawLinearGradient(
                        ctx: ctx,
                        stops: [
                            (0.0, systemTintColor),
                            (1.0, systemShadeColor),
                        ],
                        start: CGPoint(x: inner.midX, y: inner.minY),
                        end: CGPoint(x: inner.midX, y: inner.maxY)
                    )
                }
                Self.drawSpineBand(package.spineBand, in: CGRect(x: inner.minX, y: inner.minY, width: w, height: band), ctx: ctx)
                // Rotated spine title.
                let titleSlot = CGRect(x: inner.minX, y: inner.minY + band, width: w, height: titleLength)
                ctx.saveGState()
                ctx.translateBy(x: titleSlot.midX, y: titleSlot.midY)
                ctx.rotate(by: .pi / 2)
                let stripH = w * (artBehindTitle ? 0.62 : 1)
                let localRect = CGRect(x: -titleLength * 0.5, y: -stripH * 0.5, width: titleLength, height: stripH)
                if artBehindTitle {
                    UIColor.black.withAlphaComponent(0.42).setFill()
                    ctx.fill(localRect)
                }
                let hPad = w * 0.35
                let availW = max(titleLength - hPad * 2, 1)
                let baseFontSize = max(w * 0.46, 8)
                let minFontSize = baseFontSize * 0.45
                let nsTitle = displayName as NSString
                var font = Self.fixedFont(baseFontSize)
                let fullWidth = nsTitle.size(withAttributes: [.font: font]).width
                if fullWidth > availW, fullWidth > 0 {
                    let scaled = max(minFontSize, baseFontSize * (availW / fullWidth))
                    font = Self.fixedFont(scaled)
                }
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .left
                paragraph.lineBreakMode = .byTruncatingTail
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: lightTitle ? UIColor.white : UIColor(white: 0.12, alpha: 1),
                    .paragraphStyle: paragraph,
                ]
                if artBehindTitle {
                    let shadow = NSShadow()
                    shadow.shadowColor = UIColor.black.withAlphaComponent(0.8)
                    shadow.shadowBlurRadius = 1.5
                    attrs[.shadow] = shadow
                }
                let lineH = ceil(font.lineHeight)
                let textDrawRect = CGRect(
                    x: localRect.minX + hPad,
                    y: localRect.midY - lineH * 0.5,
                    width: availW,
                    height: lineH
                )
                nsTitle.draw(with: textDrawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: attrs, context: nil)
                ctx.restoreGState()
                if let boxArtCG, insertArt > 0 {
                    Self.drawScaledToFill(
                        boxArtCG,
                        in: CGRect(x: inner.minX, y: inner.minY + band + titleLength, width: w, height: insertArt),
                        hAlign: .center, vAlign: .center, alpha: 1, ctx: ctx
                    )
                }
                // Spine fold lighting gradient (trailing to leading).
                let lightingStops: [(CGFloat, UIColor)] = cardboard
                    ? [(0.0, UIColor.white.withAlphaComponent(0.24)),
                       (0.12, UIColor.white.withAlphaComponent(0.04)),
                       (0.55, UIColor.clear),
                       (1.0, UIColor.black.withAlphaComponent(0.3))]
                    : [(0.0, UIColor.black.withAlphaComponent(0.22)),
                       (0.16, UIColor.white.withAlphaComponent(0.26)),
                       (0.45, UIColor.clear),
                       (0.80, UIColor.black.withAlphaComponent(0.18)),
                       (1.0, UIColor.black.withAlphaComponent(0.42))]
                Self.drawLinearGradient(
                    ctx: ctx,
                    stops: lightingStops,
                    start: CGPoint(x: inner.maxX, y: inner.midY),
                    end: CGPoint(x: inner.minX, y: inner.midY)
                )
                ctx.restoreGState()
            }
        }

        private nonisolated static func drawSpineBand(_ band: RetailPackage.Band, in rect: CGRect, ctx: CGContext) {
            guard rect.width > 0, rect.height > 0 else { return }
            ctx.saveGState()
            ctx.clip(to: rect)
            uiColor(band.color).setFill()
            ctx.fill(rect)
            switch band.pattern {
            case .plain:
                break
            case .gridLines:
                UIColor.white.withAlphaComponent(0.2).setFill()
                var y = rect.minY + 2
                while y < rect.maxY {
                    ctx.fill(CGRect(x: rect.minX, y: y, width: rect.width, height: 0.7))
                    y += 3
                }
            case .colorBars:
                let bars: [UIColor] = [
                    UIColor(red: 0.85, green: 0.15, blue: 0.15, alpha: 1),
                    UIColor(red: 0.15, green: 0.6, blue: 0.25, alpha: 1),
                    UIColor(red: 0.15, green: 0.35, blue: 0.85, alpha: 1),
                    UIColor(red: 0.95, green: 0.75, blue: 0.1, alpha: 1),
                ]
                let bar = min(rect.width, rect.height) * 0.16
                let spacing = bar * 0.35
                let pad = bar * 0.6
                let totalW = CGFloat(bars.count) * bar + CGFloat(bars.count - 1) * spacing
                let startX = rect.midX - totalW * 0.5
                let y = rect.maxY - pad - bar
                for (i, color) in bars.enumerated() {
                    color.setFill()
                    ctx.fill(CGRect(x: startX + CGFloat(i) * (bar + spacing), y: y, width: bar, height: bar))
                }
            case .rule(let rule):
                uiColor(rule).setFill()
                switch band.edge {
                case .top:
                    ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2))
                case .bottom:
                    ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2))
                case .leading:
                    ctx.fill(CGRect(x: rect.maxX - 2, y: rect.minY, width: 2, height: rect.height))
                }
            }
            // Rotated 90° vertical label matching PackageBandView(verticalLabel: true).
            let across = rect.width
            let along = rect.height
            let hPad = across * 0.12
            let availW = max(along - hPad * 2, 1)
            let baseSize = max(across * 0.4, 6)
            let minSize = baseSize * 0.3
            let tracking = across * 0.03
            let nsLabel = band.label as NSString
            var font = fixedFont(baseSize)
            let measuredW = nsLabel.size(withAttributes: [.font: font, .kern: tracking]).width
            if measuredW > availW, measuredW > 0 {
                font = fixedFont(max(minSize, baseSize * (availW / measuredW)))
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .kern: tracking,
                .foregroundColor: band.color.isDark ? UIColor.white : UIColor(white: 0.15, alpha: 1),
                .paragraphStyle: paragraph,
            ]
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: .pi / 2)
            let lineH = ceil(font.lineHeight)
            let labelRect = CGRect(x: -availW * 0.5, y: -lineH * 0.5, width: availW, height: lineH)
            nsLabel.draw(with: labelRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                         attributes: attrs, context: nil)
            ctx.restoreGState()
            ctx.restoreGState()
        }

        private nonisolated static func fixedFont(_ size: CGFloat) -> UIFont {
            UIFont(name: RetroPlayTypeface.postScriptName, size: size) ?? .systemFont(ofSize: size)
        }

        private nonisolated static func uiColor(_ rgb: RetailPackage.RGB) -> UIColor {
            UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        }

        private enum HAlign { case leading, center }
        private enum VAlign { case top, center }

        private nonisolated static func drawScaledToFill(
            _ cg: CGImage,
            in rect: CGRect,
            hAlign: HAlign,
            vAlign: VAlign,
            alpha: CGFloat,
            ctx: CGContext
        ) {
            let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
            guard iw > 0, ih > 0, rect.width > 0, rect.height > 0 else { return }
            let scale = max(rect.width / iw, rect.height / ih)
            let drawW = iw * scale
            let drawH = ih * scale
            let x: CGFloat = hAlign == .leading ? rect.minX : rect.minX + (rect.width - drawW) * 0.5
            let y: CGFloat = vAlign == .top ? rect.minY : rect.minY + (rect.height - drawH) * 0.5
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.interpolationQuality = .medium
            UIImage(cgImage: cg).draw(in: CGRect(x: x, y: y, width: drawW, height: drawH), blendMode: .normal, alpha: alpha)
            ctx.restoreGState()
        }

        private nonisolated static func drawLinearGradient(
            ctx: CGContext,
            stops: [(CGFloat, UIColor)],
            start: CGPoint,
            end: CGPoint
        ) {
            let colors = stops.map { $0.1.cgColor } as CFArray
            let locations = stops.map { $0.0 }
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                            colors: colors, locations: locations) else { return }
            ctx.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        private nonisolated func renderBitmap(width: Double, height: Double, draw: (CGContext, CGRect) -> Void) -> CGImage? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            format.opaque = true
            format.preferredRange = .standard
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            return UIGraphicsImageRenderer(size: bounds.size, format: format).image { ctx in
                draw(ctx.cgContext, bounds)
            }.cgImage
        }
    }
}

/// The colours round a box: a case's plastic, or on a cardboard box the colour of its cover's
/// edges (the art printed round it).
struct BoxEdgeColors {
    let side: Color
    let top: Color

    @MainActor
    init(system: SystemID, package: RetailPackage, cover: CoverArt?, leftEdge: UIColor? = nil) {
        let art = cover.flatMap { $0.isBoxArt ? $0.image : nil }
        if let plastic = package.plastic {
            side = plastic.color
            top = plastic.color
        } else {
            let tint = RetroPlayTheme.systemTint(system)
            let left = leftEdge ?? art.flatMap { CoverEdgeColor.left(of: $0) }
            side = left.map { Color(uiColor: $0) } ?? tint
            top = art.flatMap { CoverEdgeColor.top(of: $0) }.map { Color(uiColor: $0) } ?? tint
        }
    }
}
