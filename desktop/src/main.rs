//! MovieStream: a Mac app that runs the moviestream server and manages the movie files.

mod api;
mod files;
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

use api::{Movie, Status};
use gpui_kit::{
    component::{
        ActiveTheme as _, ColorName, Disableable as _, Sizable as _, StyledExt as _, Theme,
        WindowExt as _,
        button::{Button, ButtonVariants as _},
        h_flex,
        input::{Input, InputEvent, InputState},
        notification::Notification,
        progress::Progress,
        tag::Tag,
        v_flex,
    },
    prelude::FluentBuilder as _,
    *,
};
use server::{Log, ServerProcess};
use settings::Settings;
use updates::{Installed, State as UpdateState};

actions!(
    movies_server,
    [Quit, CheckForUpdates, ToggleAutoUpdate, RestartToUpdate]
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
            Theme::sync_system_appearance(None, cx);

            cx.bind_keys([KeyBinding::new("cmd-q", Quit, None)]);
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
                    ..Default::default()
                }),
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

struct MoviesServer {
    settings: Settings,
    binary: Option<PathBuf>,
    server: Option<ServerProcess>,
    /// Starting or stopping happens off the main thread; this is set meanwhile.
    busy: Option<&'static str>,
    log: Log,
    log_seen: usize,
    log_scroll: ScrollHandle,
    show_log: bool,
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
    _subscriptions: Vec<Subscription>,
    _poll: Task<()>,
}

