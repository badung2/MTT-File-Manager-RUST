//! Host the real Windows Shell popup for physical files and folders.

use crate::app::ImageViewerApp;
use crate::application::context_menu::{
    prefers_original_windows_menu, ContextMenuItem, MENU_STYLE_PREFERENCE, ORIGINAL_SHELL_MENU_ID,
};
use crate::infrastructure::windows::{
    is_drive_root_path, native_menu::selection_has_single_parent,
    shell_operations::{show_shell_context_menu, AppMenuVerb, FavoriteMenuCommand, PopupOutcome, PopupTarget},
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
    open_original: bool,
) -> Disposition {
    app.invalidate_context_menu_workers();
    let target = (!protects_open_panel).then(|| popup_target(app)).flatten();
    let can_show_original = app.native_hwnd.is_some() && target.is_some();
    let prefers_original = prefers_original_windows_menu(
        app.app_state_db.get_preference(MENU_STYLE_PREFERENCE).as_deref(),
    );
    let outcome = if open_original || prefers_original {
        target.and_then(|target| try_popup(app, ctx, target))
    } else {
        None
    };
    let host_command = match outcome {
        Some(PopupOutcome::Dismissed | PopupOutcome::Invoked) => return Disposition::Complete,
        Some(PopupOutcome::CommandFailed(error)) => {
            log::warn!("[ShellMenu] Selected native command failed: {error}");
            app.notifications
                .warning(t!("context_menu.shell_menu_error").to_string());
            return Disposition::Complete;
        }
        Some(PopupOutcome::AppCommand(verb)) => Some(app_command(verb)),
        Some(PopupOutcome::SupplementalCommand(command)) => Some(command),
        None if open_original => {
            app.notifications
                .warning(t!("context_menu.shell_menu_error").to_string());
            return Disposition::Complete;
        }
        None => None,
    };

    // The styled menu is responsive while the Shell worker loads extensions.
    // A command returned from the original menu only needs local dispatch.
    let paths = app.context_menu.target_paths.clone();
    let is_empty_area = app.context_menu.is_empty_area;
    let item_index = app.context_menu.item_index;
    app.populate_fallback_context_menu(ctx, &paths, is_empty_area, item_index, host_command.is_none());
    if host_command.is_none() && can_show_original {
        let loading = app.shell_menu_loading;
        let items = &mut app.context_menu.items;
        // The full original menu replaces the redundant local-only More submenu.
        items.retain(|item| !matches!(item.id, -99 | -200));
        // Keep favorites and the original fallback immediately reachable,
        // even when there are enough installed extensions to require scrolling.
        let favorite = items.iter().position(|item| matches!(item.id, -60 | -61))
            .map(|index| items.remove(index));
        let mut insert_at = items
            .iter()
            .rposition(|item| matches!(item.id, -20 | -21))
            .map_or(0, |index| index + 1);
        if let Some(favorite) = favorite {
            items.insert(insert_at, favorite);
            insert_at += 1;
        }
        items.insert(
            insert_at,
            ContextMenuItem::new(ORIGINAL_SHELL_MENU_ID, t!("context_menu.original_windows_menu")),
        );
        if loading {
            let mut placeholder = ContextMenuItem::new(-200, t!("context_menu.loading"))
                .enabled(false);
            placeholder.is_loading_placeholder = true;
            items.insert(insert_at + 1, placeholder);
        }
        app.context_menu.partition_items();
    }
    host_command.map_or(Disposition::UseFallback, Disposition::DispatchAppCommand)
}

fn popup_target(app: &ImageViewerApp) -> Option<PopupTarget<'_>> {
    let state = &app.context_menu;
    let paths = &state.target_paths;
    if state.origin.uses_file_view_location() && app.navigation_state.is_recycle_bin_view {
        return None;
    }

    if state.is_empty_area {
        let directory = state.operation_directory.as_ref()?;
        if !directory.is_absolute()
            || crate::domain::network_path::unc_server_name(&directory.to_string_lossy()).is_some()
            || ImageViewerApp::path_is_archive_namespace(directory)
        {
            return None;
        }
        Some(PopupTarget::Background(directory))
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
        Some(PopupTarget::Items(paths))
    }
}

fn try_popup(
    app: &ImageViewerApp,
    ctx: &egui::Context,
    target: PopupTarget<'_>,
) -> Option<PopupOutcome> {
    let hwnd = app.native_hwnd?;
    let state = &app.context_menu;
    let paths = &state.target_paths;
    let screen = screen_point(hwnd, state.position, ctx.pixels_per_point())?;
    let allow_rename = !state.is_empty_area && paths.len() == 1;
    // Archive containers may have directory-like metadata in the file list.
    let favorite = match target {
        PopupTarget::Items([path])
            if !path
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(crate::domain::file_entry::is_archive_extension) =>
        {
            app.quick_access_context_item(paths, state.item_index)
        }
        _ => None,
    };
    match show_shell_context_menu(
        hwnd,
        target,
        screen,
        allow_rename,
        favorite.as_ref().map(|item| FavoriteMenuCommand {
            command: item.id,
            label: &item.text,
            remove: item.id == -61,
        }),
        |verb| {
            // Native file Open honors Windows associations, including on multiple
            // selected files. A single folder should open in this MTT pane.
            verb != AppMenuVerb::Open
                || (paths.len() == 1 && state.primary_is_directory == Some(true))
        },
    ) {
        Ok(outcome) => Some(outcome),
        Err(error) => {
            log::debug!("[ShellMenu] Original Windows popup unavailable: {error}");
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
