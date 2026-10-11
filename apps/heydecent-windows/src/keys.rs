//! The global shortcuts as a pure state machine (macOS InputMonitor.swift): hold Ctrl + Alt to talk,
//! double-tap Ctrl alone for text mode. Fed by the keyboard hook; times are in seconds.

use crate::platform::Key;

pub const CTRL: u8 = 1;
pub const ALT: u8 = 2;
pub const SHIFT: u8 = 4;
pub const WIN: u8 = 8;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Event {
    TalkBegan,
    TalkEnded,
    DoubleCtrl,
}

#[derive(Default)]
pub struct Keys {
    pub held: u8,
    previous: u8,
    chord_down: bool,
    last_ctrl_down: f64,
    last_ctrl_up: f64,
    ctrl_taps: u8,
    key_since_ctrl: bool,
}

impl Keys {
    /// The new set of held modifiers, or `None` for a non-modifier or an auto-repeat.
    pub fn modifiers(&mut self, key: Key, down: bool) -> Option<u8> {
        let bit = match key {
            Key::Ctrl => CTRL,
            Key::Alt => ALT,
            Key::Shift => SHIFT,
            Key::Win => WIN,
            Key::Other => {
                if down {
                    self.key_since_ctrl = true;
                }
                return None;
            }
        };
        let flags = if down { self.held | bit } else { self.held & !bit };
        if flags == self.held {
            return None;
        }
        self.held = flags;
        Some(flags)
    }

    /// While a shortcut is being recorded, nothing fires but the history stays current.
    pub fn skip(&mut self, flags: u8) {
        self.previous = flags;
    }

    /// What the new modifier set means.
    pub fn events(&mut self, flags: u8, now: f64) -> Option<Event> {
        let mut event = None;
        // push to talk: exactly Ctrl + Alt
        let chord = flags == CTRL | ALT;
        if chord && !self.chord_down {
            self.chord_down = true;
            self.ctrl_taps = 0;
            event = Some(Event::TalkBegan);
        } else if !chord && self.chord_down && (flags & CTRL == 0 || flags & ALT == 0) {
            self.chord_down = false;
            event = Some(Event::TalkEnded);
        }

        // double-tap Ctrl alone (only presses that start from no modifiers count)
        let previous = self.previous;
        self.previous = flags;
        if flags == CTRL && previous != 0 {
            self.last_ctrl_down = 0.0;
            self.ctrl_taps = 0;
        } else if flags == CTRL {
            self.last_ctrl_down = now;
            self.key_since_ctrl = false;
        } else if flags == 0 && previous == CTRL && self.last_ctrl_down > self.last_ctrl_up && !self.chord_down {
            if now - self.last_ctrl_down < 0.3 && !self.key_since_ctrl {
                if self.ctrl_taps == 1 && now - self.last_ctrl_up < 0.4 {
                    self.ctrl_taps = 0;
                    event = Some(Event::DoubleCtrl);
                } else {
                    self.ctrl_taps = 1;
                }
            } else {
                self.ctrl_taps = 0;
            }
            self.last_ctrl_up = now;
        } else if flags != 0 && flags != CTRL {
            self.ctrl_taps = 0;
        }
        event
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Feeds (key, down, time) and collects what fired.
    fn run(steps: &[(Key, bool, f64)]) -> Vec<Event> {
        let mut k = Keys::default();
        steps.iter().filter_map(|&(key, down, t)| k.modifiers(key, down).and_then(|f| k.events(f, t))).collect()
    }

    #[test]
    fn ctrl_alt_talks_until_either_is_released() {
        let e = run(&[(Key::Ctrl, true, 1.0), (Key::Alt, true, 1.05), (Key::Alt, false, 2.0), (Key::Ctrl, false, 2.1)]);
        assert_eq!(e, [Event::TalkBegan, Event::TalkEnded]);
        let e = run(&[(Key::Alt, true, 1.0), (Key::Ctrl, true, 1.05), (Key::Ctrl, false, 2.0), (Key::Alt, false, 2.1)]);
        assert_eq!(e, [Event::TalkBegan, Event::TalkEnded]);
    }

    #[test]
    fn extra_modifier_is_not_the_chord() {
        assert_eq!(run(&[(Key::Shift, true, 1.0), (Key::Ctrl, true, 1.0), (Key::Alt, true, 1.0)]), []);
    }

    #[test]
    fn auto_repeat_fires_once() {
        assert_eq!(run(&[(Key::Ctrl, true, 1.0), (Key::Alt, true, 1.0), (Key::Alt, true, 1.1), (Key::Alt, true, 1.2)]), [Event::TalkBegan]);
    }

    #[test]
    fn double_tap_ctrl() {
        let tap = |t: f64| [(Key::Ctrl, true, t), (Key::Ctrl, false, t + 0.08)];
        let quick: Vec<_> = tap(1.0).into_iter().chain(tap(1.25)).collect();
        assert_eq!(run(&quick), [Event::DoubleCtrl]);
        // too far apart, or held too long
        let slow: Vec<_> = tap(1.0).into_iter().chain(tap(1.6)).collect();
        assert_eq!(run(&slow), []);
        assert_eq!(run(&[(Key::Ctrl, true, 1.0), (Key::Ctrl, false, 1.5), (Key::Ctrl, true, 1.6), (Key::Ctrl, false, 1.65)]), []);
    }

    #[test]
    fn ctrl_c_is_not_a_tap() {
        let e = run(&[
            (Key::Ctrl, true, 1.0), (Key::Other, true, 1.02), (Key::Other, false, 1.04), (Key::Ctrl, false, 1.06),
            (Key::Ctrl, true, 1.2), (Key::Ctrl, false, 1.25),
        ]);
        assert_eq!(e, []);
    }

    #[test]
    fn releasing_the_chord_is_not_a_tap() {
        let e = run(&[
            (Key::Ctrl, true, 1.0), (Key::Alt, true, 1.01), (Key::Alt, false, 1.1), (Key::Ctrl, false, 1.15),
            (Key::Ctrl, true, 1.3), (Key::Ctrl, false, 1.35),
        ]);
        assert_eq!(e, [Event::TalkBegan, Event::TalkEnded]);
    }
}
