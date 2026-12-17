// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import CoreGraphics
import Foundation
import CoreText
import QuartzCore

/// The launch splash: the Streamr icon, assembled. It opens on the icon's navy sky (the launch screen
/// shows the same sky, so the hand-over is invisible); the rear play triangle slides in from the left,
/// the front one follows and settles over it, the name fades in below, and a soft glow breathes behind
/// the mark while Home loads. It zooms away into Home once Home is ready.
///
/// One layer tree for every app. The host view (tvOS `LaunchSplashView`, iOS `IOSLaunchSplashView`,
/// Mac `MacLaunchSplashView`) adds `layer` and calls `layout(in:)` from its own layout pass. The mark
/// and the name are vector paths, so they are sharp at any scale with no screen scale passed in. The
/// tree assumes a top-left origin.
///
/// Core Animation only, no display link and no SwiftUI animation: the splash is up while launch keeps
/// the main thread busiest, and these animations run in the render server, so they hold their pace
/// through it.
@MainActor
final class LaunchSplashAnimation {

    #if DEBUG
    /// `RIVULET_SPLASH=1` shows the launch splash in a debug build; `RIVULET_SPLASH=hold` keeps it up.
    /// A home-screen launch has no environment, so a debug build on a device reads the same key from
    /// its Info.plist.
    nonisolated static let isWanted = debugSetting != nil
    nonisolated static let holdsForDebug = debugSetting == "hold"
    private nonisolated static var debugSetting: String? {
        ProcessInfo.processInfo.environment["RIVULET_SPLASH"]
            ?? Bundle.main.object(forInfoDictionaryKey: "RIVULET_SPLASH") as? String
    }
    #else
    nonisolated static let isWanted = true
    nonisolated static let holdsForDebug = false
    #endif

    private enum Timing {
        /// The rear triangle slides in, then the front one, overlapping.
        static let rearDelay: CFTimeInterval = 0.05
        static let frontDelay: CFTimeInterval = 0.2
        static let slide: CFTimeInterval = 0.5
        static let nameDelay: CFTimeInterval = 0.45
        static let nameFade: CFTimeInterval = 0.4
        /// The mark is whole by then; the exit waits for it.
        static let settled = frontDelay + slide
        static let glowBreath: CFTimeInterval = 2.4
        /// Home is ready when the exit starts, so it is short.
        static let exit: CFTimeInterval = 0.25
    }

    private enum Layout {
        /// The mark's height in screen heights, capped by width for a portrait phone.
        static let markHeight: CGFloat = 0.30
        static let markMaxWidth: CGFloat = 0.6
        /// Each triangle's side, in mark heights, and how far apart their centres sit.
        static let triangle: CGFloat = 1.0
        static let offset: CGFloat = 0.40
        /// How far each triangle travels in, in mark heights.
        static let travel: CGFloat = 0.35
        static let nameHeight: CGFloat = 0.30
        static let nameGap: CGFloat = 0.32
        static let glowSize: CGFloat = 2.6
        static let exitScale: CGFloat = 1.12
    }

