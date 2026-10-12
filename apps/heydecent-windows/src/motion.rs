//! SwiftUI's motion, stepped per frame (05-notch-and-motion.md § 10): a damped spring given as
//! `(response, dampingFraction)`, and a timed cubic-bezier curve for moves that must not bounce.

#[derive(Clone, Copy, Debug)]
enum Kind {
    Spring { velocity: f64, k: f64, c: f64 },
    Curve { from: f64, start: f64, duration: f64, x1: f64, y1: f64, x2: f64, y2: f64 },
}

#[derive(Clone, Copy, Debug)]
pub struct Anim {
    pub value: f64,
    pub target: f64,
    kind: Kind,
}

impl Anim {
    pub fn new(value: f64) -> Self {
        Self { value, target: value, kind: Kind::Spring { velocity: 0.0, k: 0.0, c: 0.0 } }
    }

    /// Heads to `target` on a spring, keeping the current velocity (so interrupted moves stay smooth).
    pub fn spring(&mut self, target: f64, response: f64, damping: f64) {
        let velocity = match self.kind {
            Kind::Spring { velocity, .. } => velocity,
            Kind::Curve { .. } => 0.0,
        };
        let k = (2.0 * std::f64::consts::PI / response).powi(2);
        let c = 4.0 * std::f64::consts::PI * damping / response;
        self.target = target;
        self.kind = Kind::Spring { velocity, k, c };
    }

    /// Heads to `target` along cubic-bezier(x1, y1, x2, y2) over `duration` seconds, starting `now`.
    #[allow(clippy::too_many_arguments)] // the four control values are the curve
    pub fn curve(&mut self, target: f64, duration: f64, now: f64, x1: f64, y1: f64, x2: f64, y2: f64) {
        self.target = target;
        self.kind = Kind::Curve { from: self.value, start: now, duration, x1, y1, x2, y2 };
    }

    pub fn snap(&mut self, value: f64) {
        self.value = value;
        self.target = value;
        self.kind = Kind::Spring { velocity: 0.0, k: 0.0, c: 0.0 };
    }

    /// Advances to `now` (seconds) after `dt`; returns whether it is still moving.
    pub fn step(&mut self, dt: f64, now: f64) -> bool {
        match &mut self.kind {
            Kind::Spring { velocity, k, c } => {
                if (self.value - self.target).abs() < 0.01 && velocity.abs() < 0.01 {
                    self.value = self.target;
                    *velocity = 0.0;
                    return false;
                }
                // sub-step for stability at low frame rates
                let steps = (dt / (1.0 / 240.0)).ceil().max(1.0);
                let h = dt / steps;
                for _ in 0..steps as usize {
                    let a = -*k * (self.value - self.target) - *c * *velocity;
                    *velocity += a * h;
                    self.value += *velocity * h;
                }
                true
            }
            Kind::Curve { from, start, duration, x1, y1, x2, y2 } => {
                let t = ((now - *start) / *duration).clamp(0.0, 1.0);
                let eased = bezier(t, *x1, *y1, *x2, *y2);
                self.value = *from + (self.target - *from) * eased;
                if t >= 1.0 {
                    self.value = self.target;
                    self.kind = Kind::Spring { velocity: 0.0, k: 0.0, c: 0.0 };
                    return false;
                }
                true
            }
        }
    }

    pub fn moving(&self) -> bool {
        match self.kind {
            Kind::Spring { velocity, .. } => (self.value - self.target).abs() >= 0.01 || velocity.abs() >= 0.01,
            Kind::Curve { .. } => true,
        }
    }
}

/// CSS-style cubic-bezier easing: solves x(s) = t, returns y(s).
pub fn bezier(t: f64, x1: f64, y1: f64, x2: f64, y2: f64) -> f64 {
    let coord = |s: f64, a: f64, b: f64| 3.0 * (1.0 - s).powi(2) * s * a + 3.0 * (1.0 - s) * s * s * b + s * s * s;
    let (mut lo, mut hi) = (0.0, 1.0);
    for _ in 0..40 {
        let mid = (lo + hi) / 2.0;
        if coord(mid, x1, x2) < t { lo = mid } else { hi = mid }
    }
    coord((lo + hi) / 2.0, y1, y2)
}

pub fn ease_in_out(t: f64) -> f64 {
    bezier(t, 0.42, 0.0, 0.58, 1.0)
}

pub fn ease_in(t: f64) -> f64 {
    bezier(t, 0.42, 0.0, 1.0, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_spring_settles_on_its_target() {
        let mut a = Anim::new(185.0);
        a.spring(440.0, 0.42, 0.8);
        let mut now = 0.0;
        let mut peak: f64 = 0.0;
        for _ in 0..200 {
            now += 1.0 / 60.0;
            a.step(1.0 / 60.0, now);
            peak = peak.max(a.value);
        }
        assert!((a.value - 440.0).abs() < 0.5, "settled at {}", a.value);
        assert!(peak > 440.0 && peak < 450.0, "ζ 0.8 overshoots a little: {peak}");
    }

    #[test]
    fn a_curve_lands_exactly_without_overshoot() {
        let mut a = Anim::new(440.0);
        a.curve(185.0, 0.36, 0.0, 0.25, 0.8, 0.25, 1.0);
        let mut now = 0.0;
        while a.step(1.0 / 60.0, now) {
            assert!(a.value >= 185.0 - 1e-9);
            now += 1.0 / 60.0;
        }
        assert_eq!(a.value, 185.0);
    }
}

/// Ease-out (cubic), for fades that slow down as they end.
pub fn ease_out(t: f64) -> f64 {
    let u = 1.0 - t.clamp(0.0, 1.0);
    1.0 - u * u * u
}
