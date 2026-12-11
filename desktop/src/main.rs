//! MovieStream: a Mac app that runs the moviestream server and manages the movie files.

mod api;
mod files;
mod player;
mod server;
mod settings;
mod updates;

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicU8, Ordering},
    },
    time::{Duration, Instant},
};

use api::Movie;
use gpui_kit::{
    component::{
        ActiveTheme as _, Disableable as _, StyledExt as _, Theme, ThemeMode, WindowExt as _,
        button::{Button, ButtonVariants as _},
        h_flex,
        input::{Input, InputEvent, InputState},
        notification::Notification,
        switch::Switch,
        v_flex,
    },
    prelude::FluentBuilder as _,
    *,
};
use player::PlayerWindow;
use server::{Log, ServerProcess};
use settings::Settings;
use updates::{Installed, State as UpdateState};

actions!(
    movies_server,
    [
        Quit,
        OpenSettings,
        CheckForUpdates,
        ToggleAutoUpdate,
        RestartToUpdate
    ]
);

/// The app's one window, so menu commands can reach it.
struct MainView(WeakEntity<MoviesServer>);
impl Global for MainView {}

fn with_view(cx: &mut App, f: impl FnOnce(&mut MoviesServer, &mut Context<MoviesServer>)) {
    if let Some(view) = cx.try_global::<MainView>().and_then(|v| v.0.upgrade()) {
        view.update(cx, f);
    }
}

fn set_menus(auto_update: bool, cx: &mut App) {
    cx.set_menus(vec![Menu {
        name: "MovieStream".into(),
        items: vec![
            MenuItem::action("Settings…", OpenSettings),
            MenuItem::separator(),
            MenuItem::action("Check for Updates…", CheckForUpdates),
            MenuItem::action("Check for Updates Automatically", ToggleAutoUpdate)
                .checked(auto_update),
            MenuItem::separator(),
            MenuItem::action("Quit MovieStream", Quit),
        ],
        disabled: false,
    }]);
}

fn main() {
    gpui_kit::application()
        .with_assets(gpui_kit::assets::Assets)
        .run(|cx: &mut App| {
            gpui_kit::init(cx);
            // Dark like the Apple TV app, whatever the Mac's appearance.
            Theme::change(ThemeMode::Dark, None, cx);
            let root = &mut Theme::global_mut(cx).tokens.background;
            root.color = transparent_black();
            root.background = transparent_black().into();

            cx.bind_keys([
                KeyBinding::new("cmd-q", Quit, None),
                KeyBinding::new("cmd-,", OpenSettings, None),
            ]);
            cx.on_action(|_: &OpenSettings, cx| {
                with_view(cx, |this, cx| {
                    this.show_settings = true;
                    this.log_scroll.scroll_to_bottom();
                    cx.notify();
                })
            });
            cx.on_action(|_: &Quit, cx| cx.quit());
            cx.on_action(|_: &CheckForUpdates, cx| {
                with_view(cx, |this, cx| this.check_for_updates(true, cx))
            });
            cx.on_action(|_: &ToggleAutoUpdate, cx| {
                with_view(cx, |this, cx| this.toggle_auto_update(cx))
            });
            cx.on_action(|_: &RestartToUpdate, cx| {
                with_view(cx, |this, cx| this.restart_to_update(cx))
            });
            set_menus(Settings::load().auto_update, cx);
            // Closing the window quits, which also stops the server.
            cx.on_window_closed(|cx, _| {
                if cx.windows().is_empty() {
                    cx.quit();
                }
            })
            .detach();

            let bounds = Bounds::centered(None, size(px(1120.), px(760.)), cx);
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                titlebar: Some(TitlebarOptions {
                    title: Some("MovieStream".into()),
                    appears_transparent: true,
                    traffic_light_position: Some(point(px(20.), px(22.))),
                }),
                // macOS blurs what's behind the window; the views lay glass on top.
                window_background: WindowBackgroundAppearance::Blurred,
                window_min_size: Some(size(px(820.), px(520.))),
                ..Default::default()
            };
            gpui_kit::open_window(options, cx, |window, cx| {
                let view = cx.new(|cx| MoviesServer::new(window, cx));
                cx.set_global(MainView(view.downgrade()));
                view
            })
            .detach_and_log_err(cx);
            cx.activate(true);
        });
}

enum Thumb {
    Loading,
    Ready(Arc<Image>),
    Missing,
}

struct Playing {
    id: String,
    window: PlayerWindow,
    last_saved: Instant,
}

struct MoviesServer {
    settings: Settings,
    binary: Option<PathBuf>,
    server: Option<ServerProcess>,
    /// Starting or stopping happens off the main thread; this is set meanwhile.
    busy: Option<&'static str>,
    log: Log,
    log_seen: usize,
    log_scroll: ScrollHandle,
    /// The Settings page is showing instead of the library.
    show_settings: bool,
    movies: Vec<Movie>,
    loaded: bool,
    fetching: bool,
    selected: Option<String>,
    select_file_after_scan: Option<String>,
    search: Entity<InputState>,
    thumbs: HashMap<String, Thumb>,
    window: AnyWindowHandle,
    /// The running app, when it can update itself (a Developer ID-signed bundle).
    installed: Option<Installed>,
    update: UpdateState,
    update_percent: Arc<AtomicU8>,
    next_update_check: Option<Instant>,
    /// Restart after installing the update on quit.
    relaunch: bool,
    /// The movie playing in its own window.
    playing: Option<Playing>,
    trailer: Option<PlayerWindow>,
    _subscriptions: Vec<Subscription>,
    _poll: Task<()>,
}

