//! The tray icon (Windows' stand-in for the macOS menu bar app): Open Home, Settings, Replay tour, Quit.

use slint::{Timer, TimerMode};
use std::time::Duration;
use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};

pub enum Action {
    OpenHome,
    Settings,
    ReplayTour,
    Quit,
}

pub struct Tray {
    _icon: TrayIcon,
    _listen: Timer,
}

/// Puts HeyDecent in the tray. Call once the event loop runs.
pub fn show(on: impl Fn(Action) + 'static) -> Result<Tray, String> {
    let open = MenuItem::new("Open Home", true, None);
    let settings = MenuItem::new("Settings…", true, None);
    let replay = MenuItem::new("Replay the welcome tour", true, None);
    let quit = MenuItem::new("Quit HeyDecent", true, None);
    let menu = Menu::new();
    menu.append_items(&[&open, &settings, &replay, &PredefinedMenuItem::separator(), &quit])
        .map_err(|e| e.to_string())?;
    let icon = TrayIconBuilder::new()
        .with_tooltip("HeyDecent")
        .with_icon(icon()?)
        .with_menu(Box::new(menu))
        .with_menu_on_left_click(false)
        .build()
        .map_err(|e| e.to_string())?;
    let ids = (open.id().clone(), settings.id().clone(), replay.id().clone(), quit.id().clone());
    let listen = Timer::default();
    listen.start(TimerMode::Repeated, Duration::from_millis(120), move || {
        while let Ok(event) = TrayIconEvent::receiver().try_recv() {
            if let TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, .. } = event {
                on(Action::OpenHome);
            }
        }
        while let Ok(event) = MenuEvent::receiver().try_recv() {
            let id = &event.id;
            if *id == ids.0 {
                on(Action::OpenHome);
            } else if *id == ids.1 {
                on(Action::Settings);
            } else if *id == ids.2 {
                on(Action::ReplayTour);
            } else if *id == ids.3 {
                on(Action::Quit);
            }
        }
    });
    Ok(Tray { _icon: icon, _listen: listen })
}

/// psi's bird, the app icon.
fn icon() -> Result<Icon, String> {
    let decoder = png::Decoder::new(std::io::Cursor::new(&include_bytes!("../assets/icon.png")[..]));
    let mut reader = decoder.read_info().map_err(|e| e.to_string())?;
    let mut pixels = vec![0; reader.output_buffer_size().ok_or("icon too large")?];
    let frame = reader.next_frame(&mut pixels).map_err(|e| e.to_string())?;
    pixels.truncate(frame.buffer_size());
    Icon::from_rgba(pixels, frame.width, frame.height).map_err(|e| e.to_string())
}
