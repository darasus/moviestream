//! Native macOS menu bar controls for the server and its library window.

use gpui_kit::{App, AsyncApp, Window};
use objc2::{
    AnyThread, DefinedClass, MainThreadMarker, MainThreadOnly, define_class, msg_send,
    rc::Retained, sel,
};
use objc2_app_kit::{
    NSImage, NSMenu, NSMenuItem, NSSquareStatusItemLength, NSStatusBar, NSStatusItem, NSView,
};
use objc2_foundation::{NSData, NSObject, NSSize, NSString, ns_string};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};

use crate::{CloseWindow, MoviesServer, OpenSettings, with_view};

/// The library owns the server, so take just that window off screen. A movie or
/// trailer in a separate window should keep playing.
pub fn keep_running_on_close(window: &Window, cx: &mut App) {
    let handle = HasWindowHandle::window_handle(window).expect("library window handle");
    let RawWindowHandle::AppKit(handle) = handle.as_raw() else {
        unreachable!("MovieStream requires AppKit");
    };
    // SAFETY: GPUI lends us its NSView on the main thread for the handle's lifetime.
    let view = unsafe { handle.ns_view.cast::<NSView>().as_ref() };
    let library = view.window().expect("library view is attached to a window");
    let hide = move |cx: &App| {
        let library = library.clone();
        // Ordering out can synchronously call back into GPUI. Release the app borrow first.
        cx.foreground_executor()
            .spawn(async move { library.orderOut(None) })
            .detach();
    };
    window.on_window_should_close(cx, {
        let hide = hide.clone();
        move |_, cx| {
            hide(cx);
            false
        }
    });
    cx.on_action(move |_: &CloseWindow, cx| hide(cx));
}

define_class!(
    #[unsafe(super = NSObject)]
    #[thread_kind = MainThreadOnly]
    #[ivars = AsyncApp]
    struct MovieStreamMenuTarget;

    impl MovieStreamMenuTarget {
        #[unsafe(method(showMovieStream:))]
        fn show(&self, _: &NSMenuItem) {
            self.ivars().update(|cx| with_view(cx, MoviesServer::show_window));
        }

        #[unsafe(method(openInBrowser:))]
        fn browser(&self, _: &NSMenuItem) {
            self.ivars().update(|cx| with_view(cx, MoviesServer::open_in_browser));
        }

        #[unsafe(method(toggleSharing:))]
        fn toggle(&self, _: &NSMenuItem) {
            self.ivars().update(|cx| with_view(cx, MoviesServer::toggle_sharing));
        }

        #[unsafe(method(openSettings:))]
        fn settings(&self, _: &NSMenuItem) {
            self.ivars().update(|cx| cx.dispatch_action(&OpenSettings));
        }

        #[unsafe(method(quitMovieStream:))]
        fn quit(&self, _: &NSMenuItem) {
            self.ivars().update(|cx| cx.quit());
        }
    }
);

pub struct MenuBar {
    item: Retained<NSStatusItem>,
    browser: Retained<NSMenuItem>,
    sharing: Retained<NSMenuItem>,
    // NSMenuItem holds its target weakly.
    _target: Retained<MovieStreamMenuTarget>,
}

impl MenuBar {
    pub fn new(cx: &App) -> Self {
        let mtm = MainThreadMarker::new().expect("main thread");
        let item = NSStatusBar::systemStatusBar().statusItemWithLength(NSSquareStatusItemLength);
        let button = item.button(mtm).expect("status bar button");
        let name = ns_string!("MovieStream");
        button.setToolTip(Some(name));
        let data = NSData::with_bytes(include_bytes!("../../server/web/mark.svg"));
        if let Some(image) = NSImage::initWithData(NSImage::alloc(), &data) {
            image.setSize(NSSize::new(20., 20.));
            image.setTemplate(true);
            image.setAccessibilityDescription(Some(name));
            button.setImage(Some(&image));
        } else {
            button.setTitle(ns_string!("▶"));
        }

        let target = MovieStreamMenuTarget::alloc(mtm).set_ivars(cx.to_async());
        let target: Retained<MovieStreamMenuTarget> = unsafe { msg_send![super(target), init] };
        let menu = NSMenu::new(mtm);
        menu.setAutoenablesItems(false);
        // All selectors below take the sending NSMenuItem as their only argument.
        let add = |title: &str, action| unsafe {
            let entry = menu.addItemWithTitle_action_keyEquivalent(
                &NSString::from_str(title),
                Some(action),
                ns_string!(""),
            );
            entry.setTarget(Some(&target));
            entry
        };
        add("Show MovieStream", sel!(showMovieStream:));
        add("Settings…", sel!(openSettings:));
        menu.addItem(&NSMenuItem::separatorItem(mtm));
        let browser = add("Open in Browser", sel!(openInBrowser:));
        let sharing = add("Start Sharing", sel!(toggleSharing:));
        menu.addItem(&NSMenuItem::separatorItem(mtm));
        add("Quit MovieStream", sel!(quitMovieStream:));
        item.setMenu(Some(&menu));
        Self {
            item,
            browser,
            sharing,
            _target: target,
        }
    }

    pub fn update(&self, running: bool, can_start: bool, busy: Option<&str>) {
        let title = busy.unwrap_or(if running {
            "Stop Sharing"
        } else {
            "Start Sharing"
        });
        self.sharing.setTitle(&NSString::from_str(title));
        self.sharing
            .setEnabled(busy.is_none() && (running || can_start));
        self.browser.setEnabled(running);
    }
}

impl Drop for MenuBar {
    fn drop(&mut self) {
        NSStatusBar::systemStatusBar().removeStatusItem(&self.item);
    }
}