impl MoviesServer {
    fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let search = cx.new(|cx| InputState::new(window, cx).placeholder("Search movies"));
        let subscriptions = vec![
            cx.subscribe(&search, |_, _, _: &InputEvent, cx| cx.notify()),
            cx.on_app_quit(|this, _| {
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
            show_log: true,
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
            .map(|m| m.thumb_url.clone())
            .filter(|url| !self.thumbs.contains_key(url))
            .collect();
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

    fn convert(&mut self, id: String, cx: &mut Context<Self>) {
        let port = self.settings.port;
        cx.spawn(async move |this, cx| {
            let _ = cx
                .background_executor()
                .spawn(async move { api::prepare(port, &id) })
                .await;
            this.update(cx, |this, cx| this.refresh(false, cx)).ok();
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
        // A converted copy belongs to the old name, so renaming means converting again.
        let reconvert = movie.status == Status::Ready && !movie.plays_as_is();
        let note = match (companions, !reconvert) {
            (0, true) => "The file keeps its extension.".to_string(),
            (0, false) => {
                "The file keeps its extension. It will need converting again afterwards.".into()
            }
            (n, as_is) => format!(
                "{} with the same name {} renamed too.{}",
                if n == 1 {
                    "1 subtitle or poster file"
                } else {
                    "Its subtitle and poster files"
                },
                if n == 1 { "is" } else { "are" },
                if as_is {
                    ""
                } else {
                    " It will need converting again afterwards."
                }
            ),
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

    fn render_toolbar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme();
        let (dot, status) = match (self.busy, self.running()) {
            (Some(text), _) => (theme.warning, text.to_string()),
            (None, true) => (
                theme.success,
                match server::lan_url(self.settings.port) {
                    Some(url) => format!("Sharing at {url}"),
                    None => format!("Running on port {}", self.settings.port),
                },
            ),
            (None, false) => (theme.muted_foreground, "Not sharing".to_string()),
        };
        let folder = self
            .settings
            .folder
            .as_ref()
            .map(|f| display_path(f))
            .unwrap_or_else(|| "No folder chosen".into());
        let can_start = self.binary.is_some() && self.settings.folder.is_some();

        h_flex()
            .px_4()
            .py_3()
            .gap_3()
            .border_b_1()
            .border_color(theme.border)
            .child(
                h_flex()
                    .gap_2()
                    .min_w_0()
                    .flex_1()
                    .child(div().size_2p5().rounded_full().bg(dot))
                    .child(div().font_semibold().child(status))
                    .child(div().text_color(theme.muted_foreground).child("·"))
                    .child(
                        div()
                            .text_color(theme.muted_foreground)
                            .truncate()
                            .child(folder),
                    ),
            )
            .map(|row| match &self.update {
                UpdateState::Downloading { version } => row.child(
                    div()
                        .text_sm()
                        .text_color(theme.muted_foreground)
                        .child(format!(
                            "Downloading {version}… {}%",
                            self.update_percent.load(Ordering::Relaxed)
                        )),
                ),
                UpdateState::Ready { version, .. } => row.child(
                    Button::new("restart-update")
                        .small()
                        .success()
                        .label(format!("Restart to Update to {version}"))
                        .on_click(cx.listener(|this, _, _, cx| this.restart_to_update(cx))),
                ),
                _ => row,
            })
            .child(
                Button::new("folder")
                    .small()
                    .label("Choose Folder…")
                    .on_click(cx.listener(|this, _, _, cx| this.choose_folder(cx))),
            )
            .when(self.running(), |row| {
                let url = format!("http://localhost:{}", self.settings.port);
                row.child(
                    Button::new("browser")
                        .small()
                        .label("Open in Browser")
                        .on_click(move |_, _, cx| cx.open_url(&url)),
                )
            })
            .child(if self.running() {
                Button::new("toggle")
                    .small()
                    .danger()
                    .label("Stop Sharing")
                    .disabled(self.busy.is_some())
                    .on_click(cx.listener(|this, _, _, cx| this.stop_server(cx)))
            } else {
                Button::new("toggle")
                    .small()
                    .primary()
                    .label("Start Sharing")
                    .disabled(!can_start || self.busy.is_some())
                    .on_click(cx.listener(|this, _, _, cx| this.start_server(cx)))
            })
    }

    fn render_empty(&self, title: &str, detail: &str, button: Option<Button>, cx: &App) -> Div {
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
            return self
                .render_empty(
                    "Choose your movies folder",
                    "Pick the folder that holds your movies. Apple TVs on your network can then play them.",
                    Some(
                        Button::new("choose")
                            .primary()
                            .label("Choose Folder…")
                            .on_click(cx.listener(|this, _, _, cx| this.choose_folder(cx))),
                    ),
                    cx,
                )
                .into_any_element();
        }
        if !self.running() || !self.loaded {
            let (title, detail) = if self.busy.is_some() || self.running() {
                ("Starting…", "Reading your movies folder.")
            } else {
                (
                    "Not sharing",
                    "Start sharing to make your movies available on your network and manage them here.",
                )
            };
            return self
                .render_empty(title, detail, None, cx)
                .into_any_element();
        }

        let query = self.search.read(cx).value().to_lowercase();
        let visible: Vec<&Movie> = self
            .movies
            .iter()
            .filter(|m| {
                query.is_empty()
                    || m.title.to_lowercase().contains(&query)
                    || m.file.to_lowercase().contains(&query)
            })
            .collect();
        let selected = self
            .selected
            .as_ref()
            .and_then(|id| self.movies.iter().find(|m| &m.id == id))
            .cloned();

        h_flex()
            .flex_1()
            .min_h_0()
            .items_stretch()
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .child(
                        h_flex()
                            .px_4()
                            .py_2()
                            .gap_3()
                            .child(div().w(px(260.)).child(Input::new(&self.search).small()))
                            .child(
                                div()
                                    .text_sm()
                                    .text_color(cx.theme().muted_foreground)
                                    .child(self.summary()),
                            ),
                    )
                    .child(if self.movies.is_empty() {
                        self.render_empty(
                            "No movies yet",
                            "Copy movie files into the folder; they show up here within half a minute.",
                            None,
                            cx,
                        )
                        .into_any_element()
                    } else {
                        div()
                            .id("movies")
                            .flex_1()
                            .min_h_0()
                            .overflow_y_scroll()
                            .px_2()
                            .pb_2()
                            .children(
                                visible
                                    .into_iter()
                                    .map(|m| self.render_row(m, cx).into_any_element()),
                            )
                            .into_any_element()
                    }),
            )
            .child(
                v_flex()
                    .w(px(340.))
                    .flex_none()
                    .border_l_1()
                    .border_color(cx.theme().border)
                    .child(match selected {
                        Some(movie) => self.render_details(&movie, window, cx).into_any_element(),
                        None => self
                            .render_empty(
                                "No movie selected",
                                "Select a movie to see its details, convert it, rename it or remove it.",
                                None,
                                cx,
                            )
                            .into_any_element(),
                    }),
            )
            .into_any_element()
    }

    fn summary(&self) -> String {
        let total = self.movies.len();
        let need = self
            .movies
            .iter()
            .filter(|m| matches!(m.status, Status::NeedsPrep | Status::Failed))
            .count();
        let busy = self
            .movies
            .iter()
            .filter(|m| matches!(m.status, Status::Preparing | Status::Queued))
            .count();
        let mut parts = vec![format!(
            "{total} movie{}",
            if total == 1 { "" } else { "s" }
        )];
        if need > 0 {
            parts.push(format!("{need} need converting"));
        }
        if busy > 0 {
            parts.push(format!("{busy} converting"));
        }
        parts.join(" · ")
    }

    fn thumb(&self, movie: &Movie, w: f32, h: f32, cx: &App) -> Div {
        let base = div()
            .w(px(w))
            .h(px(h))
            .flex_none()
            .rounded_md()
            .overflow_hidden()
            .bg(cx.theme().muted);
        match self.thumbs.get(&movie.thumb_url) {
            Some(Thumb::Ready(image)) => {
                base.child(img(image.clone()).size_full().object_fit(ObjectFit::Cover))
            }
            _ => base,
        }
    }

    fn render_row(&self, movie: &Movie, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme();
        let is_selected = self.selected.as_deref() == Some(movie.id.as_str());
        let id = movie.id.clone();
        h_flex()
            .id(SharedString::from(movie.id.clone()))
            .gap_3()
            .px_2()
            .py_1p5()
            .rounded_lg()
            .cursor_pointer()
            .when(is_selected, |row| row.bg(theme.list_active))
            .when(!is_selected, |row| {
                row.hover(|row| row.bg(theme.list_hover))
            })
            .on_click(cx.listener(move |this, _, _, cx| {
                this.selected = Some(id.clone());
                cx.notify();
            }))
            .child(self.thumb(movie, 96., 54., cx))
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .gap_0p5()
                    .child(div().font_medium().truncate().child(title_with_year(movie)))
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .truncate()
                            .child(
                                [
                                    movie.format.clone().unwrap_or_default(),
                                    format_duration(movie.duration),
                                    format_size(movie.size),
                                ]
                                .into_iter()
                                .filter(|s| !s.is_empty())
                                .collect::<Vec<_>>()
                                .join(" · "),
                            ),
                    ),
            )
            .child(status_tag(movie))
    }

    fn render_details(
        &self,
        movie: &Movie,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme();
        let muted = theme.muted_foreground;
        let path = self.movie_path(movie);
        let companions = path.as_deref().map(files::companions).unwrap_or_default();
        let apple_tv = match movie.status {
            Status::Ready if movie.plays_as_is() => "Plays on Apple TV as is.".to_string(),
            Status::Ready => "Converted. Plays on Apple TV right away.".into(),
            Status::NeedsPrep => format!(
                "Needs converting before Apple TV can play it ({}). \
                 It starts by itself once the file has stopped changing for a minute.",
                movie.plan.clone().unwrap_or_default()
            ),
            Status::Queued => "Waiting for another conversion to finish.".into(),
            Status::Preparing => format!("Converting… {}%", (movie.progress * 100.0) as u32),
            Status::Failed => "Converting failed.".into(),
        };

        let field = |label: &str, value: String| {
            v_flex()
                .gap_0p5()
                .child(div().text_xs().text_color(muted).child(label.to_string()))
                .child(div().text_sm().child(value))
        };

        let info = v_flex()
            .id("details")
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .p_4()
            .gap_4()
            .child(self.thumb(movie, 308., 173., cx))
            .child(
                v_flex()
                    .gap_1()
                    .child(div().text_xl().font_semibold().child(movie.title.clone()))
                    .child(
                        div().text_sm().text_color(muted).child(
                            [
                                movie.year.map(|y| y.to_string()).unwrap_or_default(),
                                format_duration(movie.duration),
                                format_size(movie.size),
                            ]
                            .into_iter()
                            .filter(|s| !s.is_empty())
                            .collect::<Vec<_>>()
                            .join(" · "),
                        ),
                    ),
            )
            .child(
                v_flex()
                    .gap_2()
                    .child(field("Apple TV", apple_tv))
                    .when(movie.status == Status::Preparing, |col| {
                        col.child(Progress::new("progress").value((movie.progress * 100.0) as f32))
                    })
                    .when_some(movie.error.clone(), |col, error| {
                        col.child(div().text_xs().text_color(theme.danger).child(error))
                    }),
            )
            .child(field("File", movie.file.clone()))
            .when_some(movie.format.clone(), |col, format| {
                col.child(field("Format", format))
            })
            .when(!companions.is_empty(), |col| {
                col.child(field(
                    "Goes with it",
                    companions
                        .iter()
                        .filter_map(|p| p.file_name())
                        .map(|n| n.to_string_lossy().into_owned())
                        .collect::<Vec<_>>()
                        .join("\n"),
                ))
            });
        // The actions stay put at the bottom while the details scroll.
        v_flex().flex_1().min_h_0().child(info).child(
            div()
                .p_4()
                .border_t_1()
                .border_color(cx.theme().border)
                .child(self.render_actions(movie, cx)),
        )
    }

    fn render_actions(&self, movie: &Movie, cx: &mut Context<Self>) -> impl IntoElement {
        let can_convert = matches!(movie.status, Status::NeedsPrep | Status::Failed);
        let path = self.movie_path(movie);
        v_flex()
            .gap_2()
            .when(can_convert, |col| {
                let id = movie.id.clone();
                col.child(
                    Button::new("convert")
                        .primary()
                        .label(if movie.status == Status::Failed {
                            "Try Converting Again"
                        } else {
                            "Convert Now"
                        })
                        .on_click(cx.listener(move |this, _, _, cx| this.convert(id.clone(), cx))),
                )
            })
            .child(
                h_flex()
                    .gap_2()
                    .child(Button::new("rename").flex_1().label("Rename…").on_click({
                        let movie = movie.clone();
                        cx.listener(move |this, _, window, cx| this.open_rename(&movie, window, cx))
                    }))
                    .child(
                        Button::new("reveal")
                            .flex_1()
                            .label("Show in Finder")
                            .on_click(move |_, _, cx| {
                                if let Some(path) = &path {
                                    cx.reveal_path(path);
                                }
                            }),
                    ),
            )
            .child(
                Button::new("trash")
                    .danger()
                    .label("Move to Trash…")
                    .on_click({
                        let movie = movie.clone();
                        cx.listener(move |this, _, window, cx| {
                            this.confirm_trash(&movie, window, cx)
                        })
                    }),
            )
    }

    fn render_log(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme();
        v_flex()
            .border_t_1()
            .border_color(theme.border)
            .child(
                h_flex()
                    .px_4()
                    .py_1()
                    .justify_between()
                    .child(
                        div()
                            .text_xs()
                            .font_semibold()
                            .text_color(theme.muted_foreground)
                            .child("SERVER LOG"),
                    )
                    .child(
                        Button::new("log-toggle")
                            .ghost()
                            .xsmall()
                            .label(if self.show_log { "Hide" } else { "Show" })
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.show_log = !this.show_log;
                                this.log_scroll.scroll_to_bottom();
                                cx.notify();
                            })),
                    ),
            )
            .when(self.show_log, |col| {
                col.child(
                    div()
                        .id("log")
                        .h(px(150.))
                        .overflow_y_scroll()
                        .track_scroll(&self.log_scroll)
                        .px_4()
                        .pb_2()
                        .font_family("Menlo")
                        .text_xs()
                        .text_color(theme.muted_foreground)
                        .children(self.log.lines().into_iter().map(|line| div().child(line))),
                )
            })
    }
}

