//! Standalone reference. Used only for validation, never linked into the Swift package.
use rapier3d_f64::prelude::*;
use std::time::Instant;

fn setup(dt: f64, gravity: f64) -> PhysicsWorld {
    let mut w = PhysicsWorld::default();
    w.gravity = Vector::new(0.0, -gravity, 0.0);
    w.integration_parameters.dt = dt;
    w
}

fn stack(n: usize, cols: usize, frames: usize, offset: bool) -> (f64, f64, f64) {
    let mut w = setup(1.0 / 120.0, 9.81);
    w.insert(
        RigidBodyBuilder::fixed().translation(Vector::new(0., -0.1, 0.)),
        ColliderBuilder::cuboid(100., 0.1, 100.).friction(0.6),
    );
    let mut handles = vec![];
    for c in 0..cols {
        for i in 0..n {
            let dx = if !offset {
                0.
            } else if i % 2 == 0 {
                0.05
            } else {
                -0.05
            };
            let angle = if offset { i as f64 * 0.13 } else { 0. };
            let p = Vector::new(
                (c % 8) as f64 * 2. + dx,
                i as f64 + 0.5,
                (c / 8) as f64 * 2. - dx * 0.68,
            );
            let start = if n == 5 {
                p + Vector::new(0., 0.23 + (i as f64) * 0.045, 0.)
            } else {
                p
            };
            let id = w
                .insert(
                    RigidBodyBuilder::dynamic()
                        .translation(start)
                        .rotation(Vector::new(0., angle, 0.))
                        .can_sleep(false),
                    ColliderBuilder::cuboid(0.5, 0.5, 0.5)
                        .mass(1.0)
                        .friction(0.6),
                )
                .0;
            handles.push((id, p));
        }
    }
    let start = Instant::now();
    for _ in 0..frames {
        w.step();
    }
    let us = start.elapsed().as_secs_f64() * 1e6 / frames as f64;
    let mut vertical: f64 = 0.;
    let mut lateral: f64 = 0.;
    for (id, p) in handles {
        let d = w.bodies[id].translation() - p;
        vertical = vertical.max(d.y.abs());
        lateral = lateral.max(d.x.hypot(d.z));
    }
    (vertical, lateral, us)
}

fn oblique() -> (f64, f64, f64) {
    let mut w = setup(1.0 / 120., 9.81);
    w.insert(
        RigidBodyBuilder::fixed().translation(Vector::new(0., -0.1, 0.)),
        ColliderBuilder::cuboid(100., 0.1, 100.).friction(0.6),
    );
    let mut handles = vec![];
    for i in 0..64 {
        let p = Vector::new(
            (i % 8) as f64 * 4.,
            1.6 + (i % 7) as f64 * 0.12,
            (i / 8) as f64 * 4.,
        );
        let body = RigidBodyBuilder::dynamic()
            .translation(p)
            .rotation(Vector::new(0., 0., 0.21))
            .linvel(Vector::new(0.42, 0., -0.22))
            .angvel(Vector::new(0.17, 0.27, 0.13))
            .can_sleep(false);
        handles.push(
            w.insert(
                body,
                ColliderBuilder::cuboid(0.5, 0.5, 0.5)
                    .mass(1.)
                    .friction(0.6),
            )
            .0,
        );
    }
    let start = Instant::now();
    for _ in 0..360 {
        w.step();
    }
    let us = start.elapsed().as_secs_f64() * 1e6 / 360.;
    let mut deviation: f64 = 0.;
    let mut speed: f64 = 0.;
    for h in handles {
        deviation = deviation.max((w.bodies[h].translation().y - 0.5).abs());
        speed = speed.max(w.bodies[h].linvel().length());
    }
    (deviation, speed, us)
}

#[repr(C)]
pub struct ReferenceStep {
    pub height: f64,
    pub secondary: f64,
    pub microseconds: f64,
}

// The same functions are called by the command line tool and the opt-in iPhone lab.
#[unsafe(export_name = "rapier_measure")]
pub extern "C" fn measure(index: i32) -> ReferenceStep {
    let (height, secondary, microseconds) = match index {
        0 => stack(10, 1, 600, false),
        1 => stack(4, 64, 240, false),
        2 => stack(6, 12, 600, true),
        3 => stack(5, 12, 600, true),
        4 => oblique(),
        _ => (f64::NAN, f64::NAN, f64::NAN),
    };
    ReferenceStep {
        height,
        secondary,
        microseconds,
    }
}
