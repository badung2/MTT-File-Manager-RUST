//! Host the real Windows Shell popup for physical files and folders.

use crate::app::ImageViewerApp;
use crate::infrastructure::windows::{
    is_drive_root_path, native_menu::selection_has_single_parent,
    shell_operations::{show_shell_context_menu, AppMenuVerb, PopupOutcome, PopupTarget},
};
use eframe::egui;
use rust_i18n::t;
use windows::Win32::Foundation::{HWND, POINT};
use windows::Win32::Graphics::Gdi::ClientToScreen;

pub(super) enum Disposition {
    UseFallback,
    Complete,
    DispatchAppCommand(i32),
}

pub(super) fn prepare(
    app: &mut ImageViewerApp,
    ctx: &egui::Context,
    protects_open_panel: bool,
) -> Disposition {
    // Cancel stale extractions from the previous menu before starting a native one.
    app.invalidate_context_menu_workers();
    let outcome = if protects_open_panel { None } else { try_popup(app, ctx) };
    let host_command = match outcome {
        Some(PopupOutcome::Dismissed | PopupOutcome::Invoked) => return Disposition::Complete,
        Some(PopupOutcome::CommandFailed(error)) => {
            log::warn!("[ShellMenu] Selected native command failed: {error}");
            app.notifications
                .warning(t!("context_menu.shell_menu_error").to_string());
            return Disposition::Complete;
        }
        Some(PopupOutcome::AppCommand(verb)) => Some(app_command(verb)),
        None => None,
    };

    // Build the app's menu only for unsupported selections or to dispatch an
    // app-owned command. In the latter case don't also load native extensions.
    let paths = app.context_menu.target_paths.clone();
    let is_empty_area = app.context_menu.is_empty_area;
    let item_index = app.context_menu.item_index;
    app.populate_fallback_context_menu(ctx, &paths, is_empty_area, item_index, host_command.is_none());
    host_command.map_or(Disposition::UseFallback, Disposition::DispatchAppCommand)
}

fn try_popup(app: &ImageViewerApp, ctx: &egui::Context) -> Option<PopupOutcome> {
    let hwnd = app.native_hwnd?;
    let state = &app.context_menu;
    let paths = &state.target_paths;
    if state.origin.uses_file_view_location() && app.navigation_state.is_recycle_bin_view {
        return None;
    }

    let target = if state.is_empty_area {
        let directory = state.operation_directory.as_ref()?;
        if !directory.is_absolute()
            || crate::domain::network_path::unc_server_name(&directory.to_string_lossy()).is_some()
            || ImageViewerApp::path_is_archive_namespace(directory)
        {
            return None;
        }
        PopupTarget::Background(directory)
    } else {
        if paths.is_empty()
            || !selection_has_single_parent(paths)
            || paths.iter().any(|path| {
                !path.is_absolute()
                    || is_drive_root_path(path)
                    || app.path_is_network_operation_root(path)
                    || crate::domain::file_entry::is_path_inside_existing_archive_file(path)
                    || app
                        .drive_state
                        .network_locations
                        .iter()
                        .any(|location| location.matches_shortcut_path(path))
            })
        {
            return None;
        }
        PopupTarget::Items(paths)
    };

    let screen = screen_point(hwnd, state.position, ctx.pixels_per_point())?;
    let allow_rename = !state.is_empty_area && paths.len() == 1;
    match show_shell_context_menu(hwnd, target, screen, allow_rename, |verb| {
        // Native file Open honors Windows associations, including on multiple
        // selected files. A single folder should open in this MTT pane.
        verb != AppMenuVerb::Open || (paths.len() == 1 && state.primary_is_directory == Some(true))
    }) {
        Ok(outcome) => Some(outcome),
        Err(error) => {
            log::debug!("[ShellMenu] Native popup unavailable; using BD Explorer menu: {error}");
            None
        }
    }
}

fn screen_point(hwnd: HWND, local: egui::Pos2, pixels_per_point: f32) -> Option<POINT> {
    let mut point = POINT {
        x: (local.x * pixels_per_point).round() as i32,
        y: (local.y * pixels_per_point).round() as i32,
    };
    unsafe { ClientToScreen(hwnd, &mut point) }
        .as_bool()
        .then_some(point)
}

fn app_command(verb: AppMenuVerb) -> i32 {
    match verb {
        AppMenuVerb::Open => -20,
        AppMenuVerb::Cut => -3,
        AppMenuVerb::Copy => -2,
        AppMenuVerb::Paste => -4,
        AppMenuVerb::Rename => -5,
        AppMenuVerb::Refresh => -404,
    }
}
