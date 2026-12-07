// Copyright (c) 2026 SHTM
// SPDX-License-Identifier: MIT

import CoreGraphics
import QuartzCore

struct TabThumbMotion {
    struct Target: Equatable {
        var center: CGFloat
        var size: CGSize
        var active: Bool
    }

    struct Frame {
        var rect: CGRect
        var lift: CGFloat
        var radius: CGFloat
        var contentScale: CGFloat
    }

    static let tapResponse = 0.521
    static let tapDamping = 0.739
    private static let restingInset: CGFloat = 4
    private static let liftedGrowth: CGFloat = 16
    private static let liftedOverhang: CGFloat = 8

    private struct Tap {
        let start: CFTimeInterval
        let from: CGFloat

        // iPhone Air 24A446 tap, with the platter transform removed. Time is
        // relative to touch-up. The last component is the lens material lift.
        static let samples: [(CFTimeInterval, SIMD4<Double>)] = [
            (0, SIMD4(0, 0, 0, 0)),
            (0.030, SIMD4(0.0861, 4.27, 1.60, 0.180)),
            (0.063, SIMD4(0.1797, 8.34, 2.51, 0.333)),
            (0.096, SIMD4(0.3924, 15.23, 3.79, 0.601)),
            (0.130, SIMD4(0.5764, 15.53, 7.43, 0.780)),
            (0.196, SIMD4(0.8198, 18.63, 8.15, 0.941)),
            (0.230, SIMD4(0.9205, 18.44, 10.56, 0.979)),
            (0.259, SIMD4(0.9632, 13.08, 10.91, 0.911)),
            (0.288, SIMD4(0.9935, 5.98, 9.80, 0.761)),
            (0.338, SIMD4(1.0222, -3.04, 8.60, 0.491)),
            (0.430, SIMD4(1.0330, -8.49, 8.19, 0.179)),
            (0.497, SIMD4(1.0276, -7.70, 6.82, 0.079)),
            (0.597, SIMD4(1.0126, -4.01, 3.79, 0.021)),
            (0.663, SIMD4(1.0053, -1.67, 1.64, 0.009)),
            (0.763, SIMD4(1, 0, 0, 0))
        ]

        func sample(at time: CFTimeInterval) -> SIMD4<Double> {
            sampledTabCurve(Self.samples, at: time - start)
        }

        func center(at time: CFTimeInterval, to: CGFloat) -> CGFloat {
            from + (to - from) * sample(at: time).x
        }
    }

    private var position = GlassFlex.Spring()
    private var width = GlassFlex.Spring()
    private var height = GlassFlex.Spring()
    private var transition = GlassFlex.Spring()
    private var fastSpeed = GlassFlex.Spring()
    private var slowSpeed = GlassFlex.Spring()
    private var target: Target?
    private var lifted = false
    private var phaseChange: CFTimeInterval?
    private var lastSample: CFTimeInterval = 0
    private var tap: Tap?
    private var contentLift = TabThumbContentLift()

    static func trackingCenter(finger: CGFloat, start: CGFloat, slot: CGFloat,
                               first: CGFloat, last: CGFloat) -> CGFloat {
        let travel = min(1, abs(finger - start) / 204)
        let grab = (slot - start) * (0.525 + 1.104 * travel)
        let centerOutset = liftedOverhang + restingInset - liftedGrowth / 2
        return min(last + centerOutset, max(first - centerOutset, finger + grab))
    }

    mutating func updateContact(_ isDown: Bool, at time: CFTimeInterval, reduceMotion: Bool) {
        if reduceMotion {
            contentLift = TabThumbContentLift()
        } else {
            contentLift.update(isDown, at: time)
        }
    }

    mutating func update(_ next: Target, at time: CFTimeInterval, reduceMotion: Bool) {
        guard next != target else { return }
        guard let previous = target, !reduceMotion, next.size == previous.size else {
            reset(next, at: time)
            return
        }
        advance(to: time)
        let currentCenter = tap?.center(at: time, to: previous.center) ?? CGFloat(position.sample(at: time).value.z)
        if tap != nil {
            // Carry the displayed center into a new gesture that interrupts a tap.
            position = GlassFlex.Spring()
            position.retarget(SIMD4(0, 0, currentCenter, 0), at: time - 6,
                              response: Self.tapResponse, damping: Self.tapDamping)
            tap = nil
        }
        target = next

        // Timings fitted to the floating tab lens presentation on 24A446.
        if next.active {
            position.retarget(SIMD4(0, 0, next.center, 0), at: time, response: 0.350, damping: 0.758)
            if !previous.active { phaseChange = lifted ? nil : time + 0.04 }
        } else if previous.active && lifted {
            phaseChange = time + 0.05
        } else if !lifted {
            phaseChange = nil
            if next.center != currentCenter {
                tap = Tap(start: time, from: currentCenter)
                position = GlassFlex.Spring()
                position.retarget(SIMD4(0, 0, next.center, 0), at: time - 6,
                                  response: Self.tapResponse, damping: Self.tapDamping)
            }
        }
    }