impl MoviesServer {
    fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let search = cx.new(|cx| InputState::new(window, cx).placeholder("Search movies"));
        let subscriptions = vec![
            cx.subscribe(&search, |_, _, _: &InputEvent, cx| cx.notify()),
            cx.on_app_quit(|this, _| {
                // Remember where the movie was before the server goes.
                if let Some(playing) = this.playing.take()
                    && let Some((at, duration)) = playing.window.position()
                {
                    let _ = api::save_progress(this.settings.port, &playing.id, at, duration);
                }
                if let Some(server) = this.server.take() {
                    server.stop();
                }
                // A downloaded update goes in once the server, which runs from inside the app, is gone.
                if let (UpdateState::Ready { app, .. }, Some(installed)) =
                    (&this.update, &this.installed)
                {
                    match updates::install(app, &installed.bundle) {
                        Ok(()) if this.relaunch => updates::relaunch_after_exit(&installed.bundle),
                        Ok(()) => {}
                        Err(e) => eprintln!("Couldn't install the update: {e}"),
                    }
                }
                async {}
            }),
        ];
        let poll = cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor()
                    .timer(Duration::from_millis(1000))
                    .await;
                if this.update(cx, |this, cx| this.tick(cx)).is_err() {
                    break;
                }
            }
        });

        let log = Log::default();
        let binary = server::find_binary();
        if binary.is_none() {
            log.push(
                "Can't find the moviestream server program. Build it in server/ (go build), \
                 put it next to this app or on your PATH, or set MOVIESTREAM_SERVER.",
            );
        }
        // `moviestream-app <folder>` uses that folder for this run without remembering it.
        let mut settings = Settings::load();
        if let Some(folder) = std::env::args_os().nth(1) {
            settings.folder = Some(PathBuf::from(folder));
        }
        log.push(format!("MovieStream {}", updates::CURRENT));
        let (installed, update) = match updates::installed() {
            Ok(installed) => (Some(installed), UpdateState::Idle),
            Err(why) => (None, UpdateState::Disabled(why)),
        };
        let next_update_check = (installed.is_some() && settings.auto_update)
            .then(|| Instant::now() + updates::FIRST_CHECK);
        let mut this = Self {
            settings,
            binary,
            server: None,
            busy: None,
            log,
            log_seen: 0,
            log_scroll: ScrollHandle::new(),
            show_settings: false,
            movies: vec![],
            loaded: false,
            fetching: false,
            selected: None,
            select_file_after_scan: None,
            search,
            thumbs: HashMap::new(),
            window: window.window_handle(),
            installed,
            update,
            update_percent: Arc::new(AtomicU8::new(0)),
            next_update_check,
            relaunch: false,
            playing: None,
            trailer: None,
            _subscriptions: subscriptions,
            _poll: poll,
        };
        if this.settings.folder.is_some() {
            this.start_server(cx);
        }
        this
    }

    // MARK: Server

    fn running(&self) -> bool {
        self.server.is_some()
    }

    fn start_server(&mut self, cx: &mut Context<Self>) {
        let (Some(binary), Some(folder)) = (self.binary.clone(), self.settings.folder.clone())
        else {
            return;
        };
        let old = self.server.take();
        let (port, log) = (self.settings.port, self.log.clone());
        self.busy = Some("Starting…");
        self.loaded = false;
        cx.notify();
        cx.spawn(async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move {
                    if let Some(old) = old {
                        old.stop();
                    }
                    ServerProcess::start(&binary, &folder, port, &log)
                })
                .await;
            this.update(cx, |this, cx| {
                this.busy = None;
                match result {
                    Ok(process) => this.server = Some(process),
                    Err(e) => this.log.push(e),
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    fn stop_server(&mut self, cx: &mut Context<Self>) {
        let Some(server) = self.server.take() else {
            return;
        };
        self.busy = Some("Stopping…");
        self.movies.clear();
        self.loaded = false;
        cx.notify();
        cx.spawn(async move |this, cx| {
            cx.background_executor()
                .spawn(async move { server.stop() })
                .await;
            this.update(cx, |this, cx| {
                this.busy = None;
                this.log.push("Stopped sharing.");
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    /// Runs every second: notices a crashed server, refreshes the list and the log.
    fn tick(&mut self, cx: &mut Context<Self>) {
        self.tick_player(cx);
        if let Some(server) = self.server.as_mut()
            && let Some(why) = server.exited()
        {
            self.log.push(why);
            self.server = None;
            self.movies.clear();
            self.loaded = false;
        }
        if self.running() {
            self.refresh(false, cx);
        }
        if self
            .next_update_check
            .is_some_and(|at| Instant::now() >= at)
        {
            self.next_update_check = Some(Instant::now() + updates::CHECK_EVERY);
            self.check_for_updates(false, cx);
        }
        if self.log.len() != self.log_seen || self.log_seen == 500 {
            self.log_seen = self.log.len();
            self.log_scroll.scroll_to_bottom();
        }
        cx.notify();
    }

    /// Fetches the movie list; `rescan` first makes the server look at the folder again.
    fn refresh(&mut self, rescan: bool, cx: &mut Context<Self>) {
        if self.fetching && !rescan {
            return;
        }
        self.fetching = true;
        let port = self.settings.port;
        cx.spawn(async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move {
                    if rescan {
                        api::rescan(port)?;
                    }
                    api::movies(port)
                })
                .await;
            this.update(cx, |this, cx| {
                this.fetching = false;
                if let Ok(movies) = result {
                    this.set_movies(movies, cx);
                }
            })
            .ok();
        })
        .detach();
    }

    fn set_movies(&mut self, movies: Vec<Movie>, cx: &mut Context<Self>) {
        if !self.running() {
            return;
        }
        if let Some(file) = self.select_file_after_scan.take() {
            match movies.iter().find(|m| m.file == file) {
                Some(m) => self.selected = Some(m.id.clone()),
                None => self.select_file_after_scan = Some(file),
            }
        }
        self.movies = movies;
        self.loaded = true;
        self.load_thumbs(cx);
        cx.notify();
    }

    fn load_thumbs(&mut self, cx: &mut Context<Self>) {
        let wanted: Vec<String> = self
            .movies
            .iter()
            .map(|m| m.poster().to_string())
            .chain(self.movies.iter().map(|m| m.backdrop().to_string()))
            .filter(|url| !self.thumbs.contains_key(url))
            .collect();
        let wanted: Vec<String> = {
            let mut seen = std::collections::HashSet::new();
            wanted
                .into_iter()
                .filter(|u| seen.insert(u.clone()))
                .collect()
        };
        if wanted.is_empty() {
            return;
        }
        for url in &wanted {
            self.thumbs.insert(url.clone(), Thumb::Loading);
        }
        let port = self.settings.port;
        cx.spawn(async move |this, cx| {
            // One at a time: the server makes thumbnails with ffmpeg on request.
            for url in wanted {
                let path = url.clone();
                let bytes = cx
                    .background_executor()
                    .spawn(async move { api::bytes(port, &path) })
                    .await;
                let thumb = match bytes {
                    Ok(bytes) => {
                        let format = if bytes.starts_with(b"\x89PNG") {
                            ImageFormat::Png
                        } else {
                            ImageFormat::Jpeg
                        };
                        Thumb::Ready(Arc::new(Image::from_bytes(format, bytes)))
                    }
                    Err(_) => Thumb::Missing,
                };
                let alive = this.update(cx, |this, cx| {
                    this.thumbs.insert(url, thumb);
                    cx.notify();
                });
                if alive.is_err() {
                    break;
                }
            }
        })
        .detach();
    }

    // MARK: Updates

    fn notify(&self, notification: Notification, cx: &mut App) {
        let window = self.window;
        // Deferred: a menu command can arrive while the window is busy.
        cx.defer(move |cx| {
            window
                .update(cx, |_, window, cx| {
                    window.push_notification(notification, cx)
                })
                .ok();
        });
    }

    /// Checks GitHub for a newer version and downloads it. `manual` reports the outcome even
    /// when there's nothing new; scheduled checks stay quiet unless something is downloaded.
    fn check_for_updates(&mut self, manual: bool, cx: &mut Context<Self>) {
        let installed = match (&self.update, &self.installed) {
            (UpdateState::Disabled(why), _) => {
                if manual {
                    self.notify(
                        Notification::info(format!("This copy can't update itself: {why}.")),
                        cx,
                    );
                }
                return;
            }
            (UpdateState::Ready { version, .. }, _) => {
                if manual {
                    self.notify(
                        Notification::info(format!(
                            "Version {version} is ready. Restart MovieStream to finish updating."
                        )),
                        cx,
                    );
                }
                return;
            }
            (state, Some(installed)) if state.can_check() => installed.clone(),
            _ => return, // already checking or downloading
        };
        self.update = UpdateState::Checking;
        cx.notify();
        let percent = self.update_percent.clone();
        cx.spawn(async move |this, cx| {
            let found = cx
                .background_executor()
                .spawn(async move { updates::check() })
                .await;
            let release = match found {
                Ok(Some(release)) => release,
                Ok(None) => {
                    this.update(cx, |this, cx| {
                        this.update = UpdateState::UpToDate;
                        if manual {
                            this.notify(
                                Notification::success(format!(
                                    "MovieStream {} is the latest version.",
                                    updates::CURRENT
                                )),
                                cx,
                            );
                        }
                        cx.notify();
                    })
                    .ok();
                    return;
                }
                Err(e) => {
                    this.update(cx, |this, cx| this.update_failed(e, manual, cx))
                        .ok();
                    return;
                }
            };
            let version = release.version.clone();
            percent.store(0, Ordering::Relaxed);
            this.update(cx, |this, cx| {
                this.log.push(format!("Downloading MovieStream {version}…"));
                this.update = UpdateState::Downloading {
                    version: version.clone(),
                };
                cx.notify();
            })
            .ok();
            let downloaded = cx
                .background_executor()
                .spawn(async move {
                    updates::download(&release, &installed.team, |p| {
                        percent.store(p, Ordering::Relaxed)
                    })
                })
                .await;
            this.update(cx, |this, cx| match downloaded {
                Ok(app) => {
                    this.log.push(format!(
                        "MovieStream {version} is ready. It installs when you quit or restart."
                    ));
                    this.update = UpdateState::Ready { version, app };
                    cx.notify();
                }
                Err(e) => this.update_failed(e, manual, cx),
            })
            .ok();
        })
        .detach();
    }

    fn update_failed(&mut self, error: String, manual: bool, cx: &mut Context<Self>) {
        self.log.push(format!("Update check failed: {error}"));
        if manual {
            self.notify(Notification::error(format!("Couldn't update: {error}")), cx);
        }
        self.update = UpdateState::Failed(error);
        cx.notify();
    }

    fn toggle_auto_update(&mut self, cx: &mut Context<Self>) {
        self.settings.auto_update = !self.settings.auto_update;
        // Save only this setting: a folder given on the command line isn't remembered.
        let mut saved = Settings::load();
        saved.auto_update = self.settings.auto_update;
        saved.save();
        set_menus(self.settings.auto_update, cx);
        self.next_update_check = (self.installed.is_some() && self.settings.auto_update)
            .then(|| Instant::now() + updates::FIRST_CHECK);
    }

    fn restart_to_update(&mut self, cx: &mut Context<Self>) {
        if matches!(self.update, UpdateState::Ready { .. }) {
            self.relaunch = true;
            cx.quit();
        }
    }

    // MARK: Actions

    fn choose_folder(&mut self, cx: &mut Context<Self>) {
        let paths = cx.prompt_for_paths(PathPromptOptions {
            files: false,
            directories: true,
            multiple: false,
            prompt: Some("Use This Folder".into()),
        });
        cx.spawn(async move |this, cx| {
            let Ok(Ok(Some(paths))) = paths.await else {
                return;
            };
            let Some(folder) = paths.into_iter().next() else {
                return;
            };
            this.update(cx, |this, cx| {
                this.settings.folder = Some(folder);
                this.settings.save();
                this.movies.clear();
                this.thumbs.clear();
                this.selected = None;
                this.start_server(cx);
            })
            .ok();
        })
        .detach();
    }

    fn movie_path(&self, movie: &Movie) -> Option<PathBuf> {
        Some(self.settings.folder.as_ref()?.join(&movie.file))
    }

    /// Opens the movie in a player window, `start` seconds in.
    fn play(&mut self, movie: &Movie, start: f64, cx: &mut Context<Self>) {
        if let Some(playing) = &self.playing
            && playing.id == movie.id
            && playing.window.is_open()
        {
            playing.window.focus();
            return;
        }
        // One movie at a time: the one playing stops (and its place is saved).
        if let Some(old) = self.playing.take()
            && let Some((at, duration)) = old.window.position()
        {
            self.save_progress(old.id.clone(), at, duration, cx);
        }
        let url = api::url(self.settings.port, &movie.stream_url);
        match PlayerWindow::movie(&url, &movie.title, start) {
            Some(window) => {
                self.playing = Some(Playing {
                    id: movie.id.clone(),
                    window,
                    last_saved: Instant::now(),
                })
            }
            None => self
                .log
                .push(format!("Couldn't open the player for {}", movie.title)),
        }
    }

    /// Plays from the start, forgetting where it stopped.
    fn start_over(&mut self, movie: &Movie, cx: &mut Context<Self>) {
        let port = self.settings.port;
        let movie = movie.clone();
        cx.spawn(async move |this, cx| {
            let id = movie.id.clone();
            let _ = cx
                .background_executor()
                .spawn(async move { api::set_watched(port, &id, false) })
                .await;
            this.update(cx, |this, cx| this.play(&movie, 0.0, cx)).ok();
        })
        .detach();
    }

    fn show_trailer(&mut self, movie: &Movie) {
        let Some(path) = &movie.trailer_url else {
            return;
        };
        // Replacing the window closes the one before.
        self.trailer = PlayerWindow::trailer(&api::url(self.settings.port, path), &movie.title);
    }

    /// Saves where the movie is every 10 seconds and when its window closes.
    fn tick_player(&mut self, cx: &mut Context<Self>) {
        if self.trailer.as_ref().is_some_and(|t| !t.is_open()) {
            self.trailer = None;
        }
        let Some(playing) = &mut self.playing else {
            return;
        };
        let open = playing.window.is_open();
        if !open || playing.last_saved.elapsed() >= Duration::from_secs(10) {
            playing.last_saved = Instant::now();
            if let Some((at, duration)) = playing.window.position() {
                let id = playing.id.clone();
                self.save_progress(id, at, duration, cx);
            }
        }
        if !open {
            self.playing = None;
        }
    }

    fn save_progress(&mut self, id: String, at: f64, duration: f64, cx: &mut Context<Self>) {
        let port = self.settings.port;
        cx.spawn(async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { api::save_progress(port, &id, at, duration) })
                .await;
            this.update(cx, |this, cx| match result {
                Ok(()) => this.refresh(false, cx),
                Err(e) => this
                    .log
                    .push(format!("Couldn't save where the movie is: {e}")),
            })
            .ok();
        })
        .detach();
    }

    fn set_watched(&mut self, id: String, watched: bool, cx: &mut Context<Self>) {
        let port = self.settings.port;
        cx.spawn(async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { api::set_watched(port, &id, watched) })
                .await;
            this.update(cx, |this, cx| match result {
                Ok(()) => this.refresh(false, cx),
                Err(e) => this.log.push(format!("Couldn't update the movie: {e}")),
            })
            .ok();
        })
        .detach();
    }

    fn open_rename(&mut self, movie: &Movie, window: &mut Window, cx: &mut Context<Self>) {
        let Some(path) = self.movie_path(movie) else {
            return;
        };
        let stem = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
        let companions = files::companions(&path).len();
        let input = cx.new(|cx| InputState::new(window, cx).default_value(stem));
        let view = cx.entity().downgrade();
        let note = match companions {
            0 => "The file keeps its extension.".to_string(),
            1 => "1 subtitle or poster file with the same name is renamed too.".into(),
            _ => "Its subtitle and poster files are renamed too.".into(),
        };
        let focus_once = std::cell::Cell::new(true);
        window.open_dialog(cx, move |dialog, window, cx| {
            if focus_once.replace(false) {
                input.focus_handle(cx).focus(window, cx);
            }
            let submit = {
                let (input, view, path) = (input.clone(), view.clone(), path.clone());
                move |_: &ClickEvent, window: &mut Window, cx: &mut App| {
                    let name = input.read(cx).value().to_string();
                    view.update(cx, |this, cx| this.rename(&path, &name, window, cx))
                        .ok();
                }
            };
            dialog
                .title("Rename movie")
                .w(px(480.))
                .child(
                    v_flex().gap_2().child(Input::new(&input)).child(
                        div()
                            .text_sm()
                            .text_color(cx.theme().muted_foreground)
                            .child(note.clone()),
                    ),
                )
                .footer(
                    h_flex()
                        .gap_2()
                        .justify_end()
                        .child(
                            Button::new("cancel")
                                .label("Cancel")
                                .on_click(|_, window, cx| window.close_dialog(cx)),
                        )
                        .child(
                            Button::new("rename")
                                .primary()
                                .label("Rename")
                                .on_click(submit),
                        ),
                )
        });
    }

    fn rename(&mut self, path: &Path, name: &str, window: &mut Window, cx: &mut Context<Self>) {
        match files::rename(path, name) {
            Ok(new_path) if new_path == path => window.close_dialog(cx),
            Ok(new_path) => {
                window.close_dialog(cx);
                if let Some(rel) = self
                    .settings
                    .folder
                    .as_ref()
                    .and_then(|root| new_path.strip_prefix(root).ok())
                {
                    self.select_file_after_scan = Some(rel.to_string_lossy().into_owned());
                }
                self.log.push(format!("Renamed to {}", new_path.display()));
                self.refresh(true, cx);
            }
            Err(e) => window.push_notification(Notification::error(e), cx),
        }
    }

    fn confirm_trash(&mut self, movie: &Movie, window: &mut Window, cx: &mut Context<Self>) {
        let Some(path) = self.movie_path(movie) else {
            return;
        };
        let extra = files::companions(&path).len();
        let detail = if extra > 0 {
            "Its subtitle and poster files go too. You can put them back from the Trash."
        } else {
            "You can put it back from the Trash."
        };
        let answer = window.prompt(
            PromptLevel::Warning,
            &format!("Move “{}” to the Trash?", movie.title),
            Some(detail),
            &["Move to Trash", "Cancel"],
            cx,
        );
        cx.spawn_in(window, async move |this, cx| {
            if answer.await != Ok(0) {
                return;
            }
            let trash_path = path.clone();
            let result = cx
                .background_executor()
                .spawn(async move { files::trash(&trash_path) })
                .await;
            this.update_in(cx, |this, window, cx| match result {
                Ok(()) => {
                    this.log
                        .push(format!("Moved {} to the Trash", path.display()));
                    this.selected = None;
                    this.refresh(true, cx);
                }
                Err(e) => window.push_notification(
                    Notification::error(format!("Couldn't move it to the Trash: {e}")),
                    cx,
                ),
            })
            .ok();
        })
        .detach();
    }

    // MARK: Views

    /// The row above the library: search (when there are movies), an update that's ready,
    /// and Settings.
    fn top_row(&self, with_search: bool, cx: &mut Context<Self>) -> Div {
        title_bar()
            .when(with_search, |row| {
                row.child(
                    h_flex()
                        .w(px(280.))
                        .h(px(34.))
                        .px_2()
                        .rounded_full()
                        .border_1()
                        .border_color(white().opacity(0.16))
                        .bg(white().opacity(0.08))
                        .child(Input::new(&self.search).appearance(false)),
                )
                .child(
                    div()
                        .text_sm()
                        .text_color(cx.theme().muted_foreground)
                        .child(match self.movies.len() {
                            1 => "1 movie".to_string(),
                            n => format!("{n} movies"),
                        }),
                )
            })
            .child(drag_area())
            .when_some(
                match &self.update {
                    UpdateState::Ready { version, .. } => Some(version.clone()),
                    _ => None,
                },
                |row, version| {
                    row.child(
                        glass_button(
                            "restart-update",
                            format!("Restart to Update to {version}"),
                            Glass::Go,
                        )
                        .on_click(cx.listener(|this, _, _, cx| this.restart_to_update(cx))),
                    )
                },
            )
            .when(!self.running() && self.busy.is_none(), |row| {
                row.child(
                    div()
                        .text_sm()
                        .text_color(cx.theme().warning)
                        .child("Not sharing"),
                )
            })
            .child(
                glass_button("settings", "Settings", Glass::Plain).on_click(cx.listener(
                    |this, _, _, cx| {
                        this.show_settings = true;
                        this.log_scroll.scroll_to_bottom();
                        cx.notify();
                    },
                )),
            )
    }

    fn render_settings(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme();
        let muted = theme.muted_foreground;
        let card = |title: &str| {
            glass_panel()
                .flex()
                .flex_col()
                .gap_3()
                .p_5()
                .child(div().text_lg().font_semibold().child(title.to_string()))
        };
        let note = |text: String| div().text_sm().text_color(muted).child(text);

        let (dot, status) = match (self.busy, self.running()) {
            (Some(text), _) => (theme.warning, text.to_string()),
            (None, true) => (
                theme.success,
                match server::lan_url(self.settings.port) {
                    Some(url) => format!("Sharing at {url}"),
                    None => format!("Sharing on port {}", self.settings.port),
                },
            ),
            (None, false) => (muted, "Not sharing".to_string()),
        };
        let can_start = self.binary.is_some() && self.settings.folder.is_some();
        let sharing = card("Sharing")
            .child(
                h_flex()
                    .gap_2()
                    .child(div().size_2p5().rounded_full().bg(dot))
                    .child(div().font_medium().child(status)),
            )
            .child(note(
                "Apple TVs on your network find it by themselves. Phones and laptops can \
                 open the address in a browser."
                    .into(),
            ))
            .child(
                h_flex()
                    .gap_2()
                    .child(if self.running() {
                        let idle = self.busy.is_none();
                        glass_button("toggle", "Stop Sharing", Glass::Destructive)
                            .when(!idle, |b| b.opacity(0.4))
                            .when(idle, |b| {
                                b.on_click(cx.listener(|this, _, _, cx| this.stop_server(cx)))
                            })
                    } else {
                        let ok = can_start && self.busy.is_none();
                        glass_button("toggle", "Start Sharing", Glass::Prominent)
                            .when(!ok, |b| b.opacity(0.4))
                            .when(ok, |b| {
                                b.on_click(cx.listener(|this, _, _, cx| this.start_server(cx)))
                            })
                    })
                    .when(self.running(), |row| {
                        let url = format!("http://localhost:{}", self.settings.port);
                        row.child(
                            glass_button("browser", "Open in Browser", Glass::Plain)
                                .on_click(move |_, _, cx| cx.open_url(&url)),
                        )
                    }),
            );

        let folder = card("Movies Folder")
            .child(
                div().font_medium().child(
                    self.settings
                        .folder
                        .as_ref()
                        .map(|f| display_path(f))
                        .unwrap_or_else(|| "No folder chosen".into()),
                ),
            )
            .child(note(
                "Movies in this folder and the folders inside it are shared. The files are \
                 never changed: copies Apple TV can play are kept separately."
                    .into(),
            ))
            .child(
                h_flex().gap_2().child(
                    glass_button("folder", "Choose Folder…", Glass::Plain)
                        .on_click(cx.listener(|this, _, _, cx| this.choose_folder(cx))),
                ),
            );

        let update_text = match &self.update {
            UpdateState::Disabled(why) => {
                let mut chars = why.chars();
                chars
                    .next()
                    .map(|c| c.to_uppercase().chain(chars).collect())
                    .unwrap_or_default()
            }
            UpdateState::Idle => String::new(),
            UpdateState::Checking => "Checking…".into(),
            UpdateState::UpToDate => "This is the latest version.".into(),
            UpdateState::Downloading { version } => format!(
                "Downloading {version}… {}%",
                self.update_percent.load(Ordering::Relaxed)
            ),
            UpdateState::Ready { version, .. } => {
                format!("{version} is ready. It's installed when you quit or restart.")
            }
            UpdateState::Failed(why) => format!("Couldn't update: {why}"),
        };
        let can_update = self.installed.is_some();
        let updates = card("Updates")
            .child(
                div()
                    .font_medium()
                    .child(format!("MovieStream {}", updates::CURRENT)),
            )
            .when(!update_text.is_empty(), |c| c.child(note(update_text)))
            .child(
                h_flex()
                    .gap_4()
                    .child(match &self.update {
                        UpdateState::Ready { version, .. } => glass_button(
                            "update",
                            format!("Restart to Update to {version}"),
                            Glass::Go,
                        )
                        .on_click(cx.listener(|this, _, _, cx| this.restart_to_update(cx))),
                        _ => {
                            let ok = can_update && self.update.can_check();
                            glass_button("update", "Check for Updates", Glass::Plain)
                                .when(!ok, |b| b.opacity(0.4))
                                .when(ok, |b| {
                                    b.on_click(cx.listener(|this, _, _, cx| {
                                        this.check_for_updates(true, cx)
                                    }))
                                })
                        }
                    })
                    .child(
                        Switch::new("auto-update")
                            .checked(self.settings.auto_update)
                            .disabled(!can_update)
                            .label("Check automatically")
                            .on_click(
                                cx.listener(|this, _: &bool, _, cx| this.toggle_auto_update(cx)),
                            ),
                    ),
            );

        let log = card("Server Log").child(
            div()
                .id("log")
                .h(px(260.))
                .overflow_y_scroll()
                .track_scroll(&self.log_scroll)
                .p_3()
                .rounded_xl()
                .bg(black().opacity(0.3))
                .border_1()
                .border_color(white().opacity(0.06))
                .font_family("Menlo")
                .text_xs()
                .text_color(muted)
                .children(self.log.lines().into_iter().map(|line| div().child(line))),
        );

        v_flex()
            .flex_1()
            .min_h_0()
            .child(
                title_bar()
                    .child(glass_button("back", "‹ All Movies", Glass::Plain).on_click(
                        cx.listener(|this, _, _, cx| {
                            this.show_settings = false;
                            cx.notify();
                        }),
                    ))
                    .child(div().text_xl().font_bold().child("Settings"))
                    .child(drag_area()),
            )
            .child(
                v_flex()
                    .id("settings")
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .px_8()
                    .pt_3()
                    .pb_8()
                    .child(
                        v_flex()
                            .max_w(px(760.))
                            .gap_5()
                            .child(sharing)
                            .child(folder)
                            .child(updates)
                            .child(log),
                    ),
            )
    }

    fn render_empty(
        &self,
        title: &str,
        detail: &str,
        button: Option<Stateful<Div>>,
        cx: &App,
    ) -> Div {
        v_flex()
            .flex_1()
            .items_center()
            .justify_center()
            .gap_2()
            .p_8()
            .child(div().text_lg().font_semibold().child(title.to_string()))
            .child(
                div()
                    .max_w(px(420.))
                    .text_center()
                    .text_color(cx.theme().muted_foreground)
                    .child(detail.to_string()),
            )
            .children(button.map(|b| div().mt_2().child(b)))
    }

    fn render_library(&self, window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        if self.settings.folder.is_none() {
            let empty = self.render_empty(
                "Choose your movies folder",
                "Pick the folder that holds your movies. Apple TVs on your network can then play them.",
                Some(
                    glass_button("choose", "Choose Folder…", Glass::Prominent)
                        .on_click(cx.listener(|this, _, _, cx| this.choose_folder(cx))),
                ),
                cx,
            );
            return v_flex()
                .flex_1()
                .child(self.top_row(false, cx))
                .child(empty)
                .into_any_element();
        }
        if !self.running() || !self.loaded {
            let starting = self.busy.is_some() || self.running();
            let (title, detail) = if starting {
                ("Starting…", "Reading your movies folder.")
            } else {
                (
                    "Not sharing",
                    "Start sharing to make your movies available on your network and manage them here.",
                )
            };
            let start = (!starting && self.binary.is_some()).then(|| {
                glass_button("start", "Start Sharing", Glass::Prominent)
                    .on_click(cx.listener(|this, _, _, cx| this.start_server(cx)))
            });
            let empty = self.render_empty(title, detail, start, cx);
            return v_flex()
                .flex_1()
                .child(self.top_row(false, cx))
                .child(empty)
                .into_any_element();
        }
        if self.movies.is_empty() {
            let empty = self.render_empty(
                "No movies yet",
                "Copy movie files into the folder; they show up here within half a minute.",
                None,
                cx,
            );
            return v_flex()
                .flex_1()
                .child(self.top_row(false, cx))
                .child(empty)
                .into_any_element();
        }
        if let Some(movie) = self
            .selected
            .as_ref()
            .and_then(|id| self.movies.iter().find(|m| &m.id == id))
        {
            return self.render_details(movie, window, cx).into_any_element();
        }

        let query = self.search.read(cx).value().to_lowercase();
        let mut page = v_flex()
            .id("browse")
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .px_8()
            .pt_4()
            .pb_6()
            .gap_8();

        if !query.is_empty() {
            let found: Vec<&Movie> = self
                .movies
                .iter()
                .filter(|m| {
                    m.title.to_lowercase().contains(&query)
                        || m.file.to_lowercase().contains(&query)
                })
                .collect();
            page = page.child(if found.is_empty() {
                self.render_empty("Nothing found", "No movie matches that search.", None, cx)
                    .into_any_element()
            } else {
                self.section("Results", self.grid(found, cx).into_any_element())
                    .into_any_element()
            });
            return v_flex()
                .flex_1()
                .min_h_0()
                .child(self.top_row(true, cx))
                .child(page)
                .into_any_element();
        }

        let mut continuing: Vec<&Movie> = self
            .movies
            .iter()
            .filter(|m| m.resume_at().is_some())
            .collect();
        continuing.sort_by_key(|m| std::cmp::Reverse(m.watched_at.unwrap_or(0)));
        if !continuing.is_empty() {
            let row = self.shelf(
                "continue",
                continuing
                    .into_iter()
                    .map(|m| self.wide_card(m, cx).into_any_element())
                    .collect(),
            );
            page = page.child(self.section("Continue Watching", row.into_any_element()));
        }
        if self.movies.len() > 8 {
            let mut recent: Vec<&Movie> = self.movies.iter().collect();
            recent.sort_by_key(|m| std::cmp::Reverse(m.added));
            let row = self.shelf(
                "recent",
                recent
                    .into_iter()
                    .take(12)
                    .map(|m| self.poster_card(m, "recent", cx).into_any_element())
                    .collect(),
            );
            page = page.child(self.section("Recently Added", row.into_any_element()));
        }
        let all = self.grid(self.movies.iter().collect(), cx);
        v_flex()
            .flex_1()
            .min_h_0()
            .child(self.top_row(true, cx))
            .child(page.child(self.section("All Movies", all.into_any_element())))
            .into_any_element()
    }

    fn section(&self, title: &str, content: AnyElement) -> Div {
        v_flex()
            .gap_3()
            .child(div().text_xl().font_bold().child(title.to_string()))
            .child(content)
    }

    /// A row that scrolls sideways, like the TV's.
    fn shelf(&self, id: &'static str, cards: Vec<AnyElement>) -> Stateful<Div> {
        h_flex()
            .id(id)
            .gap_6()
            .items_start()
            .overflow_x_scroll()
            .pb_2()
            .children(cards)
    }

    fn grid(&self, movies: Vec<&Movie>, cx: &mut Context<Self>) -> Div {
        h_flex()
            .flex_wrap()
            .items_start()
            .gap_x_6()
            .gap_y_6()
            .children(
                movies
                    .into_iter()
                    .map(|m| self.poster_card(m, "all", cx).into_any_element()),
            )
    }

    fn image(&self, url: &str) -> Option<Arc<Image>> {
        match self.thumbs.get(url) {
            Some(Thumb::Ready(image)) => Some(image.clone()),
            _ => None,
        }
    }

    /// A picture that fills `w`×`h`. Without TMDB's picture it's a frame from the video with
    /// the title on it, as on the TV. Shows progress and a checkmark once watched.
    fn artwork(&self, movie: &Movie, url: &str, w: f32, h: f32) -> Div {
        let from_tmdb =
            Some(url) == movie.poster_url.as_deref() || Some(url) == movie.backdrop_url.as_deref();
        let image = self.image(url);
        let titled = !from_tmdb || image.is_none();
        div()
            .relative()
            .w(px(w))
            .h(px(h))
            .flex_none()
            .rounded_xl()
            .overflow_hidden()
            .bg(linear_gradient(
                160.,
                linear_color_stop(hsla(0.68, 0.45, 0.32, 1.), 0.),
                linear_color_stop(black(), 1.),
            ))
            .when_some(image, |d, image| {
                d.child(
                    img(image)
                        .absolute()
                        .size_full()
                        .object_fit(ObjectFit::Cover),
                )
            })
            .when(titled, |d| {
                d.child(div().absolute().size_full().bg(linear_gradient(
                    180.,
                    linear_color_stop(transparent_black(), 0.45),
                    linear_color_stop(black().opacity(0.85), 1.),
                )))
                .child(
                    div()
                        .absolute()
                        .left_0()
                        .right_0()
                        .bottom_0()
                        .px_3()
                        .pb(px(if movie.watched_fraction().is_some() {
                            20.
                        } else {
                            12.
                        }))
                        .text_color(white())
                        .font_semibold()
                        .when(w >= 300., |d| d.text_lg())
                        .line_clamp(3)
                        .child(movie.title.clone()),
                )
            })
            .when_some(movie.watched_fraction(), |d, fraction| {
                d.child(
                    div()
                        .absolute()
                        .left_3()
                        .right_3()
                        .bottom_2()
                        .child(progress_bar(fraction)),
                )
            })
            .when(movie.watched && movie.resume_at().is_none(), |d| {
                d.child(
                    div()
                        .absolute()
                        .top_2()
                        .right_2()
                        .size_7()
                        .rounded_full()
                        .flex()
                        .items_center()
                        .justify_center()
                        .bg(black().opacity(0.6))
                        .text_color(white())
                        .text_sm()
                        .font_bold()
                        .child("✓"),
                )
            })
    }

    fn open(
        &self,
        id: &str,
        cx: &mut Context<Self>,
    ) -> impl Fn(&ClickEvent, &mut Window, &mut App) + 'static {
        let id = id.to_string();
        cx.listener(move |this, _, _, cx| {
            this.selected = Some(id.clone());
            cx.notify();
        })
    }

    fn poster_card(&self, movie: &Movie, list: &str, cx: &mut Context<Self>) -> impl IntoElement {
        let muted = cx.theme().muted_foreground;
        let subtitle = match movie.resume_at() {
            Some(_) => watch_state(movie),
            None => year_and_length(movie),
        };
        v_flex()
            .id(SharedString::from(format!("{list}-{}", movie.id)))
            .w(px(POSTER_W))
            .flex_none()
            .gap_1p5()
            .cursor_pointer()
            .on_click(self.open(&movie.id, cx))
            .child(
                div()
                    .rounded_xl()
                    .border_2()
                    .border_color(transparent_black())
                    .shadow_lg()
                    .hover(|d| d.border_color(white().opacity(0.9)))
                    .child(self.artwork(movie, movie.poster(), POSTER_W - 4., POSTER_H)),
            )
            .child(
                v_flex()
                    .px_0p5()
                    .child(
                        div()
                            .text_sm()
                            .font_medium()
                            .truncate()
                            .child(movie.title.clone()),
                    )
                    .child(div().text_xs().text_color(muted).truncate().child(subtitle)),
            )
    }

    fn wide_card(&self, movie: &Movie, cx: &mut Context<Self>) -> impl IntoElement {
        let muted = cx.theme().muted_foreground;
        v_flex()
            .id(SharedString::from(format!("continue-{}", movie.id)))
            .w(px(WIDE_W))
            .flex_none()
            .gap_1p5()
            .cursor_pointer()
            .on_click(self.open(&movie.id, cx))
            .child(
                div()
                    .rounded_xl()
                    .border_2()
                    .border_color(transparent_black())
                    .shadow_lg()
                    .hover(|d| d.border_color(white().opacity(0.9)))
                    .child(self.artwork(movie, movie.backdrop(), WIDE_W - 4., WIDE_H)),
            )
            .child(
                v_flex()
                    .px_0p5()
                    .child(
                        div()
                            .text_sm()
                            .font_medium()
                            .truncate()
                            .child(movie.title.clone()),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(muted)
                            .truncate()
                            .child(watch_state(movie)),
                    ),
            )
    }

    /// The whole window for one movie, like the TV's detail screen.
    fn render_details(
        &self,
        movie: &Movie,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme();
        let background = theme.background;
        let soft = white().opacity(0.75);
        let path = self.movie_path(movie);
        let details = [
            year_and_length(movie),
            movie
                .genres
                .iter()
                .take(3)
                .cloned()
                .collect::<Vec<_>>()
                .join(", "),
            movie
                .rating
                .map(|r| format!("★ {r:.1}"))
                .unwrap_or_default(),
        ]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" · ");
        let watched = movie.watched && movie.resume_at().is_none();

        div()
            .relative()
            .flex_1()
            .min_h_0()
            .overflow_hidden()
            .when_some(self.image(movie.backdrop()), |d, image| {
                d.child(img(image).absolute().size_full().object_fit(ObjectFit::Cover))
            })
            // Darker toward the bottom and the left, where the text is.
            .child(div().absolute().size_full().bg(linear_gradient(
                180.,
                linear_color_stop(transparent_black(), 0.25),
                linear_color_stop(background, 1.),
            )))
            .child(div().absolute().size_full().bg(linear_gradient(
                90.,
                linear_color_stop(background.opacity(0.85), 0.),
                linear_color_stop(transparent_black(), 0.65),
            )))
            .child(
                title_bar()
                    .absolute()
                    .top_0()
                    .left_0()
                    .right_0()
                    .child(glass_button("back", "‹ All Movies", Glass::Plain).on_click(
                        cx.listener(|this, _, _, cx| {
                            this.selected = None;
                            cx.notify();
                        }),
                    ))
                    .child(drag_area()),
            )
            .child(
                v_flex()
                    .absolute()
                    .left_0()
                    .bottom_0()
                    .px_10()
                    .pb_8()
                    .max_w(px(720.))
                    .gap_3()
                    .text_color(white())
                    .child(
                        div()
                            .text_3xl()
                            .font_bold()
                            .line_clamp(2)
                            .child(movie.title.clone()),
                    )
                    .when(!details.is_empty(), |col| {
                        col.child(div().text_color(soft).child(details))
                    })
                    .when_some(movie.tagline.clone().filter(|t| !t.is_empty()), |col, t| {
                        col.child(div().italic().text_color(soft).child(t))
                    })
                    .when_some(movie.overview.clone().filter(|o| !o.is_empty()), |col, o| {
                        col.child(div().text_sm().line_clamp(5).child(o))
                    })
                    .map(|col| match movie.watched_fraction() {
                        Some(fraction) => col.child(
                            h_flex()
                                .gap_3()
                                .child(div().w(px(220.)).child(progress_bar(fraction)))
                                .child(div().text_sm().text_color(soft).child(watch_state(movie))),
                        ),
                        None if watched => col.child(
                            div().text_sm().text_color(soft).child("✓ Watched"),
                        ),
                        None => col,
                    })
                    .when(!movie.playable(), |col| {
                        col.child(div().text_sm().text_color(soft).child(
                            if movie.status == "failed" {
                                "This file can't be played.".to_string()
                            } else {
                                format!(
                                    "Getting this movie ready to play… {}%",
                                    (movie.progress * 100.0).round()
                                )
                            },
                        ))
                    })
                    .child(
                        h_flex()
                            .pt_2()
                            .gap_2()
                            .flex_wrap()
                            .when(movie.playable(), |row| {
                                let resume = movie.resume_at();
                                let label = match resume {
                                    Some(at) => format!("▶ Resume from {}", timestamp(at)),
                                    None => "▶ Play".to_string(),
                                };
                                let m = movie.clone();
                                row.child(glass_button("play", label, Glass::Prominent).on_click(
                                    cx.listener(move |this, _, _, cx| {
                                        this.play(&m, resume.unwrap_or(0.0), cx)
                                    }),
                                ))
                                .when(resume.is_some(), |row| {
                                    let m = movie.clone();
                                    row.child(
                                        glass_button("start-over", "Start Over", Glass::Plain)
                                            .on_click(cx.listener(move |this, _, _, cx| {
                                                this.start_over(&m, cx)
                                            })),
                                    )
                                })
                            })
                            .when(movie.trailer_url.is_some(), |row| {
                                let m = movie.clone();
                                row.child(glass_button("trailer", "Trailer", Glass::Plain).on_click(
                                    cx.listener(move |this, _, _, _| this.show_trailer(&m)),
                                ))
                            })
                            .child({
                                let id = movie.id.clone();
                                glass_button(
                                    "watched",
                                    if watched {
                                        "Mark as Unwatched"
                                    } else {
                                        "Mark as Watched"
                                    },
                                    Glass::Plain,
                                )
                                .on_click(cx.listener(move |this, _, _, cx| {
                                        this.set_watched(id.clone(), !watched, cx)
                                    }))
                            }),
                    )
                    .child(
                        h_flex()
                            .gap_2()
                            .flex_wrap()
                            .child(glass_button("rename", "Rename…", Glass::Plain).on_click({
                                let movie = movie.clone();
                                cx.listener(move |this, _, window, cx| {
                                    this.open_rename(&movie, window, cx)
                                })
                            }))
                            .child(glass_button("reveal", "Show in Finder", Glass::Plain).on_click(
                                move |_, _, cx| {
                                    if let Some(path) = &path {
                                        cx.reveal_path(path);
                                    }
                                },
                            ))
                            .child(glass_button("trash", "Move to Trash…", Glass::Destructive).on_click({
                                let movie = movie.clone();
                                cx.listener(move |this, _, window, cx| {
                                    this.confirm_trash(&movie, window, cx)
                                })
                            })),
                    )
                    .when(movie.overview.is_some(), |col| {
                        col.child(div().text_xs().text_color(white().opacity(0.5)).child(
                            "This product uses the TMDB API but is not endorsed or certified by TMDB.",
                        ))
                    }),
            )
    }
}

