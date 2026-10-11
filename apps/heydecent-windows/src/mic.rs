//! The microphone level for the meters and the Listening bars. Only open while something shows it
//! (Hear step, Listening, mic test), so the device isn't held and no audio thread runs otherwise.
//! level = clamp((20·log10(rms) + 50) / 40, 0, 1) (09-windows-port-guide.md § 2).

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::mpsc;

pub struct Mic {
    level: Arc<AtomicU32>,
    stop: Option<mpsc::Sender<()>>,
}

impl Mic {
    pub fn new() -> Self {
        Self { level: Arc::new(AtomicU32::new(0)), stop: None }
    }

    pub fn running(&self) -> bool {
        self.stop.is_some()
    }

    /// The latest level, 0..1.
    pub fn level(&self) -> f32 {
        f32::from_bits(self.level.load(Ordering::Relaxed))
    }

    /// Opens `device` (or the default one); false if there's no microphone or Windows blocks it.
    pub fn start(&mut self, device: &str) -> bool {
        if self.running() {
            return true;
        }
        let (stop_tx, stop_rx) = mpsc::channel::<()>();
        let (ok_tx, ok_rx) = mpsc::channel::<bool>();
        let level = Arc::clone(&self.level);
        let wanted = device.to_string();
        // audio streams can't move between threads: this one lives and dies on its own
        std::thread::spawn(move || {
            let host = cpal::default_host();
            let device = host
                .input_devices()
                .ok()
                .and_then(|mut all| all.find(|d| d.description().is_ok_and(|n| n.name() == wanted)))
                .or_else(|| host.default_input_device());
            let Some(device) = device else {
                ok_tx.send(false).ok();
                return;
            };
            let Ok(config) = device.default_input_config() else {
                ok_tx.send(false).ok();
                return;
            };
            let channels = usize::from(config.channels()).max(1);
            let sink = Arc::clone(&level);
            let stream = device.build_input_stream(
                config.config(),
                move |data: &[f32], _: &cpal::InputCallbackInfo| {
                    if data.is_empty() {
                        return;
                    }
                    let n = data.len() / channels;
                    let sum: f32 = data.iter().step_by(channels).map(|s| s * s).sum();
                    #[allow(clippy::cast_precision_loss)] // a buffer's frame count
                    let rms = (sum / n.max(1) as f32).sqrt();
                    let now = ((20.0 * rms.max(0.000_01).log10() + 50.0) / 40.0).clamp(0.0, 1.0);
                    let old = f32::from_bits(sink.load(Ordering::Relaxed));
                    sink.store((old * 0.6 + now * 0.4).to_bits(), Ordering::Relaxed);
                },
                |e| eprintln!("heydecent: microphone: {e}"),
                None,
            );
            match stream {
                Ok(s) if s.play().is_ok() => {
                    ok_tx.send(true).ok();
                    stop_rx.recv().ok();
                    drop(s);
                }
                _ => {
                    ok_tx.send(false).ok();
                }
            }
        });
        if ok_rx.recv().unwrap_or(false) {
            self.stop = Some(stop_tx);
            true
        } else {
            false
        }
    }

    pub fn stop(&mut self) {
        if let Some(stop) = self.stop.take() {
            stop.send(()).ok();
        }
        self.level.store(0f32.to_bits(), Ordering::Relaxed);
    }
}

/// The microphones Windows knows, "System default" first.
pub fn devices() -> Vec<String> {
    let mut out = vec!["System default".to_string()];
    if let Ok(all) = cpal::default_host().input_devices() {
        out.extend(all.filter_map(|d| d.description().ok().map(|n| n.name().to_string())));
    }
    out.dedup();
    out
}