    mutating func reset(_ next: Target, at time: CFTimeInterval) {
        self = Self()
        target = next
        lastSample = time
        let initial = time - 6
        position.retarget(SIMD4(0, 0, next.center, 0), at: initial, response: 0.409, damping: 0.839)
        setLifted(next.active, at: initial)
    }

    func isAnimating(at time: CFTimeInterval) -> Bool {
        tap.map { time - $0.start < 0.763 } == true || contentLift.isAnimating(at: time) ||
            phaseChange != nil || position.isMoving(at: time) || width.isMoving(at: time) ||
            height.isMoving(at: time) || transition.isMoving(at: time) ||
            abs(aspect(at: time)) > 0.02
    }

    mutating func frame(at time: CFTimeInterval, centerY: CGFloat, reduceMotion: Bool,
                        barBounds: CGRect? = nil) -> Frame? {
        guard let target else { return nil }
        advance(to: time)
        let moving = isAnimating(at: time)
        let tapping = tap?.sample(at: time)
        let center = tap?.center(at: time, to: target.center)
            ?? (moving ? position.sample(at: time).value.z : target.center)
        let lift = tapping?.w
            ?? (moving ? min(1, max(0, transition.sample(at: time).value.x)) : (target.active ? 1.0 : 0))
        let stretch = moving ? aspect(at: time) * lift : 0
        let dx = tapping?.y ?? (moving ? width.sample(at: time).value.x : (lifted ? Self.liftedGrowth : 0))
        let dy = tapping?.z ?? (moving ? height.sample(at: time).value.x : (lifted ? Self.liftedGrowth : 0))
        let w = max(1, target.size.width + (reduceMotion ? 0 : dx + stretch))
        let h = max(1, target.size.height + (reduceMotion ? 0 : dy - 1.22 * stretch))
        let tapY: CGFloat = tap.map { sampledTabCurve(Self.tapVerticalTravel, at: time - $0.start) } ?? 0
        let y = centerY + tapY - (reduceMotion ? 0 : 0.54 * lift * min(1, abs(stretch) / 8))
        var rect = CGRect(x: center - w / 2, y: y - h / 2, width: w, height: h)
        if let barBounds {
            // Limit the shape in platter coordinates so the overhang follows its transform.
            let limits = barBounds.insetBy(dx: -Self.liftedOverhang * lift, dy: 0)
            rect.size.width = min(rect.width, limits.width)
            rect.origin.x = min(limits.maxX - rect.width, max(limits.minX, center - rect.width / 2))
        }
        let radius = min(rect.width / 2, rect.height / 2, target.size.height / 2 + 8 * lift)
        return Frame(rect: rect, lift: lift, radius: radius, contentScale: 1 + contentLift.amount(at: time))
    }

    private static let tapVerticalTravel: [(CFTimeInterval, Double)] = [
        (0, 0), (0.030, 1.08), (0.063, 1.83), (0.096, 2.76), (0.130, 3.08),
        (0.196, 2.31), (0.230, 1.74), (0.288, 0.82), (0.338, 0.35), (0.463, 0)
    ]

    private mutating func advance(to time: CFTimeInterval) {
        if let tap, time - tap.start >= 0.763 { self.tap = nil }
        if let phaseChange, let target, time >= phaseChange {
            sampleSpeed(until: phaseChange)
            self.phaseChange = nil
            setLifted(target.active, at: phaseChange)
            if !target.active {
                position.retarget(SIMD4(0, 0, target.center, 0), at: phaseChange,
                                  response: 0.316, damping: 0.960)
            }
        }
        sampleSpeed(until: time)
    }

