//! Windows for watching, made with Apple's own views: AVKit's player (the one QuickTime and
//! the TV app use: scrubbing, full screen, picture in picture, audio and subtitle menus) for
//! movies, and a web view for YouTube trailers.

use std::{cell::Cell, ptr::NonNull, rc::Rc};

use block2::RcBlock;
use objc2::{MainThreadMarker, MainThreadOnly, rc::Retained, runtime::ProtocolObject};
use objc2_app_kit::{
    NSBackingStoreType, NSColor, NSEvent, NSEventMask, NSEventModifierFlags, NSScreen, NSView,
    NSWindow, NSWindowCollectionBehavior, NSWindowStyleMask, NSWindowWillCloseNotification,
};
use objc2_av_foundation::AVPlayer;
use objc2_av_kit::{AVPlayerView, AVPlayerViewControlsStyle};
use objc2_core_media::{CMTime, kCMTimeZero};
use objc2_foundation::{
    NSNotification, NSNotificationCenter, NSObjectProtocol, NSPoint, NSRect, NSSize, NSString,
    NSURL, NSURLRequest,
};
use objc2_web_kit::{WKAudiovisualMediaTypes, WKWebView, WKWebViewConfiguration};

pub struct PlayerWindow {
    window: Retained<NSWindow>,
    player: Option<Retained<AVPlayer>>,
    closed: Rc<Cell<bool>>,
    observer: Retained<ProtocolObject<dyn NSObjectProtocol>>,
    key_monitor: Option<Retained<objc2::runtime::AnyObject>>,
}

impl PlayerWindow {
    /// Plays a movie from `url`, starting `start` seconds in.
    pub fn movie(url: &str, title: &str, start: f64) -> Option<Self> {
        let mtm = MainThreadMarker::new()?;
        let url = NSURL::URLWithString(&NSString::from_str(url))?;
        unsafe {
            let player = AVPlayer::playerWithURL(&url, mtm);
            if start > 1.0 {
                player.seekToTime_toleranceBefore_toleranceAfter(
                    CMTime::with_seconds(start, 600),
                    kCMTimeZero,
                    kCMTimeZero,
                );
            }
            let view = AVPlayerView::initWithFrame(AVPlayerView::alloc(mtm), NSRect::ZERO);
            view.setPlayer(Some(&player));
            view.setControlsStyle(AVPlayerViewControlsStyle::Floating);
            view.setShowsFullScreenToggleButton(true);
            view.setAllowsPictureInPicturePlayback(true);
            let window = Self::open(title, &view, mtm);
            window.makeFirstResponder(Some(&view)); // so Space plays and pauses
            player.play();
            let stop = player.clone();
            Some(Self::new(window, Some(player), move || stop.pause()))
        }
    }

    /// Shows a web page that plays a video (the server's trailer page).
    pub fn trailer(url: &str, title: &str) -> Option<Self> {
        let mtm = MainThreadMarker::new()?;
        let url = NSURL::URLWithString(&NSString::from_str(url))?;
        unsafe {
            let config = WKWebViewConfiguration::new(mtm);
            config.setMediaTypesRequiringUserActionForPlayback(WKAudiovisualMediaTypes::None);
            config.preferences().setElementFullscreenEnabled(true);
            let web = WKWebView::initWithFrame_configuration(
                WKWebView::alloc(mtm),
                NSRect::ZERO,
                &config,
            );
            web.loadRequest(&NSURLRequest::requestWithURL(&url));
            let window = Self::open(&format!("{title} – Trailer"), &web, mtm);
            let stop = web.clone();
            Some(Self::new(window, None, move || {
                stop.pauseAllMediaPlaybackWithCompletionHandler(None);
                stop.closeAllMediaPresentationsWithCompletionHandler(None);
            }))
        }
    }