    private enum Palette {
        static let skyTop = CGColor(srgbRed: 0x10 / 255, green: 0x29 / 255, blue: 0x5E / 255, alpha: 1)
        static let skyBottom = CGColor(srgbRed: 0x05 / 255, green: 0x0B / 255, blue: 0x1C / 255, alpha: 1)
        static let rear = CGColor(srgbRed: 0x2F / 255, green: 0x6F / 255, blue: 0xE0 / 255, alpha: 1)
        static let front = CGColor(srgbRed: 0x6C / 255, green: 0xC4 / 255, blue: 0xFF / 255, alpha: 0.92)
        static let glow = CGColor(srgbRed: 0x2E / 255, green: 0x7B / 255, blue: 0xFF / 255, alpha: 0.4)
        static let clearGlow = CGColor(srgbRed: 0x2E / 255, green: 0x7B / 255, blue: 0xFF / 255, alpha: 0)
        static let name = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95)
    }

    /// The root of the splash; its sky fades with it, so Home shows through the exit.
    let layer = CALayer()
    private let sky = CAGradientLayer()
    /// The mark, glow and name, so the exit zooms them as one.
    private let logo = CALayer()
    private let glow = CAGradientLayer()
    private let rear = CAShapeLayer()
    private let front = CAShapeLayer()
    private let name = CAShapeLayer()
    private let reduceMotion: Bool

    private var laidOutSize: CGSize = .zero
    private var startedAt: CFTimeInterval?
    private var isFinishing = false

    /// - Parameters:
    ///   - river, sky: unused since the Streamr mark is drawn as paths; kept so the hosts stay as they were.
    ///   - screenBlend: unused, for the same reason.
    ///   - reduceMotion: fades the mark in instead of sliding it, and holds the glow still.
    ///   - arrivals: unused; the arrival map only fed the old R draw.
    init(river riverImage: CGImage?, sky skyImage: CGImage?, screenBlend: Any?, reduceMotion: Bool,
         arrivals: Data? = nil) {
        self.reduceMotion = reduceMotion
        layer.backgroundColor = Palette.skyBottom
        sky.colors = [Palette.skyTop, Palette.skyBottom]
        sky.startPoint = CGPoint(x: 0.5, y: 0)
        sky.endPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(sky)
        glow.type = .radial
        glow.colors = [Palette.glow, Palette.clearGlow]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        rear.fillColor = Palette.rear
        front.fillColor = Palette.front
        name.fillColor = Palette.name
        for part in [glow, rear, front, name] as [CALayer] {
            part.opacity = 0
            logo.addSublayer(part)
        }
        layer.addSublayer(logo)
    }

    // MARK: - Layout

    func layout(in bounds: CGRect) {
        let local = CGRect(origin: .zero, size: bounds.size)
        guard local.width > 0, local.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        sky.frame = local
        logo.frame = local

        let markWidthPerHeight = Layout.triangle * 0.87 + Layout.offset + 0.16
        let height = min(local.height * Layout.markHeight,
                         local.width * Layout.markMaxWidth / markWidthPerHeight)
        let side = height * Layout.triangle
        let centre = CGPoint(x: local.midX, y: local.midY - height * 0.25)
        for (shape, dx) in [(rear, -height * Layout.offset / 2), (front, height * Layout.offset / 2)] {
            shape.frame = local
            shape.path = Self.roundedPlay(centre: CGPoint(x: centre.x + dx, y: centre.y), side: side)
        }
        let glowSide = height * Layout.glowSize
        glow.frame = CGRect(x: centre.x - glowSide / 2, y: centre.y - glowSide / 2, width: glowSide, height: glowSide)

        name.frame = local
        if let path = Self.namePath(height: height * Layout.nameHeight) {
            let box = path.boundingBoxOfPath
            let top = centre.y + side / 2 + height * Layout.nameGap
            var move = CGAffineTransform(translationX: local.midX - box.midX, y: top - box.minY)
            name.path = path.copy(using: &move)
        }
        CATransaction.commit()

        if laidOutSize == .zero { start() }
        laidOutSize = local.size
    }

    /// A play triangle with rounded corners, pointing right, top-left origin.
    static func roundedPlay(centre: CGPoint, side: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let x0 = centre.x - 0.29 * side
        path.move(to: CGPoint(x: x0, y: centre.y - side / 2))
        path.addLine(to: CGPoint(x: x0 + 0.87 * side, y: centre.y))
        path.addLine(to: CGPoint(x: x0, y: centre.y + side / 2))
        path.closeSubpath()
        return path.copy(strokingWithWidth: side * 0.16, lineCap: .round, lineJoin: .round, miterLimit: 10)
            .union(path)
    }

    /// "Streamr" as one path, `height` tall at its cap height, flipped for a top-left origin.
    static func namePath(height: CGFloat) -> CGPath? {
        let font = CTFontCreateWithName("AvenirNext-DemiBold" as CFString, 100, nil)
        let scale = height / max(CTFontGetCapHeight(font), 1)
        let text = NSAttributedString(string: "Streamr", attributes: [kCTFontAttributeName as NSAttributedString.Key: font,
                                                                   kCTKernAttributeName as NSAttributedString.Key: 2])
        let line = CTLineCreateWithAttributedString(text)
        let path = CGMutablePath()
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for index in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(font, glyphs[index], nil) else { continue }
                let place = CGAffineTransform(scaleX: scale, y: -scale)
                    .translatedBy(x: positions[index].x, y: positions[index].y)
                path.addPath(glyph, transform: place)
            }
        }
        return path.isEmpty ? nil : path
    }

    // MARK: - Entrance and loop

    private func start() {
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        startedAt = now
        let travel = logo.bounds.height * Layout.markHeight * Layout.travel
        enter(rear, at: now + Timing.rearDelay, from: reduceMotion ? 0 : -travel, duration: Timing.slide)
        enter(front, at: now + Timing.frontDelay, from: reduceMotion ? 0 : -travel * 1.6, duration: Timing.slide)
        enter(name, at: now + Timing.nameDelay, from: 0, duration: Timing.nameFade)
        enter(glow, at: now + Timing.rearDelay, from: 0, duration: Timing.settled)
        guard !reduceMotion else { return }
        let breath = CABasicAnimation(keyPath: "opacity")
        breath.fromValue = 1
        breath.toValue = 0.55
        breath.duration = Timing.glowBreath / 2
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.beginTime = now + Timing.settled
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breath.isRemovedOnCompletion = false
        glow.add(breath, forKey: "breath")
    }

    /// Fades a part in at `time`, sliding it `from` points to its place.
    private func enter(_ part: CALayer, at time: CFTimeInterval, from dx: CGFloat, duration: CFTimeInterval) {
        part.opacity = 1
        let fadeIn = fade(from: 0, to: 1, duration: duration * 0.7)
        var animations: [CAAnimation] = [fadeIn]
        if dx != 0 {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = dx
            slide.toValue = 0
            slide.duration = duration
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
            animations.append(slide)
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.beginTime = time
        group.fillMode = .backwards
        part.add(group, forKey: "enter")
    }

    // MARK: - Arrival map

    /// `LaunchRiverArrivals.bin` from the app bundle (written by `tools/launch-splash`).
    static var bundledArrivals: Data? {
        Bundle.main.url(forResource: "LaunchRiverArrivals", withExtension: "bin").flatMap { try? Data(contentsOf: $0) }
    }

    /// Cuts the arrival map into `count` slices by when the line reaches them, in one pass over the map.
    /// Slice k fades from opaque to clear across its own range (so its edge follows the ribbon, smooth
    /// rather than stepped in map pixels) and is opaque over the range before it, which the next slice in
    /// turn covers fully once the line reaches it: neighbours overlap and no seam shows. 255 (reached by
    /// nothing) is left to `restOfArt`. Boxes are in map pixels, top-left origin.
    static func slices(of map: Data, count: Int)
        -> (size: CGSize, slices: [(image: CGImage, box: CGRect, arrival: CGFloat)])? {
        let bytes = [UInt8](map)
        guard bytes.count > 4, count > 0 else { return nil }
        let width = Int(bytes[0]) | Int(bytes[1]) << 8, height = Int(bytes[2]) | Int(bytes[3]) << 8
        guard width > 0, height > 0, bytes.count == 4 + width * height,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let values = bytes[4...]
        let span = 255 / Double(count)
        func owner(_ value: UInt8) -> Int { min(Int(Double(value) / span), count - 1) }

        var boxes = Array(repeating: (minX: Int.max, minY: Int.max, maxX: -1, maxY: -1), count: count)
        for y in 0..<height {
            for x in 0..<width {
                let value = values[4 + y * width + x]
                guard value < 255 else { continue }
                let k = owner(value)
                for slice in k...min(k + 1, count - 1) {
                    boxes[slice].minX = min(boxes[slice].minX, x); boxes[slice].maxX = max(boxes[slice].maxX, x)
                    boxes[slice].minY = min(boxes[slice].minY, y); boxes[slice].maxY = max(boxes[slice].maxY, y)
                }
            }
        }
        // One pixel of margin, so the scaled-up edge fades out inside the box.
        let frames = boxes.map { box -> (x: Int, y: Int, w: Int, h: Int)? in
            guard box.maxX >= box.minX else { return nil }
            let x = max(box.minX - 1, 0), y = max(box.minY - 1, 0)
            return (x, y, min(box.maxX + 1, width - 1) - x + 1, min(box.maxY + 1, height - 1) - y + 1)
        }
        // White, premultiplied: a mask reads only the alpha.
        var pixels = frames.map { frame in [UInt8](repeating: 0, count: frame.map { $0.w * $0.h * 4 } ?? 0) }
        for y in 0..<height {
            for x in 0..<width {
                let value = values[4 + y * width + x]
                guard value < 255 else { continue }
                let k = owner(value)
                // Opaque at the start of its own range, clear at its end; opaque in its successor's image.
                func paint(_ slice: Int, _ alpha: Double) {
                    guard slice < count, let frame = frames[slice] else { return }
                    let at = ((y - frame.y) * frame.w + (x - frame.x)) * 4
                    let level = UInt8(max(0, min(255, (alpha * 255).rounded())))
                    if level > pixels[slice][at + 3] {
                        pixels[slice][at] = level; pixels[slice][at + 1] = level
                        pixels[slice][at + 2] = level; pixels[slice][at + 3] = level
                    }
                }
                paint(k, 1 - (Double(value) - Double(k) * span) / span)
                paint(k + 1, 1)
            }
        }
        var result: [(image: CGImage, box: CGRect, arrival: CGFloat)] = []
        for slice in 0..<count {
            guard let frame = frames[slice] else { continue }
            let image = pixels[slice].withUnsafeMutableBytes { buffer -> CGImage? in
                CGContext(data: buffer.baseAddress, width: frame.w, height: frame.h, bitsPerComponent: 8,
                          bytesPerRow: frame.w * 4, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
            }
            guard let image else { continue }
            result.append((image, CGRect(x: frame.x, y: frame.y, width: frame.w, height: frame.h),
                           CGFloat(slice) / CGFloat(count)))
        }
        return (CGSize(width: width, height: height), result)
    }

    // MARK: - Exit

    /// Plays the exit, then calls `completion`. A mark still sliding in settles first, so it is whole
    /// when it zooms away; that is at most the entrance's own length, and only on a launch that was ready
    /// that fast.
    func finish(completion: @escaping () -> Void) {
        guard !isFinishing else { return }
        isFinishing = true
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let begin = max(now, (startedAt ?? now) + (reduceMotion ? 0 : Timing.settled))
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        if !reduceMotion {
            let zoom = CABasicAnimation(keyPath: "transform.scale")
            zoom.fromValue = 1
            zoom.toValue = Layout.exitScale
            zoom.duration = Timing.exit
            zoom.beginTime = begin
            zoom.fillMode = .both
            zoom.isRemovedOnCompletion = false
            zoom.timingFunction = CAMediaTimingFunction(name: .easeIn)
            logo.add(zoom, forKey: "exit")
        }
        let fadeOut = fade(from: 1, to: 0, duration: Timing.exit)
        fadeOut.beginTime = begin
        fadeOut.fillMode = .both
        layer.add(fadeOut, forKey: "exit")
        layer.opacity = 0
        CATransaction.commit()
    }

    private func fade(from: Float, to: Float, duration: CFTimeInterval) -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = duration
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return fade
    }
}