    private mutating func setLifted(_ lift: Bool, at time: CFTimeInterval) {
        lifted = lift
        width.retarget(SIMD4(lift ? Self.liftedGrowth : 0, 0, 0, 0), at: time,
                       response: lift ? 0.375 : 0.253, damping: lift ? 0.681 : 1)
        height.retarget(SIMD4(lift ? Self.liftedGrowth : 0, 0, 0, 0), at: time,
                        response: lift ? 0.275 : 0.284, damping: lift ? 1 : 0.686)
        transition.retarget(SIMD4(lift ? 1 : 0, 0, 0, 0), at: time,
                            response: lift ? 0.293 : 0.374, damping: lift ? 0.928 : 1)
    }

    private mutating func sampleSpeed(until time: CFTimeInterval) {
        guard lastSample < time else { return }
        if !lifted {
            fastSpeed.retarget(.zero, at: lastSample, response: 0.360, damping: 1)
            slowSpeed.retarget(.zero, at: lastSample, response: 0.770, damping: 1)
            lastSample = time
            return
        }
        lastSample = max(lastSample, time - 0.8)
        while lastSample < time {
            let next = min(time, lastSample + 1.0 / 240)
            let speed = abs(position.sample(at: (lastSample + next) * 0.5).velocity.z)
            let input = SIMD4(speed, 0, 0, 0)
            fastSpeed.retarget(input, at: lastSample, response: 0.360, damping: 1)
            slowSpeed.retarget(input, at: lastSample, response: 0.770, damping: 1)
            lastSample = next
        }
    }

    private func aspect(at time: CFTimeInterval) -> Double {
        // The slower response outlasts the quick one, reversing stretch as the finger slows.
        let speedDelta = fastSpeed.sample(at: time).value.x - 0.955 * slowSpeed.sample(at: time).value.x
        return min(18, max(-14, 0.0597 * speedDelta))
    }
}

private func sampledTabCurve<Value>(
    _ samples: [(CFTimeInterval, Value)], at time: CFTimeInterval,
    interpolate: (Value, Value, Double) -> Value
) -> Value {
    guard let index = samples.indices.dropFirst().first(where: { time < samples[$0].0 }) else {
        return samples[samples.count - 1].1
    }
    let (t0, first) = samples[index - 1]
    let (t1, second) = samples[index]
    return interpolate(first, second, max(0, (time - t0) / (t1 - t0)))
}

private func sampledTabCurve(_ samples: [(CFTimeInterval, SIMD4<Double>)],
                             at time: CFTimeInterval) -> SIMD4<Double> {
    sampledTabCurve(samples, at: time) { $0 + ($1 - $0) * $2 }
}

private func sampledTabCurve(_ samples: [(CFTimeInterval, Double)], at time: CFTimeInterval) -> Double {
    sampledTabCurve(samples, at: time) { $0 + ($1 - $0) * $2 }
}

private struct TabThumbContentLift {
    // The selected-content tab buttons' presentation transforms on iPhone Air (24A446).
    private static let press: [(CFTimeInterval, Double)] = [
        (0, 0), (0.030, 0), (0.046, 0.0071), (0.063, 0.0278),
        (0.080, 0.0522), (0.113, 0.0754), (0.130, 0.0954), (0.163, 0.1243),
        (0.196, 0.1412), (0.230, 0.1504), (0.263, 0.1552), (0.280, 0.16)
    ]
    private static let release: [(CFTimeInterval, Double)] = [
        (0, 0), (0.030, 0), (0.046, 0.0028), (0.063, 0.0204), (0.080, 0.0444),
        (0.109, 0.0845), (0.121, 0.0986), (0.146, 0.1206), (0.171, 0.1354),
        (0.200, 0.1462), (0.234, 0.1530), (0.251, 0.1551), (0.267, 0.16)
    ]
    private static let heldAmount = 0.16
    private var isDown = false
    private var start: CFTimeInterval?
    private var from: CGFloat = 0

    mutating func update(_ down: Bool, at time: CFTimeInterval) {
        guard isDown != down else { return }
        from = amount(at: time)
        start = !down && from == 0 ? nil : time
        isDown = down
    }

    func amount(at time: CFTimeInterval) -> CGFloat {
        guard let start else { return 0 }
        let elapsed = time - start
        let curve = isDown ? Self.press : Self.release
        let progress = sampledTabCurve(curve, at: elapsed) / Self.heldAmount
        return from + ((isDown ? Self.heldAmount : 0) - from) * progress
    }

