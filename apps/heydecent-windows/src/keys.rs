//! The global shortcuts as a pure state machine (macOS InputMonitor.swift): hold the talk chord (Ctrl + Alt)
//! to talk, double-tap the text key (Ctrl) for text mode, hold the dictation chord (Ctrl + Win) to dictate,
//! tap it twice for hands-free and once more to stop. Fed by the keyboard hook; times are in seconds.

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
    DictationBegan { hands_free: bool },
    /// `insert`: type out what was heard (false: a quick tap, throw it away).
    DictationEnded { insert: bool },
}

/// The modifier bits for shortcut labels ("Ctrl", "Win", …).
pub fn flags_of(labels: &[String]) -> u8 {
    labels.iter().fold(0, |f, l| {
        f | match l.as_str() {
            "Ctrl" => CTRL,
            "Alt" => ALT,
            "Shift" => SHIFT,
            "Win" => WIN,
            _ => 0,
        }
    })
}

pub struct Keys {
    pub held: u8,
    /// The chords: talk, the text-mode tap key, dictate.
    pub talk: u8,
    pub tap: u8,
    pub dictate: u8,
    previous: u8,
    chord_down: bool,
    last_ctrl_down: f64,
    last_ctrl_up: f64,
    ctrl_taps: u8,
    key_since_ctrl: bool,
    dictate_down: bool,
    dictate_down_at: f64,
    last_dictate_tap_up: f64,
    dictate_consumed: bool,
    pub hands_free: bool,
}

impl Default for Keys {
    fn default() -> Self {
        Self {
            held: 0,
            talk: CTRL | ALT,
            tap: CTRL,
            dictate: CTRL | WIN,
            previous: 0,
            chord_down: false,
            last_ctrl_down: 0.0,
            last_ctrl_up: 0.0,
            ctrl_taps: 0,
            key_since_ctrl: false,
            dictate_down: false,
            dictate_down_at: 0.0,
            last_dictate_tap_up: 0.0,
            dictate_consumed: false,
            hands_free: false,
        }
    }
}

impl Keys {
    /// The new set of held modifiers, or `None` for a non-modifier or an auto-repeat.
    pub fn modifiers(&mut self, key: Key, down: bool) -> Option<u8> {
        let bit = match key {
            Key::Ctrl => CTRL,
            Key::Alt => ALT,
            Key::Shift => SHIFT,
            Key::Win => WIN,
            Key::Other | Key::Esc => {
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

    /// What the new modifier set means (usually nothing, at most two things).
    pub fn events(&mut self, flags: u8, now: f64) -> Vec<Event> {
        let mut out = Vec::new();
        // push to talk: exactly the talk chord
        let chord = self.talk != 0 && flags == self.talk;
        if chord && !self.chord_down {
            self.chord_down = true;
            self.ctrl_taps = 0;
            out.push(Event::TalkBegan);
        } else if !chord && self.chord_down && flags & self.talk != self.talk {
            self.chord_down = false;
            out.push(Event::TalkEnded);
        }

        self.dictation(flags, now, &mut out);

        // double-tap of the text key alone (only presses that start from no modifiers count)
        let previous = self.previous;
        self.previous = flags;
        let tap = self.tap;
        if tap == 0 {
            return out;
        }
        if flags == tap && previous != 0 {
            self.last_ctrl_down = 0.0;
            self.ctrl_taps = 0;
        } else if flags == tap {
            self.last_ctrl_down = now;
            self.key_since_ctrl = false;
        } else if flags == 0 && previous == tap && self.last_ctrl_down > self.last_ctrl_up && !self.chord_down {
            if now - self.last_ctrl_down < 0.3 && !self.key_since_ctrl {
                if self.ctrl_taps == 1 && now - self.last_ctrl_up < 0.4 {
                    self.ctrl_taps = 0;
                    out.push(Event::DoubleCtrl);
                } else {
                    self.ctrl_taps = 1;
                }
            } else {
                self.ctrl_taps = 0;
            }
            self.last_ctrl_up = now;
        } else if flags != 0 && flags != tap {
            self.ctrl_taps = 0;
        }
        out
    }

    /// Hold the dictation chord to dictate; tap it twice quickly for hands-free, tap again to stop.
    fn dictation(&mut self, flags: u8, now: f64, out: &mut Vec<Event>) {
        if self.dictate == 0 || self.dictate == self.talk {
            return;
        }
        let down = flags == self.dictate;
        if down && !self.dictate_down {
            self.dictate_down = true;
            self.dictate_down_at = now;
            self.dictate_consumed = false;
            if self.hands_free {
                // a tap while hands-free: stop and type it out
                self.dictate_consumed = true;
                self.hands_free = false;
                out.push(Event::DictationEnded { insert: true });
            } else if !self.chord_down {
                out.push(Event::DictationBegan { hands_free: false });
            }
        } else if !down && self.dictate_down && flags & self.dictate != self.dictate {
            self.dictate_down = false;
            if self.dictate_consumed {
                return;
            }
            if now - self.dictate_down_at < 0.3 {
                // a tap: throw away what little was heard; two taps start hands-free
                out.push(Event::DictationEnded { insert: false });
                if now - self.last_dictate_tap_up < 0.45 {
                    self.last_dictate_tap_up = 0.0;
                    self.hands_free = true;
                    out.push(Event::DictationBegan { hands_free: true });
                } else {
                    self.last_dictate_tap_up = now;
                }
            } else {
                out.push(Event::DictationEnded { insert: true });
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Feeds (key, down, time) and collects what fired.
    fn run(steps: &[(Key, bool, f64)]) -> Vec<Event> {
        let mut k = Keys::default();
        steps.iter().filter_map(|&(key, down, t)| k.modifiers(key, down).map(|f| k.events(f, t))).flatten().collect()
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

    #[test]
    fn hold_ctrl_win_to_dictate() {
        let e = run(&[(Key::Ctrl, true, 1.0), (Key::Win, true, 1.02), (Key::Win, false, 2.0), (Key::Ctrl, false, 2.05)]);
        assert_eq!(e, [Event::DictationBegan { hands_free: false }, Event::DictationEnded { insert: true }]);
    }

    #[test]
    fn two_taps_for_hands_free_then_one_to_stop() {
        let tap = |t: f64| [(Key::Ctrl, true, t), (Key::Win, true, t + 0.01), (Key::Win, false, t + 0.1), (Key::Ctrl, false, t + 0.12)];
        let steps: Vec<_> = tap(1.0).into_iter().chain(tap(1.3)).chain(tap(5.0)).collect();
        assert_eq!(
            run(&steps),
            [
                Event::DictationBegan { hands_free: false },
                Event::DictationEnded { insert: false },
                Event::DictationBegan { hands_free: false },
                Event::DictationEnded { insert: false },
                Event::DictationBegan { hands_free: true },
                Event::DictationEnded { insert: true },
            ]
        );
    }

    #[test]
    fn labels_to_flags() {
        assert_eq!(flags_of(&["Ctrl".into(), "Win".into()]), CTRL | WIN);
        assert_eq!(flags_of(&["Ctrl".into(), "Ctrl".into()]), CTRL);
    }
}