/// The splash's stars, shared with the tvOS setup landing's sky (`WelcomeGlowView`).
@MainActor
enum SplashStar {
    /// A hot core that falls off quickly, with no wide halo. Drawn at 48 px for any star up to 24 pt.
    static let image: CGImage? = {
        let side = 48
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let colors = [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                      CGColor(srgbRed: 1, green: 0.98, blue: 0.92, alpha: 0.55),
                      CGColor(srgbRed: 1, green: 0.98, blue: 0.92, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.45, 1]) else { return nil }
        let center = CGPoint(x: CGFloat(side) / 2, y: CGFloat(side) / 2)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: CGFloat(side) / 2, options: [])
        return context.makeImage()
    }()

    /// A star's slow, endless twinkle, out of step with the others.
    static func addTwinkle(to star: CALayer) {
        let twinkle = CABasicAnimation(keyPath: "opacity")
        twinkle.fromValue = Float.random(in: 0.1...0.3)
        twinkle.toValue = 1
        twinkle.duration = .random(in: 1.4...4)
        twinkle.autoreverses = true
        twinkle.repeatCount = .infinity
        twinkle.beginTime = CACurrentMediaTime() + .random(in: 0...4)
        twinkle.fillMode = .backwards
        twinkle.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        twinkle.isRemovedOnCompletion = false
        star.add(twinkle, forKey: "twinkle")
    }
}
