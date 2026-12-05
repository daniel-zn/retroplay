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
        for box in boxes.values { box.entity.removeFromParent() }
        boxes.removeAll()
        spares.removeAll()
        placedAt = nil
    }

    private func dropSpares() {
        spares.removeAll()
    }

    /// Keeps the spares nearest to `index`, at most `spareLimit`.
    private func trimSpares(around index: Int) {
        guard spares.count > Self.spareLimit else { return }
        let farthest = spares.sorted { abs($0.value.index - index) > abs($1.value.index - index) }
        for (id, _) in farthest.prefix(spares.count - Self.spareLimit) { spares[id] = nil }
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
            spares[id] = box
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
    private let faces: [UnlitMaterial]
    private var dimming: Double?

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
        faces = Face.allCases.map { textures.material(for: $0) }
        entity = ModelEntity(mesh: mesh, materials: faces)
    }

    /// Darkens a box far from the middle.
    func tint(dimming: Double) {
        // The six materials are set again only when the shade changes (a swipe moves the
        // middle cover, which changes it for a few boxes, not all of them).
        guard dimming != self.dimming else { return }
        self.dimming = dimming
        let shade = UIColor(white: CGFloat(1 - dimming), alpha: 1)
        entity.model?.materials = faces.map { face in
            var material = face
            material.color.tint = shade
            return material
        }
    }
}

