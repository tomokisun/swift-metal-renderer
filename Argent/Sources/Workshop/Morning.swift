import Argent
import Foundation
import simd

extension Workshop {
    /// Both subjects occupy one table, sharing the same occlusion, reflections,
    /// diffuse interreflection and exposure.
    public static func morning(
        lite: Bool = false, light: Lighting = .warm, opening: Float = 0.48, milk: Bool = true
    ) -> Composition {
        let shop = Fabricator(lite: lite)
        let fittings = Kit(shop)
        let stock = Stock(shop)
        let wood = shop.material(.walnut, [0.134, 0.068, 0.035], 0.56, wear: 0.33)
        shop.plane(.top(.zero).spin(-8), 15500, 15500, wood)
        shop.cameraBody(Frame([-162, 0, -46]).yawed(18), fittings, opening: opening)
        shop.roll(.top([-101, 0.03, 37]).spin(27), fittings, stock)
        shop.carton(Frame([-177, 19.13, 51]).yawed(-13), stock)
        shop.service(.top(.zero), milk: milk)
        shop.spoon()
        shop.beans()
        shop.napkin(at: Frame([-224, 0, -61]).yawed(-5))
        shop.stage.vapor = Vapor(center: [0, 63.5, 0], radius: 36, height: 123, extinction: 0.0071)
        if light == .window || light == .warm {
            shop.breakfastLight(sunny: light == .warm)
            shop.softbox(
                [-99, 98, 542], [-149, 53, 26], 243, 128, [3.03, 3.57, 4.39], grid: [3, 2], roll: 4, feather: 0.11)
        } else {
            shop.illuminate(light)
        }
        let view = Camera(eye: [47, 327, 464], aim: [-67, 28, 1], focalMM: 47, fStop: 10, focusMM: 553)
        return Composition(stage: shop.stage, camera: view, exposure: Exposure(ev: 0.48, iso: 100))
    }
}