    /// A black 16:9 window in the middle of the screen, with `view` filling it.
    unsafe fn open(title: &str, view: &NSView, mtm: MainThreadMarker) -> Retained<NSWindow> {
        let screen = NSScreen::mainScreen(mtm).map(|s| s.visibleFrame());
        let width = screen.map_or(1120.0, |s| (s.size.width * 0.7).clamp(640.0, 1600.0));
        let size = NSSize::new(width, (width * 9.0 / 16.0).round());
        let style = NSWindowStyleMask::Titled
            | NSWindowStyleMask::Closable
            | NSWindowStyleMask::Miniaturizable
            | NSWindowStyleMask::Resizable
            | NSWindowStyleMask::FullSizeContentView;
        let window = unsafe {
            NSWindow::initWithContentRect_styleMask_backing_defer(
                NSWindow::alloc(mtm),
                NSRect::new(NSPoint::ZERO, size),
                style,
                NSBackingStoreType::Buffered,
                false,
            )
        };
        // We hold on to it; AppKit mustn't free it when it closes.
        unsafe { window.setReleasedWhenClosed(false) };
        window.setTitle(&NSString::from_str(title));
        window.setTitlebarAppearsTransparent(true);
        window.setBackgroundColor(Some(&NSColor::blackColor()));
        window.setCollectionBehavior(NSWindowCollectionBehavior::FullScreenPrimary);
        window.setMinSize(NSSize::new(480.0, 270.0));
        window.setContentView(Some(view));
        window.center();
        window.makeKeyAndOrderFront(None);
        window
    }

    fn new(
        window: Retained<NSWindow>,
        player: Option<Retained<AVPlayer>>,
        on_close: impl Fn() + 'static,
    ) -> Self {
        let closed = Rc::new(Cell::new(false));
        let flag = closed.clone();
        // Stop the sound the moment the window closes, not at the app's next check.
        let block = RcBlock::new(move |_: NonNull<NSNotification>| {
            flag.set(true);
            on_close();
        });
        let observer = unsafe {
            NSNotificationCenter::defaultCenter().addObserverForName_object_queue_usingBlock(
                Some(NSWindowWillCloseNotification),
                Some(&window),
                None,
                &block,
            )
        };
        // The app's menus (drawn by GPUI) have no Close item, so ⌘W is handled here.
        let target = window.clone();
        let monitor = RcBlock::new(move |event: NonNull<NSEvent>| -> *mut NSEvent {
            let e = unsafe { event.as_ref() };
            let is_cmd_w = e.modifierFlags().contains(NSEventModifierFlags::Command)
                && e.charactersIgnoringModifiers()
                    .is_some_and(|c| c.to_string() == "w");
            if is_cmd_w && e.window(target.mtm()).is_some_and(|w| *w == *target) {
                target.performClose(None);
                return std::ptr::null_mut();
            }
            event.as_ptr()
        });
        let key_monitor = unsafe {
            NSEvent::addLocalMonitorForEventsMatchingMask_handler(NSEventMask::KeyDown, &monitor)
        };
        Self {
            window,
            player,
            closed,
            observer,
            key_monitor,
        }
    }

    pub fn is_open(&self) -> bool {
        !self.closed.get()
    }

    pub fn focus(&self) {
        self.window.makeKeyAndOrderFront(None);
    }

    /// Where the movie is and how long it is, in seconds, once it has loaded.
    pub fn position(&self) -> Option<(f64, f64)> {
        let player = self.player.as_ref()?;
        unsafe {
            let duration = player.currentItem()?.duration().seconds();
            let position = player.currentTime().seconds();
            (duration.is_finite() && duration > 0.0 && position.is_finite())
                .then_some((position, duration))
        }
    }
}

impl Drop for PlayerWindow {
    fn drop(&mut self) {
        unsafe {
            NSNotificationCenter::defaultCenter().removeObserver((*self.observer).as_ref());
            if let Some(monitor) = self.key_monitor.take() {
                NSEvent::removeMonitor(&monitor);
            }
        }
        if let Some(player) = &self.player {
            unsafe { player.pause() };
        }
        if self.is_open() {
            self.window.close();
        }
    }
}