impl Render for MoviesServer {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        v_flex()
            .size_full()
            .bg(TINT)
            .text_color(cx.theme().foreground)
            .child(if self.show_settings {
                self.render_settings(cx).into_any_element()
            } else {
                self.render_library(window, cx)
            })
    }
}

/// The dark wash over the blurred desktop, so text stays readable on any wallpaper.
const TINT: Hsla = Hsla {
    h: 0.62,
    s: 0.18,
    l: 0.07,
    a: 0.72,
};

#[derive(Clone, Copy, PartialEq)]
enum Glass {
    /// Clear glass, for most buttons.
    Plain,
    /// The main thing to do: bright and solid.
    Prominent,
    /// Clear glass with red text.
    Destructive,
    /// Green, for a ready update.
    Go,
}

/// A capsule button in the Liquid Glass style: a light sheen from the top and a thin bright
/// edge.
fn glass_button(
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    kind: Glass,
) -> Stateful<Div> {
    let sheen = |top: f32, bottom: f32| {
        linear_gradient(
            180.,
            linear_color_stop(white().opacity(top), 0.),
            linear_color_stop(white().opacity(bottom), 1.),
        )
    };
    let button = div()
        .id(id.into())
        .flex()
        .flex_none()
        .items_center()
        .justify_center()
        .h(px(34.))
        .px_4()
        .rounded_full()
        .border_1()
        .text_sm()
        .font_medium()
        .cursor_pointer()
        .shadow_sm()
        .child(label.into());
    match kind {
        Glass::Plain | Glass::Destructive => button
            .bg(sheen(0.17, 0.07))
            .border_color(white().opacity(0.22))
            .text_color(if kind == Glass::Destructive {
                hsla(0.0, 0.9, 0.72, 1.)
            } else {
                white()
            })
            .hover(move |s| s.bg(sheen(0.26, 0.12)))
            .active(move |s| s.bg(sheen(0.32, 0.16))),
        Glass::Prominent => button
            .bg(white().opacity(0.92))
            .border_color(white())
            .text_color(hsla(0., 0., 0.08, 1.))
            .hover(|s| s.bg(white()))
            .active(|s| s.bg(white().opacity(0.8))),
        Glass::Go => button
            .bg(linear_gradient(
                180.,
                linear_color_stop(hsla(0.38, 0.62, 0.5, 0.95), 0.),
                linear_color_stop(hsla(0.38, 0.62, 0.4, 0.95), 1.),
            ))
            .border_color(hsla(0.38, 0.6, 0.7, 0.6))
            .text_color(white()),
    }
}

