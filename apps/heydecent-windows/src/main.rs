//! HeyDecent for Windows: a tiny AI buddy that lives at the top of the screen. Demo data only.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod app;
mod audio;
mod brain;
mod control;
mod cursor;
mod data;
mod keys;
mod marks;
mod motion;
mod platform;
mod scenes;
mod tools;
mod tray;

#[allow(clippy::all, clippy::pedantic)]
mod ui {
    slint::include_modules!();
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::args().any(|a| a == "-resetOnboarding")
        && let Some(d) = std::env::var_os("APPDATA")
    {
        std::fs::remove_file(std::path::Path::new(&d).join("HeyDecent").join("onboarded")).ok();
    }
    // one copy at a time: a second launch opens Home in the running one
    if !platform::claim_single_instance() {
        platform::wake_running_copy();
        return Ok(());
    }
    // Skia on the CPU: no GPU driver loaded into the process. Measured on an NVIDIA machine, Skia on
    // OpenGL drew the full-screen overlay opaque black (no per-pixel alpha through WGL here) and took
    // ~440 MB instead of ~25 MB. HEYDECENT_RENDERER overrides it for experiments.
    let wanted = std::env::var("HEYDECENT_RENDERER").unwrap_or_else(|_| "skia-software".into());
    let select = |name: &str| slint::BackendSelector::new().backend_name("winit".into()).renderer_name(name.into()).select();
    if select(&wanted).is_err() {
        select("skia-software")?;
    }

    app::App::create()?;
    app::with(app::App::start);
    scenes::apply_launch_arguments();

    platform::hook_keyboard(|key, down| {
        slint::invoke_from_event_loop(move || {
            app::with(|a| a.on_key(key, down));
        })
        .ok();
    });
    platform::on_wake(|| {
        slint::invoke_from_event_loop(|| {
            app::with(|a| a.notch_clicked());
        })
        .ok();
    });

    // the tray icon and the taskbar button need the event loop running
    let tray = std::rc::Rc::new(std::cell::RefCell::new(None));
    slint::Timer::single_shot(std::time::Duration::ZERO, {
        let tray = std::rc::Rc::clone(&tray);
        move || {
            match tray::show(|action| {
                app::with(|a| match action {
                    tray::Action::OpenHome => {
                        if a.phase == ui::Phase::Main {
                            a.open_home("suggestions");
                        }
                    }
                    tray::Action::Settings => {
                        if a.phase == ui::Phase::Main {
                            a.open_settings(0);
                        }
                    }
                    tray::Action::ReplayTour => a.replay_tour(),
                    tray::Action::Quit => {
                        slint::quit_event_loop().ok();
                    }
                });
            }) {
                Ok(t) => *tray.borrow_mut() = Some(t),
                Err(e) => eprintln!("heydecent: no tray icon: {e}"),
            }
            platform::create_taskbar_button(|quit| {
                slint::invoke_from_event_loop(move || {
                    if quit {
                        slint::quit_event_loop().ok();
                    } else {
                        app::with(|a| a.notch_clicked());
                    }
                })
                .ok();
            });
            platform::show_taskbar_button(true);
        }
    });
    slint::run_event_loop_until_quit()?;
    Ok(())
}