/// Draws a box's faces as pictures for its RealityKit materials: CoreGraphics directly for
/// box art, spines, tops and templated no-art fronts, caching shared system templates and top
/// materials so swiping through Cover Flow never runs SwiftUI `ImageRenderer` per box.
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

    private final class MaterialBox {
        let material: UnlitMaterial
        init(_ material: UnlitMaterial) { self.material = material }
    }

    private static let meshes = NSCache<NSString, MeshResource>()
    private static let frontTemplates = NSCache<NSString, UIImage>()
    private static let spineBands = NSCache<NSString, UIImage>()
    private static let topMaterials = NSCache<NSString, MaterialBox>()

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
        self.colors = BoxEdgeColors(system: game.systemID, package: package, cover: cover)
    }

    static func mesh(width: Float, height: Float, depth: Float, radius: Float) -> MeshResource {
        let key = "\(width)x\(height)x\(depth)r\(radius)" as NSString
        if let known = meshes.object(forKey: key) { return known }
        let mesh = MeshResource.generateBox(width: width, height: height, depth: depth,
                                            cornerRadius: radius, splitFaces: true)
        meshes.setObject(mesh, forKey: key)
        return mesh
    }

    func material(for face: CoverBoxEntity.Face) -> UnlitMaterial {
        switch face {
        case .front:
            return frontMaterial()
        case .left:
            return spineMaterial()
        case .top:
            return topMaterial()
        case .back, .bottom, .right:
            var material = UnlitMaterial(color: UIColor(colors.side))
            material.color.tint = UIColor(white: face == .bottom ? 0.6 : 0.8, alpha: 1)
            return material
        }
    }

    // MARK: - Front

    private func frontMaterial() -> UnlitMaterial {
        let w = size.width, h = size.height
        guard w > 0, h > 0 else { return UnlitMaterial(color: .darkGray) }
        if let cover, cover.isBoxArt {
            return renderTexture(width: w, height: h) { ctx, bounds in
                UIColor(colors.side).setFill()
                ctx.fill(bounds)
                let inner = bounds.insetBy(dx: radius, dy: radius)
                Self.drawScaledToFill(cover.image, in: inner, hAlign: .center, vAlign: .center,
                                      alpha: missing ? 0.45 : 1, ctx: ctx)
                let strokeColor = UIColor(RetroPlayTheme.cardStroke(for: dark ? .dark : .light))
                    .withAlphaComponent(missing ? 0.45 : 1)
                strokeColor.setStroke()
                ctx.setLineWidth(1)
                ctx.stroke(inner.insetBy(dx: 0.5, dy: 0.5))
            }
        }
        if cover == nil {
            let template = frontTemplateImage(width: w, height: h)
            return renderTexture(width: w, height: h) { ctx, bounds in
                if missing {
                    UIColor(colors.side).setFill()
                    ctx.fill(bounds)
                }
                template?.draw(in: bounds, blendMode: .normal, alpha: missing ? 0.45 : 1)
                drawFrontLabelTitle(in: bounds, ctx: ctx)
            }
        }
        // Rare ROM icon (PSP / DS icon without downloaded box art): keep SwiftUI blurred icon fill.
        return textured(
            GameArtworkView(game: game, artwork: cover?.image, isBoxArt: false,
                            cornerRadius: 0, labelTitleSize: 16)
                .opacity(missing ? 0.45 : 1)
                .padding(radius)
                .background(colors.side),
            width: w, height: h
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

    private func drawFrontLabelTitle(in bounds: CGRect, ctx: CGContext) {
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
        var chosenFont = RetroPlayFont.uiFixed(baseSize)
        var measuredHeight: CGFloat = 0
        let nsTitle = game.displayName as NSString
        var size = baseSize
        while size >= minSize {
            let font = RetroPlayFont.uiFixed(size)
            let maxLinesHeight = ceil(font.lineHeight * 4)
            let box = nsTitle.boundingRect(
                with: CGSize(width: textRect.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font, .paragraphStyle: paragraph],
                context: nil
            )
            chosenFont = font
            measuredHeight = min(ceil(box.height), min(maxLinesHeight, maxHeight))
            if box.height <= min(maxLinesHeight, maxHeight) || size <= minSize {
                break
            }
            size = max(minSize, size - 1.5)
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

    // MARK: - Top

    private func topMaterial() -> UnlitMaterial {
        let w = size.width, h = depth
        guard w > 0, h > 0 else { return UnlitMaterial(color: .darkGray) }
        let boxArt = cover.flatMap { $0.isBoxArt ? $0.image : nil }
        let cardboard = package.material == .cardboard
        let reusable = !(boxArt != nil && cardboard) && (package.spineColor != nil || boxArt == nil)
        let cacheKey: NSString? = reusable
            ? "\(game.systemID.rawValue)_\(Int((w * 2).rounded()))x\(Int((h * 2).rounded()))_r\(Int((radius * 2).rounded()))" as NSString
            : nil
        if let cacheKey, let cached = Self.topMaterials.object(forKey: cacheKey) {
            return cached.material
        }
        let material = renderTexture(width: w, height: h) { ctx, bounds in
            UIColor(colors.top).setFill()
            ctx.fill(bounds)
            let inner = bounds.insetBy(dx: radius * 0.5, dy: radius * 0.5)
            ctx.saveGState()
            ctx.clip(to: inner)
            if let boxArt, cardboard {
                Self.drawScaledToFill(boxArt, in: inner, hAlign: .center, vAlign: .top, alpha: 1, ctx: ctx)
            } else if let color = package.spineColor {
                UIColor(color.color).setFill()
                ctx.fill(inner)
            } else if let boxArt, let edge = CoverEdgeColor.left(of: boxArt) {
                edge.setFill()
                ctx.fill(inner)
            } else {
                UIColor(RetroPlayTheme.systemTint(game.systemID).opacity(0.9)).setFill()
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
        if let cacheKey {
            Self.topMaterials.setObject(MaterialBox(material), forKey: cacheKey)
        }
        return material
    }

    // MARK: - Spine (Left)

    private func spineMaterial() -> UnlitMaterial {
        let totalW = depth, totalH = size.height
        guard totalW > 0, totalH > 0 else { return UnlitMaterial(color: .darkGray) }
        let boxArt = cover.flatMap { $0.isBoxArt ? $0.image : nil }
        let edge = boxArt.flatMap { CoverEdgeColor.left(of: $0) }
        let cardboard = package.material == .cardboard
        let inner = CGRect(x: 0, y: radius, width: totalW, height: max(totalH - 2 * radius, 1))
        let w = inner.width, h = inner.height
        let nameLength = CGFloat(package.spineBand.label.count) * w * 0.3 + w * 0.5
        let band = min(max(h * package.spineBand.thickness, nameLength), h * 0.3)
        let insertArt = !cardboard && boxArt != nil ? h * 0.26 : 0
        let titleLength = max(h - band - insertArt, 1)
        let artBehindTitle = cardboard && boxArt != nil
        let edgeRGB: RetailPackage.RGB? = edge.map { ui in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ui.getRed(&r, green: &g, blue: &b, alpha: &a)
            return RetailPackage.RGB(Double(r), Double(g), Double(b))
        }
        let lightTitle = artBehindTitle || package.spineTitleIsLight(edge: edgeRGB)
        let bandImage = spineBandImage(width: w, height: band)
        return renderTexture(width: totalW, height: totalH) { ctx, bounds in
            UIColor(colors.side).setFill()
            ctx.fill(bounds)
            ctx.saveGState()
            ctx.clip(to: inner)
            if let boxArt, cardboard {
                Self.drawScaledToFill(boxArt, in: inner, hAlign: .leading, vAlign: .center, alpha: 1, ctx: ctx)
            } else if let spineColor = package.spineColor {
                UIColor(spineColor.color).setFill()
                ctx.fill(inner)
            } else if let edge {
                edge.setFill()
                ctx.fill(inner)
            } else {
                Self.drawLinearGradient(
                    ctx: ctx,
                    stops: [
                        (0.0, UIColor(RetroPlayTheme.systemTint(game.systemID).opacity(0.9))),
                        (1.0, UIColor(RetroPlayTheme.systemShade(game.systemID))),
                    ],
                    start: CGPoint(x: inner.midX, y: inner.minY),
                    end: CGPoint(x: inner.midX, y: inner.maxY)
                )
            }
            bandImage?.draw(in: CGRect(x: inner.minX, y: inner.minY, width: w, height: band))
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
            let nsTitle = game.displayName as NSString
            var font = RetroPlayFont.uiFixed(baseFontSize)
            let fullWidth = nsTitle.size(withAttributes: [.font: font]).width
            if fullWidth > availW, fullWidth > 0 {
                let scaled = max(minFontSize, baseFontSize * (availW / fullWidth))
                font = RetroPlayFont.uiFixed(scaled)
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
            if let boxArt, insertArt > 0 {
                Self.drawScaledToFill(
                    boxArt,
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

    private func spineBandImage(width: CGFloat, height: CGFloat) -> UIImage? {
        let key = "\(game.systemID.rawValue)_\(Int((width * 2).rounded()))x\(Int((height * 2).rounded()))" as NSString
        if let cached = Self.spineBands.object(forKey: key) { return cached }
        let renderer = ImageRenderer(
            content: PackageBandView(band: package.spineBand, verticalLabel: true)
                .frame(width: width, height: height)
        )
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        let image = UIImage(cgImage: cg, scale: 2, orientation: .up)
        Self.spineBands.setObject(image, forKey: key)
        return image
    }

    // MARK: - CoreGraphics helpers

    private enum HAlign { case leading, center }
    private enum VAlign { case top, center }

    private static func drawScaledToFill(
        _ image: UIImage,
        in rect: CGRect,
        hAlign: HAlign,
        vAlign: VAlign,
        alpha: CGFloat,
        ctx: CGContext
    ) {
        let iw = image.size.width, ih = image.size.height
        guard iw > 0, ih > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = max(rect.width / iw, rect.height / ih)
        let drawW = iw * scale
        let drawH = ih * scale
        let x: CGFloat = hAlign == .leading ? rect.minX : rect.minX + (rect.width - drawW) * 0.5
        let y: CGFloat = vAlign == .top ? rect.minY : rect.minY + (rect.height - drawH) * 0.5
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.interpolationQuality = .medium
        image.draw(in: CGRect(x: x, y: y, width: drawW, height: drawH), blendMode: .normal, alpha: alpha)
        ctx.restoreGState()
    }

    private static func drawLinearGradient(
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

    private func renderTexture(width: Double, height: Double, draw: (CGContext, CGRect) -> Void) -> UnlitMaterial {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { ctx in
            draw(ctx.cgContext, bounds)
        }
        guard let cg = image.cgImage,
              let texture = try? TextureResource(image: cg, options: .init(semantic: .color))
        else {
            return UnlitMaterial(color: .darkGray)
        }
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        return material
    }

    private func textured(_ view: some View, width: Double, height: Double) -> UnlitMaterial {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height))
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
}

/// The colours round a box: a case's plastic, or on a cardboard box the colour of its cover's
/// edges (the art printed round it).
struct BoxEdgeColors {
    let side: Color
    let top: Color

    @MainActor
    init(system: SystemID, package: RetailPackage, cover: CoverArt?) {
        let art = cover.flatMap { $0.isBoxArt ? $0.image : nil }
        if let plastic = package.plastic {
            side = plastic.color
            top = plastic.color
        } else {
            let tint = RetroPlayTheme.systemTint(system)
            side = art.flatMap { CoverEdgeColor.left(of: $0) }.map { Color(uiColor: $0) } ?? tint
            top = art.flatMap { CoverEdgeColor.top(of: $0) }.map { Color(uiColor: $0) } ?? tint
        }
    }
}