/// A rounded pane of frosted glass.
fn glass_panel() -> Div {
    div()
        .rounded(px(22.))
        .border_1()
        .border_color(white().opacity(0.13))
        .bg(linear_gradient(
            160.,
            linear_color_stop(white().opacity(0.1), 0.),
            linear_color_stop(white().opacity(0.035), 1.),
        ))
        .shadow_lg()
}

/// The strip at the top of each page, beside the window buttons: the window has no title bar
/// of its own, so the content runs to the top like other Liquid Glass apps.
fn title_bar() -> Div {
    h_flex()
        .h(px(58.))
        .flex_none()
        .pl(px(92.))
        .pr_6()
        .gap_3()
        .items_center()
}

/// Empty space in a title bar: drags the window, and double-clicking zooms it.
fn drag_area() -> Div {
    div()
        .flex_1()
        .h_full()
        .on_mouse_down(MouseButton::Left, |event, window, _| {
            if event.click_count == 2 {
                window.zoom_window();
            } else {
                window.start_window_move();
            }
        })
}

const POSTER_W: f32 = 164.;
const POSTER_H: f32 = 240.;
const WIDE_W: f32 = 324.;
const WIDE_H: f32 = 180.;

/// A thin white bar, as on the TV.
fn progress_bar(fraction: f32) -> Div {
    div()
        .h_1()
        .w_full()
        .rounded_full()
        .bg(white().opacity(0.3))
        .child(
            div()
                .h_full()
                .w(relative(fraction.max(0.02)))
                .rounded_full()
                .bg(white()),
        )
}