impl Render for MoviesServer {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        v_flex()
            .size_full()
            .bg(cx.theme().background)
            .text_color(cx.theme().foreground)
            .child(self.render_toolbar(cx))
            .child(self.render_library(window, cx))
            .child(self.render_log(cx))
    }
}

/// A tinted label with bright text: the theme's solid status colors put pale text on a
/// bright fill, which is hard to read.
fn status_tag(movie: &Movie) -> Tag {
    match movie.status {
        Status::Ready if movie.plays_as_is() => Tag::color(ColorName::Green).child("Plays as is"),
        Status::Ready => Tag::color(ColorName::Green).child("Converted"),
        Status::NeedsPrep => Tag::color(ColorName::Amber).child("Needs converting"),
        Status::Queued => Tag::color(ColorName::Gray).child("Waiting"),
        Status::Preparing => Tag::color(ColorName::Sky)
            .child(format!("Converting {}%", (movie.progress * 100.0) as u32)),
        Status::Failed => Tag::color(ColorName::Red).child("Failed"),
    }
}

fn title_with_year(movie: &Movie) -> String {
    match movie.year {
        Some(year) => format!("{} ({year})", movie.title),
        None => movie.title.clone(),
    }
}

fn format_duration(seconds: f64) -> String {
    let minutes = (seconds / 60.0).round() as u64;
    match minutes {
        0 => String::new(),
        m if m < 60 => format!("{m} min"),
        m => format!("{} h {} min", m / 60, m % 60),
    }
}

fn format_size(bytes: u64) -> String {
    let gb = bytes as f64 / 1e9;
    if gb >= 1.0 {
        format!("{gb:.1} GB")
    } else {
        format!("{:.0} MB", bytes as f64 / 1e6)
    }
}

fn display_path(path: &Path) -> String {
    match dirs::home_dir().and_then(|home| path.strip_prefix(home).ok().map(Path::to_path_buf)) {
        Some(rest) => format!("~/{}", rest.display()),
        None => path.display().to_string(),
    }
}