    func isAnimating(at time: CFTimeInterval) -> Bool {
        guard let start, let end = (isDown ? Self.press : Self.release).last?.0 else { return false }
        return time - start < end
    }
}

struct TabPlatterMotion {
    struct Frame {
        var scale = CGSize(width: 1, height: 1)
        var offset = CGPoint.zero
        var press: CGFloat = 0

        func transform(_ rect: CGRect, around center: CGPoint) -> CGRect {
            CGRect(x: center.x + (rect.minX - center.x) * scale.width + offset.x,
                   y: center.y + (rect.minY - center.y) * scale.height + offset.y,
                   width: rect.width * scale.width, height: rect.height * scale.height)
        }
    }

    private enum Phase {
        case idle, pressing(CFTimeInterval), releasing(CFTimeInterval), tapping(CFTimeInterval)
    }

    // Geometry fits and short-touch samples from native-platter-touch.tsv (24A446).
    private static let heldScale = 0.0374
    private static let tapScale: [(CFTimeInterval, Double)] = [
        (0, 0), (0.030, 0.00537), (0.063, 0.00934), (0.096, 0.01217),
        (0.130, 0.01070), (0.163, 0.00743), (0.196, 0.00404), (0.230, 0.00140),
        (0.259, 0), (0.288, 0), (0.313, -0.00115), (0.338, -0.00101), (0.363, 0)
    ]
    private var phase = Phase.idle
    private var scale = GlassFlex.Spring()
    private var x = GlassFlex.Spring()
    private var y = GlassFlex.Spring()

    mutating func update(contact: CGPoint?, selectedNewTab: Bool, at time: CFTimeInterval,
                         reduceMotion: Bool) {
        if reduceMotion {
            self = Self()
            return
        }
        advance(to: time)
        if let contact {
            if case .pressing = phase {} else { phase = .pressing(time + 0.05) }
            // The measured screen-space travel is roughly one percent of finger travel.
            let dx = min(231, max(-231, contact.x))
            let dy = min(107, max(-107, contact.y))
            x.retarget(SIMD4(-0.000020 * abs(dx), 0, 0.0111 * dx, 0),
                       at: time, response: 0.418, damping: 0.615)
            y.retarget(SIMD4(0, 0.000040 * abs(dy), 0, 0.00622 * dy),
                       at: time, response: 0.411, damping: 0.515)
        } else {
            switch phase {
            case .pressing(let onset):
                phase = time < onset && scale.sample(at: time).value.x == 0
                    ? .tapping(time) : .releasing(time + 0.054)
            case .idle, .tapping:
                if selectedNewTab { phase = .tapping(time) }
            case .releasing:
                break
            }
        }
    }

    mutating func frame(at time: CFTimeInterval) -> Frame {
        advance(to: time)
        if case .idle = phase, !isAnimating(at: time) { return Frame() }
        let stretch = x.sample(at: time).value + y.sample(at: time).value
        let amount: CGFloat
        if case .tapping(let start) = phase {
            amount = sampledTabCurve(Self.tapScale, at: time - start)
        } else {
            amount = scale.sample(at: time).value.x
        }
        return Frame(scale: CGSize(width: 1 + amount + stretch.x, height: 1 + amount + stretch.y),
                     offset: CGPoint(x: stretch.z, y: stretch.w),
                     press: min(1, max(0, amount / Self.heldScale)))
    }

    func isAnimating(at time: CFTimeInterval) -> Bool {
        switch phase {
        case .pressing(let start), .releasing(let start):
            if time < start { return true }
        case .tapping(let start):
            if time - start < 0.363 { return true }
        case .idle:
            break
        }
        return scale.isMoving(at: time) || x.isMoving(at: time) || y.isMoving(at: time)
    }

    private mutating func advance(to time: CFTimeInterval) {
        switch phase {
        case .pressing(let start) where time >= start:
            scale.retarget(SIMD4(Self.heldScale, 0, 0, 0), at: start, response: 0.334, damping: 0.604)
        case .releasing(let start) where time >= start:
            scale.retarget(.zero, at: start, response: 0.328, damping: 0.61)
            x.retarget(.zero, at: start, response: 0.328, damping: 0.61)
            y.retarget(.zero, at: start, response: 0.328, damping: 0.61)
            phase = .idle
        case .tapping(let start) where time - start >= 0.363:
            phase = .idle
        default:
            break
        }
    }
}
