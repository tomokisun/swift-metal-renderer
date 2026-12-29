//! Standalone reference. Used only for validation, never linked into the Swift package.
use rapier_reference::measure;
use rapier3d_f64::prelude::*;

fn setup(dt: f64, gravity: f64) -> PhysicsWorld {
    let mut w = PhysicsWorld::default();
    w.gravity = Vector::new(0.0, -gravity, 0.0);
    w.integration_parameters.dt = dt;
    w
}

fn ball(w: &mut PhysicsWorld, y: f64, vy: f64) -> RigidBodyHandle {
    w.insert(
        RigidBodyBuilder::dynamic()
            .translation(Vector::new(0.0, y, 0.0))
            .linvel(Vector::new(0.0, vy, 0.0))
            .can_sleep(false)
            .ccd_enabled(true),
        ColliderBuilder::ball(0.1)
            .mass(1.0)
            .friction(0.0)
            .restitution(0.9),
    )
    .0
}

fn main() {
    let mut w = setup(1.0 / 120.0, 9.81);
    let id = ball(&mut w, 10., 0.);
    for _ in 0..120 {
        w.step();
    }
    println!(
        "freefall_error_m {:.12}",
        (w.bodies[id].translation().y - (10. - 4.905)).abs()
    );
    for substeps in [1, 4] {
        let mut w = setup(1.0 / 60.0, 0.);
        w.integration_parameters.max_ccd_substeps = substeps;
        w.insert(
            RigidBodyBuilder::fixed().translation(Vector::new(0., -0.01, 0.)),
            ColliderBuilder::cuboid(10., 0.01, 10.)
                .friction(0.)
                .restitution(0.9),
        );
        let id = ball(&mut w, 1.2, -180.);
        w.step();
        println!(
            "ccd_{}_y_vy {:.9} {:.9}",
            substeps,
            w.bodies[id].translation().y,
            w.bodies[id].linvel().y
        );
    }
    for (fixture, name) in [
        "stack_10x1_vertical_lateral_us",
        "stack_4x64_vertical_lateral_us",
        "stack_6x12_vertical_lateral_us",
        "stack_5x12_vertical_lateral_us",
        "oblique_height_speed_us",
    ]
    .iter()
    .enumerate()
    {
        for _ in 0..5 {
            let s = measure(fixture as i32);
            println!(
                "{} {:.9} {:.9} {:.3}",
                name, s.height, s.secondary, s.microseconds
            );
        }
    }
}
