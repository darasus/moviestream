//! MovieStream: a Mac app that runs the moviestream server and manages the movie files.

mod api;
mod controls;
mod files;
mod menu_bar;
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

use api::{Episode, Movie};
use gpui_kit::{
    component::{
        ActiveTheme as _, Disableable as _, Icon, IconName, StyledExt as _, Theme, ThemeMode,
        WindowExt as _,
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
        FindMovie,
        CloseWindow,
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
    let app = gpui_kit::application();
    app.on_reopen(|cx| with_view(cx, MoviesServer::show_window));
    app.with_assets(gpui_kit::assets::Assets)
        .run(|cx: &mut App| {
            gpui_kit::init(cx);
            // Dark like the Apple TV app, whatever the Mac's appearance.
            Theme::change(ThemeMode::Dark, None, cx);
            let root = &mut Theme::global_mut(cx).tokens.background;
            root.color = transparent_black();
            root.background = transparent_black().into();

            cx.bind_keys([
                KeyBinding::new("cmd-f", FindMovie, None),
                KeyBinding::new("cmd-w", CloseWindow, None),
                KeyBinding::new("cmd-q", Quit, None),
                KeyBinding::new("cmd-,", OpenSettings, None),
            ]);
            cx.on_action(|_: &FindMovie, cx| {
                with_view(cx, |this, cx| {
                    if this.running() && !this.movies.is_empty() {
                        this.show_window(cx);
                        this.show_settings = false;
                        this.series = None;
                        this.selected = None;
                        this.autoplay = None;
                        let search = this.search.clone();
                        let window = this.window;
                        cx.defer(move |cx| {
                            let _ = window.update(cx, |_, window, cx| {
                                search.focus_handle(cx).focus(window, cx);
                            });
                        });
                        cx.notify();
                    }
                })
            });
            cx.on_action(|_: &OpenSettings, cx| {
                with_view(cx, |this, cx| {
                    this.show_window(cx);
                    this.show_settings = true;
                    this.autoplay = None;
                    this.storage_action("", cx);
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
                menu_bar::keep_running_on_close(window, cx);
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
    last_position: Option<f64>,
}

#[derive(Clone, Copy, PartialEq, Default)]
enum Filter {
    #[default]
    All,
    Unwatched,
    Continuing,
    Watched,
}

impl Filter {
    fn matches(self, movie: &Movie) -> bool {
        match self {
            Self::All => true,
            Self::Unwatched => !movie.watched && movie.resume_at().is_none(),
            Self::Continuing => movie.resume_at().is_some(),
            Self::Watched => movie.watched && movie.resume_at().is_none(),
        }
    }
}

/// Only browsing by show collapses episodes. Playback always uses the original file.
#[derive(Clone, Copy)]
struct Title<'a> {
    movie: &'a Movie,
    series: Option<&'a Episode>,
}

impl<'a> Title<'a> {
    fn single(movie: &'a Movie) -> Self {
        Self {
            movie,
            series: None,
        }
    }

    fn search(movie: &'a Movie, query: &str) -> Option<Self> {
        if let Some(e) = &movie.episode
            && e.count > 1
            && e.series.to_lowercase().contains(query)
        {
            return e.first.then_some(Self {
                movie,
                series: Some(e),
            });
        }
        (query.is_empty()
            || movie.title.to_lowercase().contains(query)
            || movie.file.to_lowercase().contains(query)
            || movie
                .genres
                .iter()
                .any(|g| g.to_lowercase().contains(query)))
        .then_some(Self::single(movie))
    }

    fn name(self) -> &'a str {
        self.series.map_or(&self.movie.title, |e| &e.series)
    }

    fn added(self) -> i64 {
        self.series.map_or(self.movie.added, |e| e.latest_added)
    }
}

struct MoviesServer {
    library: bool,
    filter: Filter,
    featured: usize,
    browse_scroll: ScrollHandle,
    continue_scroll: ScrollHandle,
    recent_scroll: ScrollHandle,
    mark: Arc<Image>,
    horizon: Arc<Image>,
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
    series: Option<String>,
    series_scroll: ScrollHandle,
    autoplay: Option<String>,
    storage: controls::StoragePanel,
    select_file_after_scan: Option<String>,
    search: Entity<InputState>,
    thumbs: HashMap<String, Thumb>,
    window: AnyWindowHandle,
    visible: bool,
    menu_bar: menu_bar::MenuBar,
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
        let search = cx.new(|cx| InputState::new(window, cx).placeholder("Search titles"));
        let subscriptions = vec![
            cx.observe_window_visibility(window, |this, visibility, _, cx| {
                this.visible = visibility.is_visible();
                if !this.visible {
                    this.autoplay = None;
                }
                if this.visible && this.running() {
                    this.refresh(false, cx);
                }
            }),
            cx.subscribe(&search, |this, _, event: &InputEvent, cx| {
                if matches!(event, InputEvent::Change) {
                    this.browse_scroll.scroll_to_item(0);
                }
                cx.notify()
            }),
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
            library: false,
            filter: Filter::All,
            featured: 0,
            browse_scroll: ScrollHandle::new(),
            continue_scroll: ScrollHandle::new(),
            recent_scroll: ScrollHandle::new(),
            mark: Arc::new(Image::from_bytes(
                ImageFormat::Svg,
                include_bytes!("../../server/web/mark.svg").to_vec(),
            )),
            horizon: Arc::new(Image::from_bytes(
                ImageFormat::Jpeg,
                include_bytes!("../../server/web/horizon.jpg").to_vec(),
            )),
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
            series: None,
            series_scroll: ScrollHandle::new(),
            autoplay: None,
            storage: Default::default(),
            select_file_after_scan: None,
            search,
            thumbs: HashMap::new(),
            window: window.window_handle(),
            visible: window.is_visible(),
            menu_bar: menu_bar::MenuBar::new(cx),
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
        if this.can_start() {
            this.start_server(cx);
        } else {
            this.sharing_changed(cx);
        }
        this
    }

    fn show_window(&mut self, cx: &mut Context<Self>) {
        let window = self.window;
        cx.defer(move |cx| {
            cx.activate(true);
            let _ = window.update(cx, |_, window, _| window.activate_window());
        });
    }

    // MARK: Server

    fn running(&self) -> bool {
        self.server.is_some()
    }

    fn can_start(&self) -> bool {
        self.binary.is_some() && self.settings.folder.is_some() && self.busy.is_none()
    }

    fn toggle_sharing(&mut self, cx: &mut Context<Self>) {
        if self.running() {
            self.stop_server(cx);
        } else if self.can_start() {
            self.start_server(cx);
        }
    }

    fn open_in_browser(&mut self, cx: &mut Context<Self>) {
        if self.running() {
            cx.open_url(&format!("http://localhost:{}", self.settings.port));
        }
    }

    fn sharing_changed(&self, cx: &mut Context<Self>) {
        self.menu_bar
            .update(self.running(), self.can_start(), self.busy);
        cx.notify();
    }

    fn start_server(&mut self, cx: &mut Context<Self>) {
        let (Some(binary), Some(folder)) = (self.binary.clone(), self.settings.folder.clone())
        else {
            return;
        };
        self.storage = Default::default();
        let old = self.server.take();
        let (port, log) = (self.settings.port, self.log.clone());
        self.busy = Some("Starting…");
        self.loaded = false;
        self.sharing_changed(cx);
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
                this.sharing_changed(cx);
            })
            .ok();
        })
        .detach();
    }

    fn stop_server(&mut self, cx: &mut Context<Self>) {
        let Some(server) = self.server.take() else {
            return;
        };
        self.autoplay = None;
        self.busy = Some("Stopping…");
        self.movies.clear();
        self.loaded = false;
        self.sharing_changed(cx);
        cx.spawn(async move |this, cx| {
            cx.background_executor()
                .spawn(async move { server.stop() })
                .await;
            this.update(cx, |this, cx| {
                this.busy = None;
                this.log.push("Stopped sharing.");
                this.sharing_changed(cx);
            })
            .ok();
        })
        .detach();
    }

    /// Runs every second: notices a crashed server, refreshes the list and the log.
    fn tick(&mut self, cx: &mut Context<Self>) {
        self.tick_player(cx);
        if self.show_settings
            && self.visible
            && self
                .storage
                .checked
                .is_none_or(|t| t.elapsed() >= Duration::from_secs(10))
        {
            self.storage_action("", cx);
        }
        if let Some(server) = self.server.as_mut()
            && let Some(why) = server.exited()
        {
            self.log.push(why);
            self.server = None;
            self.movies.clear();
            self.loaded = false;
            self.sharing_changed(cx);
        }
        if self.visible && self.running() {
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
        if let Some(id) = &self.autoplay {
            match movies
                .iter()
                .find(|m| &m.id == id && self.selected.as_ref() == Some(id))
            {
                Some(m) if m.playable() => {
                    self.autoplay = None;
                    self.play(m, m.resume_at().unwrap_or_default(), cx);
                }
                Some(m) if m.status != "failed" => {}
                _ => self.autoplay = None,
            }
        }
        if let Some(id) = &self.series
            && !movies
                .iter()
                .any(|m| m.episode.as_ref().is_some_and(|e| &e.series_id == id))
        {
            self.series = None;
        }
        self.movies = movies;
        self.loaded = true;
        self.load_thumbs(cx);
        cx.notify();
    }

    fn load_thumbs(&mut self, cx: &mut Context<Self>) {
        let wanted: Vec<String> = self
            .picks()
            .into_iter()
            .map(|t| t.movie.backdrop().to_string())
            .chain(self.movies.iter().map(|m| m.poster().to_string()))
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
                this.series = None;
                this.selected = None;
                this.autoplay = None;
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
                    last_position: None,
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
            if let Some((at, duration)) = playing.window.position()
                && playing.last_position != Some(at)
            {
                playing.last_position = Some(at);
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
                    this.autoplay = None;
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

    fn top_row(&self, with_search: bool, cx: &mut Context<Self>) -> Div {
        let searching = !self.search.read(cx).value().trim().is_empty();
        let update_ready = matches!(self.update, UpdateState::Ready { .. });
        title_bar()
            .child(
                h_flex()
                    .gap_2()
                    .font_bold()
                    .text_lg()
                    .child(img(self.mark.clone()).size(px(27.)))
                    .when(!update_ready || !with_search, |d| d.child("MovieStream")),
            )
            .child(drag_area())
            .when(with_search, |row| {
                row.child(
                    h_flex()
                        .p(px(3.))
                        .rounded_full()
                        .bg(white().opacity(0.07))
                        .children([(false, "Home"), (true, "Library")].into_iter().map(
                            |(library, label)| {
                                segment(label, !searching && self.library == library).on_click(
                                    cx.listener(move |this, _, window, cx| {
                                        this.library = library;
                                        this.filter = Filter::All;
                                        this.search.update(cx, |input, cx| {
                                            input.set_value("", window, cx)
                                        });
                                        this.browse_scroll.scroll_to_item(0);
                                        cx.notify();
                                    }),
                                )
                            },
                        )),
                )
                .child(drag_area())
                .child(
                    h_flex()
                        .w(px(if update_ready { 148. } else { 200. }))
                        .h(px(34.))
                        .px_2()
                        .rounded_full()
                        .border_1()
                        .border_color(white().opacity(0.1))
                        .bg(white().opacity(0.065))
                        .child(
                            Input::new(&self.search)
                                .appearance(false)
                                .cleanable(true)
                                .prefix(Icon::new(IconName::Search).size_4()),
                        ),
                )
            })
            .when(update_ready, |row| {
                row.child(
                    glass_button("restart-update", "Restart to Update", Glass::Go)
                        .on_click(cx.listener(|this, _, _, cx| this.restart_to_update(cx))),
                )
            })
            .child(
                circle("settings", IconName::Settings)
                    .aria_label("Settings")
                    .tooltip(|window, cx| {
                        gpui_kit::component::tooltip::Tooltip::new("Settings (⌘,)")
                            .build(window, cx)
                    })
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.show_settings = true;
                        this.autoplay = None;
                        this.storage_action("", cx);
                        this.log_scroll.scroll_to_bottom();
                        cx.notify();
                    })),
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
        let (label, style) = if self.running() {
            ("Stop Sharing", Glass::Destructive)
        } else {
            ("Start Sharing", Glass::Prominent)
        };
        let enabled = self.running() || self.can_start();
        let sharing = card("Sharing")
            .child(
                h_flex()
                    .gap_2()
                    .child(div().size_2p5().rounded_full().bg(dot))
                    .child(div().font_medium().child(status)),
            )
            .child(note(
                "Apple TV finds your Mac automatically. Other devices can open the address in a browser. \
                 Sharing continues when you close the window. You can stop it from the menu bar."
                    .into(),
            ))
            .child(
                h_flex()
                    .gap_2()
                    .child(
                        glass_button("toggle", label, style)
                            .when(!enabled, |b| b.opacity(0.4))
                            .when(enabled, |b| {
                                b.on_click(cx.listener(|this, _, _, cx| this.toggle_sharing(cx)))
                            }),
                    )
                    .when(self.running(), |row| {
                        row.child(
                            glass_button("browser", "Open in Browser", Glass::Plain)
                                .on_click(cx.listener(|this, _, _, cx| this.open_in_browser(cx))),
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

        let storage = card("Converted Copies")
            .when(!self.running(), |col| {
                col.child(note("Start sharing to manage storage.".into()))
            })
            .when(self.running(), |col| {
                col.when_some(self.storage.info.as_ref(), |col, info| {
                    let bytes = info.bytes as f64;
                    let size = if bytes >= 1e9 {
                        format!("{:.2} GB", bytes / 1e9)
                    } else {
                        format!("{:.1} MB", bytes / 1e6)
                    };
                    let description = "Turn off automatic preparation for this folder to save \
                                       disk space. Choose a movie to prepare it on demand.";
                    let toggle = Switch::new("automatic")
                        .checked(info.automatic)
                        .disabled(self.storage.busy)
                        .label("Prepare automatically")
                        .on_click(cx.listener(|this, on: &bool, _, cx| {
                            this.storage_action(if *on { "automatic" } else { "on-demand" }, cx)
                        }));
                    let clear = glass_button("clear-copies", "Clear Unused Copies…", Glass::Plain)
                        .on_click(
                            cx.listener(|this, _, window, cx| this.confirm_cleanup(window, cx)),
                        );
                    col.child(div().font_medium().child(format!(
                        "{size} · {} cached copies across all folders",
                        info.copies
                    )))
                    .child(note(description.into()))
                    .child(
                        h_flex()
                            .flex_wrap()
                            .gap_3()
                            .child(toggle)
                            .when(info.copies > 0 && !self.storage.busy, |row| {
                                row.child(clear)
                            }),
                    )
                })
                .when(self.storage.busy, |col| {
                    col.child(note("Checking storage…".into()))
                })
                .when_some(self.storage.error.clone(), |col, e| col.child(note(e)))
            });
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
                    .child(
                        glass_button("back", "‹ Back", Glass::Plain).on_click(cx.listener(
                            |this, _, _, cx| {
                                this.show_settings = false;
                                cx.notify();
                            },
                        )),
                    )
                    .child(div().text_lg().font_bold().child("Settings"))
                    .child(drag_area()),
            )
            .child(
                v_flex()
                    .id("settings")
                    .items_center()
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .px_8()
                    .pt_3()
                    .pb_8()
                    .child(
                        v_flex()
                            .w_full()
                            .max_w(px(760.))
                            .flex_none()
                            .gap_5()
                            .child(sharing)
                            .child(folder)
                            .child(storage)
                            .child(updates)
                            .child(log),
                    ),
            )
    }

    fn welcome(
        &self,
        title: &str,
        detail: &str,
        button: Option<Stateful<Div>>,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        v_flex()
            .relative()
            .flex_1()
            .overflow_hidden()
            .child(
                img(self.horizon.clone())
                    .absolute()
                    .size_full()
                    .object_fit(ObjectFit::Cover),
            )
            .child(legibility())
            .child(self.top_row(false, cx))
            .child(
                v_flex()
                    .flex_1()
                    .justify_center()
                    .items_start()
                    .pl(px(64.))
                    .pb(px(58.))
                    .gap_4()
                    .child(
                        div()
                            .text_size(px(46.))
                            .font_bold()
                            .child(title.to_string()),
                    )
                    .child(
                        div()
                            .max_w(px(395.))
                            .text_lg()
                            .text_color(white().opacity(0.8))
                            .child(detail.to_string()),
                    )
                    .children(button.map(|b| div().mt_3().child(b.h(px(44.)).px_6().text_base()))),
            )
            .into_any_element()
    }

    fn titles(&self) -> Vec<Title<'_>> {
        self.movies
            .iter()
            .filter_map(|m| Title::search(m, ""))
            .collect()
    }

    fn picks(&self) -> Vec<Title<'_>> {
        let mut picks = self.titles();
        picks.sort_by_key(|t| {
            std::cmp::Reverse((
                t.movie.playable(),
                t.movie.backdrop_url.is_some(),
                t.added(),
            ))
        });
        picks.truncate(5);
        picks
    }

    fn spotlight(&self, height: f32, inset: f32, cx: &mut Context<Self>) -> Div {
        let picks = self.picks();
        let count = picks.len();
        let index = self.featured % count;
        let title = picks[index];
        let movie = title.movie;
        let details = title
            .series
            .map_or_else(|| metadata(movie), |e| format!("{} episodes", e.count));
        let image = self
            .image(movie.backdrop())
            .unwrap_or_else(|| self.horizon.clone());
        div()
            .relative()
            .h(px(height))
            .flex_none()
            .overflow_hidden()
            .child(
                img(image)
                    .absolute()
                    .size_full()
                    .object_fit(ObjectFit::Cover),
            )
            .child(legibility())
            .child(div().absolute().size_full().bg(linear_gradient(
                180.,
                linear_color_stop(transparent_black(), 0.53),
                linear_color_stop(CANVAS, 1.),
            )))
            .child(
                v_flex()
                    .absolute()
                    .left(px(inset))
                    .bottom_8()
                    .w(relative(0.56))
                    .gap_2()
                    .child(
                        div()
                            .text_size(px(13.))
                            .font_semibold()
                            .text_color(white().opacity(0.76))
                            .child("F E A T U R E D"),
                    )
                    .child(
                        div()
                            .text_size(px(46.))
                            .line_height(px(50.))
                            .font_bold()
                            .line_clamp(2)
                            .child(title.name().to_owned()),
                    )
                    .when(!details.is_empty(), |d| {
                        d.child(div().font_medium().text_sm().child(details))
                    })
                    .when_some(
                        movie
                            .overview
                            .clone()
                            .filter(|_| title.series.is_none() && height >= 335.),
                        |d, text| {
                            d.child(
                                div()
                                    .max_w(px(490.))
                                    .text_color(white().opacity(0.8))
                                    .line_clamp(2)
                                    .child(text),
                            )
                        },
                    )
                    .child(
                        h_flex()
                            .gap_3()
                            .pt_3()
                            .when(title.series.is_none() && movie.playable(), |row| {
                                let m = movie.clone();
                                let start = m.resume_at();
                                row.child(
                                    glass_button(
                                        "feature-play",
                                        if start.is_some() {
                                            "▶  Resume"
                                        } else {
                                            "▶  Play"
                                        },
                                        Glass::Prominent,
                                    )
                                    .h(px(42.))
                                    .px_6()
                                    .text_base()
                                    .font_semibold()
                                    .on_click(cx.listener(
                                        move |this, _, _, cx| {
                                            this.play(&m, start.unwrap_or(0.), cx)
                                        },
                                    )),
                                )
                            })
                            .child(
                                if title.series.is_some() {
                                    glass_button(
                                        "feature-details",
                                        "View Episodes",
                                        Glass::Prominent,
                                    )
                                } else {
                                    glass_button("feature-details", "More Info", Glass::Plain)
                                }
                                .h(px(42.))
                                .px_5()
                                .text_base()
                                .on_click(self.open(title, cx)),
                            ),
                    ),
            )
            .when(count > 1, |d| {
                d.child(
                    h_flex()
                        .absolute()
                        .bottom_8()
                        .right(px(inset))
                        .gap_2()
                        .child(h_flex().gap(px(6.)).mr_3().children((0..count).map(|i| {
                            div()
                                .h(px(6.))
                                .rounded_full()
                                .w(px(if i == index { 20. } else { 6. }))
                                .bg(white().opacity(if i == index { 1. } else { 0.4 }))
                        })))
                        .children(
                            [
                                ("prev", IconName::ChevronLeft, count - 1),
                                ("next", IconName::ChevronRight, 1),
                            ]
                            .into_iter()
                            .map(|(id, icon, step)| {
                                circle(id, icon)
                                    .aria_label(if id == "next" {
                                        "Next movie"
                                    } else {
                                        "Previous movie"
                                    })
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.featured = (index + step) % count;
                                        cx.notify();
                                    }))
                            }),
                        ),
                )
            })
    }

    fn render_library(&self, window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        if self.settings.folder.is_none() {
            return self.welcome(
                "Your home cinema",
                "Choose a folder to watch movies on this Mac and share them with Apple TV \
                 and browsers on your network.",
                Some(
                    glass_button("choose", "Choose Folder…", Glass::Prominent)
                        .on_click(cx.listener(|this, _, _, cx| this.choose_folder(cx))),
                ),
                cx,
            );
        }
        if !self.running() || !self.loaded {
            if self.busy.is_some() || self.running() {
                return self.welcome(
                    self.busy.unwrap_or("Opening library…"),
                    "Updating your movie library.",
                    None,
                    cx,
                );
            }
            if self.binary.is_none() {
                return self.welcome(
                    "Server unavailable",
                    "Open Settings and check the server log for setup instructions.",
                    None,
                    cx,
                );
            }
            return self.welcome(
                "Sharing is off",
                "Start sharing to open your library and make it available on your network.",
                Some(
                    glass_button("start", "Start Sharing", Glass::Prominent)
                        .on_click(cx.listener(|this, _, _, cx| this.start_server(cx))),
                ),
                cx,
            );
        }
        if self.movies.is_empty() {
            let folder = self.settings.folder.clone().unwrap();
            return self.welcome(
                "Your library is empty",
                "Add videos to your shared folder. They’ll appear here automatically.",
                Some(
                    glass_button("open-folder", "Open Folder", Glass::Prominent)
                        .on_click(move |_, _, cx| cx.open_with_system(&folder)),
                ),
                cx,
            );
        }
        if let Some(movie) = self
            .selected
            .as_ref()
            .and_then(|id| self.movies.iter().find(|m| &m.id == id))
        {
            return self.render_details(movie, window, cx).into_any_element();
        }

        if let Some(id) = &self.series {
            return self.render_series(id, cx).into_any_element();
        }
        let query = self.search.read(cx).value().trim().to_lowercase();
        let width = f32::from(window.viewport_size().width);
        let inset = (width * 0.028).clamp(20., 40.);
        let available = width - 2. * inset;
        let columns = ((available + CARD_GAP) / (MIN_POSTER + CARD_GAP))
            .floor()
            .max(1.) as u16;
        let poster = (available + CARD_GAP) / f32::from(columns) - CARD_GAP;
        let mut page = v_flex()
            .id("browse")
            .track_scroll(&self.browse_scroll)
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .restrict_scroll_to_axis()
            .pb_8()
            .gap_6();

        if self.library || !query.is_empty() {
            let found: Vec<_> = self
                .movies
                .iter()
                .filter_map(|m| {
                    if query.is_empty() && self.filter != Filter::All {
                        self.filter.matches(m).then_some(Title::single(m))
                    } else {
                        Title::search(m, &query)
                    }
                })
                .collect();
            let header = h_flex()
                .justify_between()
                .px(px(inset))
                .pt_6()
                .child(
                    h_flex()
                        .gap_3()
                        .child(div().text_3xl().font_bold().child(if query.is_empty() {
                            "Library"
                        } else {
                            "Search Results"
                        }))
                        .child(
                            div()
                                .text_color(cx.theme().muted_foreground)
                                .child(found.len().to_string()),
                        ),
                )
                .when(query.is_empty(), |row| {
                    row.child(
                        h_flex().gap_1().children(
                            [
                                (Filter::All, "All"),
                                (Filter::Unwatched, "Unwatched"),
                                (Filter::Continuing, "In Progress"),
                                (Filter::Watched, "Watched"),
                            ]
                            .into_iter()
                            .map(|(filter, label)| {
                                segment(label, self.filter == filter).on_click(cx.listener(
                                    move |this, _, _, cx| {
                                        this.filter = filter;
                                        cx.notify();
                                    },
                                ))
                            }),
                        ),
                    )
                });
            page = page.child(header).child(if found.is_empty() {
                div()
                    .pt_16()
                    .text_center()
                    .text_color(cx.theme().muted_foreground)
                    .child(if query.is_empty() {
                        "No titles in this category."
                    } else {
                        "No matches. Try a different title, file name or genre."
                    })
            } else {
                self.grid(found, columns, cx).mx(px(inset))
            });
            return v_flex()
                .flex_1()
                .min_h_0()
                .child(self.top_row(true, cx))
                .child(page)
                .into_any_element();
        }

        page = page.child(self.spotlight(
            (f32::from(window.viewport_size().height) * 0.48).clamp(280., 520.),
            inset,
            cx,
        ));
        let mut continuing: Vec<&Movie> = self
            .movies
            .iter()
            .filter(|m| m.resume_at().is_some())
            .collect();
        continuing.sort_by_key(|m| std::cmp::Reverse(m.watched_at.unwrap_or(0)));
        if !continuing.is_empty() {
            let row = self.shelf(
                "Continue Watching",
                &self.continue_scroll,
                WIDE_W,
                continuing
                    .into_iter()
                    .map(|m| self.wide_card(m, cx).into_any_element())
                    .collect(),
            );
            page = page.child(row.mx(px(inset)));
        }
        let titles = self.titles();
        if titles.len() > 8 {
            let mut recent = titles.clone();
            recent.sort_by_key(|t| std::cmp::Reverse(t.added()));
            let row = self.shelf(
                "Recently Added",
                &self.recent_scroll,
                poster,
                recent
                    .into_iter()
                    .take(12)
                    .map(|m| {
                        self.poster_card(m, "recent", cx)
                            .w(px(poster))
                            .into_any_element()
                    })
                    .collect(),
            );
            page = page.child(row.mx(px(inset)));
        }
        let heading = if titles.len() < self.movies.len() {
            "Movies & Shows"
        } else {
            "All Movies"
        };
        let all = self.grid(titles, columns, cx);
        v_flex()
            .flex_1()
            .min_h_0()
            .child(self.top_row(true, cx))
            .child(
                page.child(
                    self.section(heading, all.into_any_element(), None)
                        .mx(px(inset)),
                ),
            )
            .into_any_element()
    }

    fn section(&self, title: &str, content: AnyElement, arrows: Option<Div>) -> Div {
        v_flex()
            .flex_none()
            .gap_3()
            .child(
                h_flex()
                    .justify_between()
                    .child(
                        div()
                            .text_size(px(23.))
                            .font_bold()
                            .child(title.to_string()),
                    )
                    .children(arrows),
            )
            .child(content)
    }

    /// A row that scrolls sideways, like the TV's.
    fn shelf(
        &self,
        title: &'static str,
        scroll: &ScrollHandle,
        width: f32,
        cards: Vec<AnyElement>,
    ) -> Div {
        let row = h_flex()
            .id(title)
            .gap(px(CARD_GAP))
            .items_start()
            .overflow_x_scroll()
            .restrict_scroll_to_axis()
            .track_scroll(scroll)
            .pb_2()
            .children(cards);
        let arrows = (scroll.max_offset().x > px(0.)).then(|| {
            h_flex().gap_2().children(
                [
                    ("Previous", IconName::ChevronLeft, 1.),
                    ("Next", IconName::ChevronRight, -1.),
                ]
                .into_iter()
                .map(|(name, icon, dir)| {
                    let handle = scroll.clone();
                    let enabled = if dir > 0. {
                        handle.offset().x < px(0.)
                    } else {
                        -handle.offset().x < handle.max_offset().x
                    };
                    circle(SharedString::from(format!("{title}-{name}")), icon)
                        .aria_label(format!("{name} in {title}"))
                        .size(px(30.))
                        .when(!enabled, |b| b.opacity(0.35).cursor_default())
                        .when(enabled, |b| {
                            b.on_click(move |_, window, _| {
                                let step = width + CARD_GAP;
                                let count = (f32::from(handle.bounds().size.width) / step)
                                    .floor()
                                    .max(1.);
                                let x = handle.offset().x + px(dir * count * step);
                                handle.set_offset(point(
                                    x.clamp(-handle.max_offset().x, px(0.)),
                                    px(0.),
                                ));
                                window.refresh();
                            })
                        })
                }),
            )
        });
        self.section(title, row.into_any_element(), arrows)
    }

    fn grid(&self, movies: Vec<Title<'_>>, columns: u16, cx: &mut Context<Self>) -> Div {
        // Let a short library fill one row without making a lone result window-sized.
        let columns = usize::from(columns).min(movies.len()).max(1) as u16;
        div()
            .grid()
            .grid_cols(columns)
            .max_w(px(f32::from(columns) * (MAX_POSTER + CARD_GAP) - CARD_GAP))
            .flex_none()
            .items_start()
            .gap_x(px(CARD_GAP))
            .gap_y_6()
            .children(movies.into_iter().map(|m| self.poster_card(m, "all", cx)))
    }

    fn image(&self, url: &str) -> Option<Arc<Image>> {
        match self.thumbs.get(url) {
            Some(Thumb::Ready(image)) => Some(image.clone()),
            _ => None,
        }
    }

    /// Fill the card at the artwork's aspect ratio, with a video frame as fallback.
    fn artwork(&self, title: Title<'_>, wide: bool) -> Div {
        let movie = title.movie;
        let fraction = if title.series.is_none() {
            movie.watched_fraction()
        } else {
            None
        };
        let url = if wide {
            movie.backdrop()
        } else {
            movie.poster()
        };
        let from_tmdb =
            Some(url) == movie.poster_url.as_deref() || Some(url) == movie.backdrop_url.as_deref();
        let image = self.image(url);
        let titled = (!from_tmdb && !wide) || image.is_none();
        div()
            .relative()
            .w_full()
            .aspect_ratio(if wide { 16. / 9. } else { 2. / 3. })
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
                        .rounded_xl()
                        .absolute()
                        .size_full()
                        .object_fit(ObjectFit::Cover),
                )
            })
            .when(titled, |d| {
                d.child(
                    div()
                        .absolute()
                        .rounded_xl()
                        .size_full()
                        .bg(linear_gradient(
                            180.,
                            linear_color_stop(transparent_black(), 0.45),
                            linear_color_stop(black().opacity(0.85), 1.),
                        )),
                )
                .child(
                    div()
                        .absolute()
                        .left_0()
                        .right_0()
                        .bottom_0()
                        .px_3()
                        .pb(px(if fraction.is_some() { 20. } else { 12. }))
                        .text_color(white())
                        .font_semibold()
                        .when(wide, |d| d.text_lg())
                        .line_clamp(3)
                        .child(title.name().to_owned()),
                )
            })
            .when_some(fraction, |d, fraction| {
                d.child(
                    div()
                        .absolute()
                        .left_3()
                        .right_3()
                        .bottom_2()
                        .child(progress_bar(fraction)),
                )
            })
            .when(
                title.series.is_none() && movie.watched && movie.resume_at().is_none(),
                |d| {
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
                },
            )
    }

    fn open(
        &self,
        title: Title<'_>,
        cx: &mut Context<Self>,
    ) -> impl Fn(&ClickEvent, &mut Window, &mut App) + 'static {
        let id = title.movie.id.clone();
        let series = title.series.map(|e| e.series_id.clone());
        cx.listener(move |this, _, _, cx| {
            if let Some(series) = &series {
                this.series = Some(series.clone());
                this.series_scroll = ScrollHandle::new();
            } else {
                this.selected = Some(id.clone());
            }
            cx.notify();
        })
    }

    fn poster_card(&self, title: Title<'_>, list: &str, cx: &mut Context<Self>) -> Stateful<Div> {
        let muted = cx.theme().muted_foreground;
        let movie = title.movie;
        let subtitle = match (title.series, movie.resume_at()) {
            (Some(e), _) => format!("{} episodes", e.count),
            (None, Some(_)) => watch_state(movie),
            (None, None) => year_and_length(movie),
        };
        v_flex()
            .id(SharedString::from(format!("{list}-{}", movie.id)))
            .min_w_0()
            .flex_none()
            .gap_1p5()
            .cursor_pointer()
            .role(Role::Button)
            .aria_label(title.name().to_owned())
            .on_click(self.open(title, cx))
            .child(
                div()
                    .rounded_xl()
                    .border_2()
                    .border_color(transparent_black())
                    .shadow_lg()
                    .hover(|d| d.border_color(white().opacity(0.9)))
                    .child(self.artwork(title, false)),
            )
            .child(
                v_flex()
                    .px_0p5()
                    .child(
                        div()
                            .text_sm()
                            .font_medium()
                            .truncate()
                            .child(title.name().to_owned()),
                    )
                    .child(div().text_xs().text_color(muted).truncate().child(subtitle)),
            )
    }

    fn wide_card(&self, movie: &Movie, cx: &mut Context<Self>) -> impl IntoElement {
        let title = Title::single(movie);
        let muted = cx.theme().muted_foreground;
        v_flex()
            .id(SharedString::from(format!("continue-{}", movie.id)))
            .w(px(WIDE_W))
            .flex_none()
            .gap_1p5()
            .cursor_pointer()
            .role(Role::Button)
            .aria_label(title.name().to_owned())
            .on_click(self.open(title, cx))
            .child(
                div()
                    .rounded_xl()
                    .border_2()
                    .border_color(transparent_black())
                    .shadow_lg()
                    .hover(|d| d.border_color(white().opacity(0.9)))
                    .child(self.artwork(title, true)),
            )
            .child(
                v_flex()
                    .px_0p5()
                    .child(
                        div()
                            .text_sm()
                            .font_medium()
                            .truncate()
                            .child(title.name().to_owned()),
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

    fn render_series(&self, id: &str, cx: &mut Context<Self>) -> Div {
        let mut list = v_flex()
            .id("episodes")
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .track_scroll(&self.series_scroll)
            .px_8()
            .pb_8()
            .gap_1();
        let mut season = None;
        for movie in &self.movies {
            let Some(e) = movie.episode.as_ref().filter(|e| e.series_id == id) else {
                continue;
            };
            if season.is_none() {
                list = list.child(div().text_3xl().font_bold().mt_4().child(e.series.clone()));
            }
            if season != Some(e.season) {
                season = Some(e.season);
                let heading = if e.season == 0 {
                    "Specials".to_owned()
                } else {
                    format!("Season {}", e.season)
                };
                list = list.child(div().mt_5().mb_2().text_lg().font_semibold().child(heading));
            }
            let title = Title::single(movie);
            let info = if !movie.playable() {
                movie.preparation_status()
            } else if movie.watched || movie.resume_at().is_some() {
                watch_state(movie)
            } else {
                format_duration(movie.duration)
            };
            list = list.child(
                h_flex()
                    .id(SharedString::from(format!("episode-{}", movie.id)))
                    .role(Role::Button)
                    .aria_label(movie.title.clone())
                    .cursor_pointer()
                    .flex_none()
                    .p_2()
                    .gap_4()
                    .rounded_xl()
                    .hover(|d| d.bg(white().opacity(0.08)))
                    .on_click(self.open(title, cx))
                    .child(
                        div()
                            .w(px(144.))
                            .flex_none()
                            .child(self.artwork(title, true)),
                    )
                    .child(
                        v_flex()
                            .flex_1()
                            .min_w_0()
                            .gap_1()
                            .child(div().font_semibold().truncate().child(e.label.clone()))
                            .child(
                                div()
                                    .text_sm()
                                    .text_color(cx.theme().muted_foreground)
                                    .truncate()
                                    .child(info),
                            ),
                    )
                    .child(Icon::new(IconName::ChevronRight).size_4().mr_3()),
            );
        }
        v_flex()
            .flex_1()
            .min_h_0()
            .child(
                title_bar()
                    .child(
                        glass_button("back", "‹ Back", Glass::Plain).on_click(cx.listener(
                            |this, _, _, cx| {
                                this.series = None;
                                cx.notify();
                            },
                        )),
                    )
                    .child(drag_area()),
            )
            .child(list)
    }

    /// The whole window for one movie, like the TV's detail screen.
    fn render_details(
        &self,
        movie: &Movie,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let background = CANVAS;
        let compact = window.viewport_size().height < px(620.);
        let soft = white().opacity(0.75);
        let path = self.movie_path(movie);
        let details = metadata(movie);
        let watched = movie.watched && movie.resume_at().is_none();

        div()
            .relative()
            .flex_1()
            .min_h_0()
            .overflow_hidden()
            .child(
                img(self.image(movie.backdrop()).unwrap_or_else(|| self.horizon.clone()))
                    .absolute().size_full().object_fit(ObjectFit::Cover),
            )
            // Darker toward the bottom and the left, where the text is.
            .child(div().absolute().size_full().bg(linear_gradient(
                180.,
                linear_color_stop(transparent_black(), 0.25),
                linear_color_stop(background, 1.),
            )))
            .child(legibility())
            .child(
                title_bar()
                    .absolute()
                    .top_0()
                    .left_0()
                    .right_0()
                    .child(glass_button("back", "‹ Back", Glass::Plain).on_click(
                        cx.listener(|this, _, _, cx| {
                            this.selected = None;
                            this.autoplay = None;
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
                            .text_size(px(40.)).line_height(px(44.))
                            .font_bold()
                            .line_clamp(2)
                            .child(movie.title.clone()),
                    )
                    .when(!details.is_empty(), |col| {
                        col.child(div().text_color(soft).child(details))
                    })
                    .when_some(movie.tagline.clone().filter(|t| !compact && !t.is_empty()), |col, t| {
                        col.child(div().italic().line_clamp(1).text_color(soft).child(t))
                    })
                    .when_some(movie.overview.clone().filter(|o| !o.is_empty()), |col, o| {
                        col.child(div().text_sm().line_clamp(if compact { 2 } else { 5 }).child(o))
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
                        col.child(div().text_sm().text_color(soft).child(movie.preparation_status()))
                    })
                    .child(
                        h_flex()
                            .pt_2()
                            .gap_2()
                            .flex_wrap()
                            .when(!movie.playable(), |row| {
                                let id = movie.id.clone();
                                let waiting = self.autoplay.as_ref() == Some(&id);
                                let failed = movie.status == "failed";
                                let label = if waiting {
                                    "Cancel Autoplay"
                                } else if failed {
                                    "Try Again"
                                } else {
                                    "Play When Ready"
                                };
                                let can_promote = movie.queue_position.unwrap_or(0) > 1;
                                row.child(glass_button("prepare-play", label, Glass::Prominent)
                                    .on_click(cx.listener(move |this, _, window, cx| {
                                        this.prepare(id.clone(), !failed, window, cx)
                                    })))
                                .when(!waiting && (movie.status == "needs_prep" || can_promote), |row| {
                                    let id = movie.id.clone();
                                    let label = if can_promote { "Prepare Next" } else { "Prepare Movie" };
                                    row.child(glass_button("prepare", label, Glass::Plain)
                                        .on_click(cx.listener(move |this, _, window, cx| {
                                            this.prepare(id.clone(), false, window, cx)
                                        })))
                                })
                            })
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
                            .child(glass_button("match", "Fix Match…", Glass::Plain).on_click({
                                let movie = movie.clone();
                                cx.listener(move |this, _, window, cx| this.open_match(&movie, window, cx))
                            }))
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
            .bg(if self.show_settings { TINT } else { CANVAS })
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
    let label = label.into();
    let button = div()
        .id(id.into())
        .role(Role::Button)
        .aria_label(label.clone())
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
        .child(label);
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

const WIDE_W: f32 = 324.;
const MIN_POSTER: f32 = 155.;
const MAX_POSTER: f32 = 260.;
const CARD_GAP: f32 = 20.;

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

const CANVAS: Hsla = Hsla {
    h: 0.62,
    s: 0.12,
    l: 0.048,
    a: 1.,
};

fn legibility() -> Div {
    div().absolute().size_full().bg(linear_gradient(
        90.,
        linear_color_stop(black().opacity(0.78), 0.),
        linear_color_stop(transparent_black(), 0.75),
    ))
}

fn circle(id: impl Into<ElementId>, icon: IconName) -> Stateful<Div> {
    h_flex()
        .id(id.into())
        .role(Role::Button)
        .size(px(36.))
        .flex_none()
        .justify_center()
        .rounded_full()
        .bg(white().opacity(0.1))
        .border_1()
        .border_color(white().opacity(0.12))
        .cursor_pointer()
        .hover(|d| d.bg(white().opacity(0.2)))
        .active(|d| d.bg(white().opacity(0.3)))
        .child(Icon::new(icon).size(px(18.)))
}

fn segment(label: &'static str, selected: bool) -> Stateful<Div> {
    h_flex()
        .id(label)
        .role(Role::Button)
        .aria_label(label)
        .px_4()
        .h(px(30.))
        .rounded_full()
        .cursor_pointer()
        .text_sm()
        .font_semibold()
        .child(label)
        .when(selected, |d| d.bg(white().opacity(0.17)))
        .when(!selected, |d| {
            d.text_color(white().opacity(0.7))
                .hover(|d| d.bg(white().opacity(0.08)))
        })
}

fn metadata(movie: &Movie) -> String {
    [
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
    .join(" · ")
}

#[cfg(test)]
mod library_tests {
    use super::{Movie, Title};

    #[test]
    fn show_search_collapses_only_series_matches() {
        let movie: Movie = serde_json::from_str(
            r#"{
            "id":"a","title":"Harbor · S01E01 · Pilot","added":5,"duration":600,"thumbURL":"/a",
            "episode":{"seriesID":"s","series":"Harbor","label":"S01E01 · Pilot",
                       "season":1,"count":2,"first":true,"latestAdded":10}
        }"#,
        )
        .unwrap();
        let mut next = movie.clone();
        next.episode.as_mut().unwrap().first = false;
        next.title = "Harbor · S01E02 · Fog".into();
        for query in ["", "harbor"] {
            let cover = Title::search(&movie, query).unwrap();
            assert_eq!(cover.name(), "Harbor");
            assert_eq!(cover.added(), 10);
            assert!(Title::search(&next, query).is_none());
        }
        assert!(Title::search(&movie, "pilot").unwrap().series.is_none());
        assert_eq!(Title::search(&next, "fog").unwrap().name(), next.title);
        assert!(Title::search(&movie, "fog").is_none());
        next.episode.as_mut().unwrap().count = 1;
        assert!(Title::search(&next, "").unwrap().series.is_none());
    }
}
