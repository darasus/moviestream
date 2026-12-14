//! Preparation, converted copies and per-movie metadata controls.
use super::*;

#[derive(Default)]
pub(super) struct StoragePanel {
    pub info: Option<api::Storage>,
    pub busy: bool,
    pub error: Option<String>,
    pub checked: Option<Instant>,
}

impl MoviesServer {
    pub(super) fn prepare(
        &mut self,
        id: String,
        autoplay: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.autoplay.as_ref() == Some(&id) {
            self.autoplay = None;
            cx.notify();
            return;
        }
        let port = self.settings.port;
        self.autoplay = autoplay.then(|| id.clone());
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { api::prepare(port, &id) })
                .await;
            this.update_in(cx, |this, window, cx| {
                if let Err(e) = result {
                    this.autoplay = None;
                    window.push_notification(
                        Notification::error(format!("Couldn’t prepare this movie. {e}")),
                        cx,
                    );
                }
                this.refresh(false, cx);
            })
            .ok();
        })
        .detach();
    }

    pub(super) fn storage_action(&mut self, action: &'static str, cx: &mut Context<Self>) {
        if !self.running() || self.storage.busy {
            return;
        }
        self.storage.busy = true;
        self.storage.error = None;
        let port = self.settings.port;
        let folder = self.settings.folder.clone();
        cx.spawn(async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { api::storage(port, action) })
                .await;
            this.update(cx, |this, cx| {
                if folder != this.settings.folder {
                    return;
                }
                this.storage.busy = false;
                this.storage.checked = Some(Instant::now());
                match result {
                    Ok(info) => this.storage.info = Some(info),
                    Err(e) => {
                        this.storage.error = Some(format!("Couldn’t update converted copies. {e}"))
                    }
                }
                if !action.is_empty() {
                    this.refresh(false, cx);
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    pub(super) fn confirm_cleanup(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let detail = "This removes unused conversions across all folders. Originals, watch history \
                      and active streams stay intact. Future movies in this folder will be \
                      prepared on demand.";
        let answer = window.prompt(
            PromptLevel::Warning,
            "Clear unused converted copies?",
            Some(detail),
            &["Clear Copies", "Cancel"],
            cx,
        );
        cx.spawn(async move |this, cx| {
            if answer.await == Ok(0) {
                this.update(cx, |this, cx| this.storage_action("clear", cx))
                    .ok();
            }
        })
        .detach();
    }

    pub(super) fn open_match(&self, movie: &Movie, window: &mut Window, cx: &mut Context<Self>) {
        let input = cx.new(|cx| InputState::new(window, cx).default_value(movie.title.clone()));
        let state = cx.new(|_| Search::default());
        let id = movie.id.clone();
        let port = self.settings.port;
        let manual = movie.manual_match;
        let file = movie.file.clone();
        let view = cx.entity().downgrade();
        let focus = std::cell::Cell::new(true);
        window.open_dialog(cx, move |dialog, window, cx| {
            if focus.replace(false) {
                input.focus_handle(cx).focus(window, cx);
            }
            let search = state.read(cx);
            let mut rows = v_flex()
                .id("options")
                .max_h(px(175.))
                .overflow_y_scroll()
                .gap_1();
            for item in &search.results {
                let year = item.release_date.get(..4).unwrap_or("—");
                let label = format!("{} ({}) · TMDB {}", item.title, year, item.id);
                rows = rows.child(match_button(label, item.id, port, id.clone(), view.clone()));
            }
            if manual {
                rows = rows.child(match_button(
                    "Restore Automatic Match".into(),
                    0,
                    port,
                    id.clone(),
                    view.clone(),
                ));
            }
            let button = Button::new("search-tmdb")
                .primary()
                .label(if search.busy {
                    "Searching…"
                } else {
                    "Search"
                })
                .disabled(search.busy)
                .on_click({
                    let input = input.clone();
                    let state = state.clone();
                    move |_, window, cx| {
                        let title = input.read(cx).value().trim().to_string();
                        if !title.is_empty() {
                            state.update(cx, |s, cx| s.search(port, title, window, cx));
                        }
                    }
                });
            let note = "Choose a title to update this movie on every screen. \
                        Local poster files take precedence.";
            dialog.title("Fix Movie Match").w(px(530.)).child(
                v_flex()
                    .gap_3()
                    .child(div().text_sm().line_clamp(1).child(file.clone()))
                    .child(
                        h_flex()
                            .gap_2()
                            .child(div().flex_1().child(Input::new(&input)))
                            .child(button),
                    )
                    .when(!search.message.is_empty(), |col| {
                        col.child(div().text_sm().child(search.message.clone()))
                    })
                    .child(rows)
                    .child(
                        div()
                            .text_sm()
                            .text_color(cx.theme().muted_foreground)
                            .child(note),
                    ),
            )
        });
    }
}

#[derive(Default)]
struct Search {
    busy: bool,
    message: String,
    results: Vec<api::Match>,
}

impl Search {
    fn search(&mut self, port: u16, title: String, window: &mut Window, cx: &mut Context<Self>) {
        self.busy = true;
        self.results.clear();
        self.message.clear();
        cx.spawn_in(window, async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { api::matches(port, &title) })
                .await;
            this.update_in(cx, |s, window, _| {
                s.busy = false;
                match result {
                    Ok(results) if results.is_empty() => {
                        s.message = "No matches. Try another title.".into()
                    }
                    Ok(results) => s.results = results,
                    Err(_) => {
                        s.message = "Search failed. Check the connection and TMDB key.".into()
                    }
                }
                window.refresh();
            })
            .ok();
        })
        .detach();
        window.refresh();
    }
}

fn match_button(
    label: String,
    tmdb: u64,
    port: u16,
    id: String,
    view: WeakEntity<MoviesServer>,
) -> Button {
    Button::new(SharedString::from(format!("match-{tmdb}")))
        .label(label)
        .on_click(move |_, window, cx| {
            window.close_dialog(cx);
            let id = id.clone();
            view.update(cx, |_, cx| {
                window.push_notification("Updating movie details…", cx);
                cx.spawn_in(window, async move |this, cx| {
                    let result = cx
                        .background_executor()
                        .spawn(async move { api::set_match(port, &id, tmdb) })
                        .await;
                    this.update_in(cx, |this, window, cx| match result {
                        Ok(()) => this.refresh(false, cx),
                        Err(e) => window.push_notification(
                            Notification::error(format!("Couldn’t update movie details. {e}")),
                            cx,
                        ),
                    })
                    .ok();
                })
                .detach();
            })
            .ok();
        })
}