/// "Watched", "1 h 12 min left", or nothing.
fn watch_state(movie: &Movie) -> String {
    match movie.resume_at() {
        Some(at) if movie.duration > at => format!("{} left", format_duration(movie.duration - at)),
        Some(_) => String::new(),
        None if movie.watched => "Watched".into(),
        None => String::new(),
    }
}

/// "1:02:05" or "12:40"
fn timestamp(seconds: f64) -> String {
    let t = seconds.max(0.0) as u64;
    let (h, m, s) = (t / 3600, t / 60 % 60, t % 60);
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m}:{s:02}")
    }
}

/// "1999 · 2 h 16 min"
fn year_and_length(movie: &Movie) -> String {
    [
        movie.year.map(|y| y.to_string()).unwrap_or_default(),
        format_duration(movie.duration),
    ]
    .into_iter()
    .filter(|s| !s.is_empty())
    .collect::<Vec<_>>()
    .join(" · ")
}

fn format_duration(seconds: f64) -> String {
    let minutes = (seconds / 60.0).round() as u64;
    match minutes {
        0 => String::new(),
        m if m < 60 => format!("{m} min"),
        m => format!("{} h {} min", m / 60, m % 60),
    }
}

fn display_path(path: &Path) -> String {
    match dirs::home_dir().and_then(|home| path.strip_prefix(home).ok().map(Path::to_path_buf)) {
        Some(rest) => format!("~/{}", rest.display()),
        None => path.display().to_string(),
    }
}
