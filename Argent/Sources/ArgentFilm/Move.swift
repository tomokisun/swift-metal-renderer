import Argent
import Foundation
import Workshop
import simd

/// A physical dolly in millimeters. All shutter poses are evaluated in continuous time.
struct Move {
    let take: Shoot
    let lighting: Lighting
    let frames: Int
    let paths: Int
    let entry, exit: Camera
    let movement: Float
    let ev: Float
    let bend: Float
    let focusStart, focusEnd: Float

    init(
        _ scene: Shoot, _ light: Lighting, _ count: Int, _ spp: Int, _ mm: Float, _ stop: Float,
        _ a: Point, _ b: Point, _ u: Point, _ v: Point, focus: Pair, ev: Float, shake: Float = 0.25,
        curve: Float = 0, roll: Float = 0
    ) {
        take = scene; lighting = light; frames = count; paths = spp; movement = shake
        var first = Camera(eye: a, aim: u, focalMM: mm, fStop: stop, focusMM: focus.x)
        var last = Camera(eye: b, aim: v, focalMM: mm, fStop: stop, focusMM: focus.y)
        if scene == .night {
            first.objective = .standard
            last.objective = .standard
        }
        first.rollDegrees = roll
        last.rollDegrees = roll
        entry = first; exit = last; self.ev = ev
        focusStart = focus.x; focusEnd = focus.y
        bend = curve
    }

    func camera(frame: Float) -> Camera {
        let seconds = frame / 24
        let phase = max(0, min(1, frame / Float(frames)))
        func ease(_ x: Float) -> Float { x * x * x * (x * (6 * x - 15) + 10) }
        let progress = 0.59 * ease(phase) + 0.41 * phase
        var view = entry
        view.eye += progress * (exit.eye - entry.eye)
        view.aim += progress * (exit.aim - entry.aim)
        view.eye += entry.right * bend * sin(π * phase)
        let focus = ease(max(0, min(1, (phase - 0.13) / 0.72)))
        view.focusMM = 1 / ((1 - focus) / focusStart + focus / focusEnd)
        let x = 0.57 * sin(3.17 * seconds) + 0.109 * sin(10.7 * seconds)
        let y = 0.88 * sin(2.81 * seconds + 2.38) + 0.182 * cos(9.87 * seconds)
        let shift = view.right * x + cross(view.right, view.forward) * y
        view.eye += shift * movement
        view.aim += shift * movement * 0.43
        view.rollDegrees += movement * 0.095 * sin(2.96 * seconds + 0.18)
        return view
    }

    static let evening: [Move] = [
        Move(
            .night, .dusk, 120, 960, 57, 4.2,
            [177, 82, 421], [46, 78, 389], [1, 48, 15], [4, 46, 15],
            focus: [409, 384], ev: 1.11, shake: 0.21, curve: -3.2, roll: -1.8)
    ]

    static let story: [Move] = [
        Move(
            .porcelain, .warm, 84, 384, 47, 8.0,
            [171, 309, 385], [137, 284, 369], [4, 31, 11], [8, 30, 0],
            focus: [460, 422], ev: 0.32, shake: 0.31, curve: 3.5),
        Move(
            .crema, .window, 60, 264, 67, 5.6,
            [-31, 248, 184], [17, 238, 179], [-10, 59, 3], [2, 62, -3],
            focus: [251, 245], ev: 0.55, shake: 0.14, curve: 1, roll: -7),
        Move(
            .desk, .window, 72, 288, 60, 5.6,
            [141, 114, 305], [124, 127, 303], [61, 16, 23], [31, 31, 24],
            focus: [286, 277], ev: 0.28, shake: 0.2),
        Move(
            .mechanism, .cool, 72, 288, 60, 8.0,
            [-81, 232, 105], [-52, 215, 94], [-27, 79, -7], [-19, 78, -4],
            focus: [190, 169], ev: 0.36, shake: 0.1, curve: 3.8, roll: 9),
        Move(
            .front, .window, 72, 544, 69, 10,
            [65, 95, 197], [14, 74, 204], [0, 47, 59], [4, 46, 58],
            focus: [159, 149], ev: 0.6, shake: 0.11, curve: -5),
        Move(
            .rangefinder, .dusk, 60, 320, 39, 8,
            [-109, 135, 283], [-135, 145, 291], [-1, 39, 21], [1, 34, 21],
            focus: [268, 304], ev: 1.24, shake: 0.28, curve: 1.8),
        Move(
            .desk, .window, 96, 320, 48, 10.5,
            [122, 158, 371], [173, 191, 404], [4, 36, 20], [4, 33, 21],
            focus: [379, 419], ev: 0.38, shake: 0.15, curve: -3.5),
        Move(
            .morning, .warm, 108, 384, 49, 7.1,
            [32, 294, 429], [-6, 364, 516], [-84, 36, -12], [-64, 28, 3],
            focus: [543, 598], ev: 0.47, shake: 0.17, curve: -4),
    ]
}
private let π = Float.pi
