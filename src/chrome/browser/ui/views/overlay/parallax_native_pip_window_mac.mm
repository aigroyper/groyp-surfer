// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/overlay/parallax_native_pip_window_mac.h"

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <optional>

#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "cc/layers/deadline_policy.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "components/viz/common/surfaces/surface_id.h"
#include "content/public/browser/context_factory.h"
#include "content/public/browser/overlay_window.h"
#include "content/public/browser/video_picture_in_picture_window_controller.h"
#include "content/public/browser/web_contents.h"
#include "services/media_session/public/cpp/media_position.h"
#include "third_party/skia/include/core/SkColor.h"
#include "ui/accelerated_widget_mac/accelerated_widget_mac.h"
#include "ui/accelerated_widget_mac/display_ca_layer_tree.h"
#include "ui/compositor/compositor.h"
#include "ui/compositor/layer.h"
#include "ui/compositor/layer_solid_color.h"
#include "ui/compositor/layer_surface.h"
#include "ui/compositor/recyclable_compositor_mac.h"
#include "ui/display/display.h"
#include "ui/display/screen.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"
#include "ui/gfx/mac/coordinate_conversion.h"

// PIP.framework (private, ships with macOS; WebKit, Safari and IINA use it).
// Only the instance side is declared: the class is looked up at runtime, so
// nothing links against the framework.
@class PIPViewController;

@protocol ParallaxPIPViewControllerDelegate <NSObject>
@optional
- (BOOL)pipShouldClose:(PIPViewController*)pip;
- (void)pipWillClose:(PIPViewController*)pip;
- (void)pipDidClose:(PIPViewController*)pip;
- (void)pipActionPlay:(PIPViewController*)pip;
- (void)pipActionPause:(PIPViewController*)pip;
- (void)pipActionStop:(PIPViewController*)pip;
// The skip back / skip forward buttons. interval is in seconds, negative for
// back. The window only shows them when this is implemented and the playback
// state has a duration.
- (void)pipAction:(PIPViewController*)pip skipInterval:(double)interval;
// The Skip Ad button, shown while the playback state has preroll attributes.
- (void)pipActionSkipPreroll:(PIPViewController*)pip;
@end

// PIPPrerollAttributes is looked up at runtime too; this is its factory, which
// WebKit uses for its Skip Ad button. An end time of 0 lets the ad be skipped
// at once (a later time shows a "Skip in N" countdown).
@protocol ParallaxPIPPrerollAttributesClass <NSObject>
- (id)prerollAttributesForAdContentWithRequiredLinearPlaybackEndTime:
          (double)endTime
                                               preferredTintColor:
                                                   (NSColor*)tintColor;
@end

// What the system window knows about playback: drives its skip buttons.
@interface PIPMutablePlaybackState : NSObject
@property(nonatomic) double contentDuration;
// 0 unknown (no skip buttons), 1 on demand (seekable), 2 live. As WebKit sets
// it: live when the duration is infinite, else on demand.
@property(nonatomic) NSInteger contentType;
// Non-nil while an ad plays: "Ad" badge, yellow scrubber, Skip Ad button.
@property(nonatomic, strong) id prerollAttributes;
- (void)setPlaybackRate:(double)rate
            elapsedTime:(double)elapsedTime
      timeControlStatus:(NSInteger)timeControlStatus;
@end

@interface PIPViewController : NSViewController
@property(nonatomic, weak) id<ParallaxPIPViewControllerDelegate> delegate;
@property(nonatomic, weak) NSWindow* replacementWindow;
@property(nonatomic) NSRect replacementRect;
@property(nonatomic) BOOL playing;
@property(nonatomic) BOOL userCanResize;
@property(nonatomic) NSSize aspectRatio;
- (void)presentViewControllerAsPictureInPicture:(NSViewController*)controller;
- (void)updatePlaybackStateUsingBlock:
    (void (^)(PIPMutablePlaybackState* state))block;
@end

namespace {

class ParallaxNativePipWindowMac;

Class PIPViewControllerClass() {
  static Class cls = [] {
    NSBundle* bundle = [NSBundle
        bundleWithPath:@"/System/Library/PrivateFrameworks/PIP.framework"];
    if (!bundle || ![bundle load]) {
      return Class(nil);
    }
    Class found = NSClassFromString(@"PIPViewController");
    if (!found ||
        ![found instancesRespondToSelector:@selector
                (presentViewControllerAsPictureInPicture:)] ||
        ![found instancesRespondToSelector:@selector(setAspectRatio:)] ||
        ![found instancesRespondToSelector:@selector(setDelegate:)]) {
      return Class(nil);
    }
    return found;
  }();
  return cls;
}

}  // namespace

// The view the system window hosts. Layer-hosting: its layer is the root the
// compositor's CALayer tree is drawn into.
@interface ParallaxPipContentView : NSView
- (void)fitSublayers;
@property(nonatomic, copy) void (^sizeChanged)(void);
@end

@implementation ParallaxPipContentView
@synthesize sizeChanged = _sizeChanged;

- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }
  return self;
}

// Keeps the compositor's layers (DisplayCALayerTree's flipped layer) the size
// of the view. They are created at 0x0 and only follow the root through
// autoresizing, which goes wrong if the root already had a size.
- (void)fitSublayers {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (CALayer* sublayer in self.layer.sublayers) {
    sublayer.frame = self.layer.bounds;
  }
  [CATransaction commit];
}

- (BOOL)isOpaque {
  return YES;
}

- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self fitSublayers];
  if (_sizeChanged) {
    _sizeChanged();
  }
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (_sizeChanged) {
    _sizeChanged();
  }
}

- (void)viewDidChangeBackingProperties {
  [super viewDidChangeBackingProperties];
  if (_sizeChanged) {
    _sizeChanged();
  }
}
@end

// Forwards PIPViewController callbacks to the C++ window.
@interface ParallaxPipDelegate : NSObject <ParallaxPIPViewControllerDelegate>
@property(nonatomic, copy) BOOL (^shouldClose)(void);
@property(nonatomic, copy) void (^didClose)(void);
@property(nonatomic, copy) void (^play)(void);
@property(nonatomic, copy) void (^pause)(void);
@property(nonatomic, copy) void (^stop)(void);
@property(nonatomic, copy) void (^skip)(double interval);
@property(nonatomic, copy) void (^skipAd)(void);
- (void)disconnect;
@end

@implementation ParallaxPipDelegate
@synthesize shouldClose = _shouldClose;
@synthesize didClose = _didClose;
@synthesize play = _play;
@synthesize pause = _pause;
@synthesize stop = _stop;
@synthesize skip = _skip;
@synthesize skipAd = _skipAd;

- (void)disconnect {
  _shouldClose = nil;
  _didClose = nil;
  _play = nil;
  _pause = nil;
  _stop = nil;
  _skip = nil;
  _skipAd = nil;
}

- (BOOL)pipShouldClose:(PIPViewController*)pip {
  return _shouldClose ? _shouldClose() : YES;
}

- (void)pipDidClose:(PIPViewController*)pip {
  if (_didClose) {
    _didClose();
  }
}

- (void)pipActionPlay:(PIPViewController*)pip {
  if (_play) {
    _play();
  }
}

- (void)pipActionPause:(PIPViewController*)pip {
  if (_pause) {
    _pause();
  }
}

- (void)pipActionStop:(PIPViewController*)pip {
  if (_stop) {
    _stop();
  }
}

- (void)pipAction:(PIPViewController*)pip skipInterval:(double)interval {
  if (_skip) {
    _skip(interval);
  }
}

- (void)pipActionSkipPreroll:(PIPViewController*)pip {
  if (_skipAd) {
    _skipAd();
  }
}
@end

namespace {

class ParallaxNativePipWindowMac : public content::VideoOverlayWindow,
                                   public ui::AcceleratedWidgetMacNSView {
 public:
  explicit ParallaxNativePipWindowMac(
      content::VideoPictureInPictureWindowController* controller)
      : controller_(controller) {
    view_ = [[ParallaxPipContentView alloc]
        initWithFrame:NSMakeRect(0, 0, 480, 270)];
    content_controller_ = [[NSViewController alloc] init];
    // Layer-hosting view. The tree goes on the layer before the layer goes on
    // the view, as in NativeWidgetNSWindowBridge, so its 0x0 flipped sublayer
    // grows with the view.
    CALayer* root = [CALayer layer];
    root.backgroundColor = NSColor.blackColor.CGColor;
    ca_layer_tree_ = std::make_unique<ui::DisplayCALayerTree>(root);
    view_.layer = root;
    view_.wantsLayer = YES;
    [view_ fitSublayers];
    content_controller_.view = view_;

    compositor_ = std::make_unique<ui::RecyclableCompositorMac>(
        content::GetContextFactory());
    compositor_->widget()->SetNSView(this);
    compositor_->compositor()->SetBackgroundColor(SK_ColorBLACK);

    root_layer_ = ui::Layer::Create(ui::LAYER_SOLID_COLOR);
    root_layer_->AsSolidColor()->SetColor(SkColors::kBlack);
    surface_layer_ = ui::Layer::Create(ui::LAYER_SURFACE);
    surface_layer_->AsSurface()->SetFallbackBackgroundColor(SkColors::kBlack);
    root_layer_->Add(surface_layer_.get());
    compositor_->compositor()->SetRootLayer(root_layer_.get());

    base::WeakPtr<ParallaxNativePipWindowMac> weak =
        weak_factory_.GetWeakPtr();
    view_.sizeChanged = ^{
      if (weak) {
        weak->OnViewSizeChanged();
      }
    };

    delegate_ = [[ParallaxPipDelegate alloc] init];
    delegate_.shouldClose = ^BOOL {
      return YES;
    };
    delegate_.didClose = ^{
      if (weak) {
        weak->OnSystemWindowClosed();
      }
    };
    delegate_.play = ^{
      if (weak) {
        weak->controller_->Play();
      }
    };
    delegate_.pause = ^{
      if (weak) {
        weak->controller_->Pause();
      }
    };
    delegate_.stop = ^{
      if (weak) {
        weak->OnSystemStop();
      }
    };
    delegate_.skip = ^(double interval) {
      if (weak) {
        weak->OnSystemSkip(interval);
      }
    };
    delegate_.skipAd = ^{
      if (weak) {
        weak->controller_->SkipAd();
      }
    };
  }

  ParallaxNativePipWindowMac(const ParallaxNativePipWindowMac&) = delete;
  ParallaxNativePipWindowMac& operator=(const ParallaxNativePipWindowMac&) =
      delete;

  ~ParallaxNativePipWindowMac() override {
    weak_factory_.InvalidateWeakPtrs();
    [delegate_ disconnect];
    view_.sizeChanged = nil;
    DismissSystemWindow();
    RemoveChildFrameSink();
    compositor_->compositor()->SetRootLayer(nullptr);
    compositor_->widget()->ResetNSView();
    surface_layer_.reset();
    root_layer_.reset();
    compositor_.reset();
    ca_layer_tree_.reset();
  }

  // content::VideoOverlayWindow:
  bool IsActive() const override { return false; }

  void Close() override { Hide(); }

  void ShowInactive() override {
    if (visible_) {
      return;
    }
    Class pip_class = PIPViewControllerClass();
    if (!pip_class) {
      return;
    }
    exit_posted_ = false;

    pip_ = [[pip_class alloc] init];
    pip_.delegate = delegate_;
    pip_.userCanResize = YES;
    pip_.playing = playback_state_ == kPlaying;
    pip_.aspectRatio = AspectRatio();
    PushPlaybackState();

    // Where the window animates back to when it returns to the tab.
    if (content::WebContents* contents = controller_->GetWebContents()) {
      NSWindow* window =
          contents->GetTopLevelNativeWindow().GetNativeNSWindow();
      if (window) {
        pip_.replacementWindow = window;
        pip_.replacementRect = window.contentView.bounds;
      }
    }

    visible_ = true;
    compositor_->Unsuspend();
    UpdateCompositorSize();
    [pip_ presentViewControllerAsPictureInPicture:content_controller_];
  }

  void Hide() override {
    if (!visible_) {
      return;
    }
    visible_ = false;
    DismissSystemWindow();
    compositor_->Suspend();
  }

  bool IsVisible() const override { return visible_; }

  gfx::Rect GetBounds() override {
    NSWindow* window = view_.window;
    if (!window) {
      return gfx::Rect(gfx::Size(NSWidth(view_.bounds), NSHeight(view_.bounds)));
    }
    NSRect in_window = [view_ convertRect:view_.bounds toView:nil];
    return gfx::ScreenRectFromNSRect(
        [window convertRectToScreen:in_window]);
  }

  void UpdateNaturalSize(const gfx::Size& natural_size) override {
    natural_size_ = natural_size;
    if (pip_) {
      pip_.aspectRatio = AspectRatio();
    }
  }

  void SetPlaybackState(PlaybackState playback_state) override {
    playback_state_ = playback_state;
    if (pip_) {
      pip_.playing = playback_state == kPlaying;
    }
    PushPlaybackState();
  }

  void SetSurfaceId(const viz::SurfaceId& surface_id) override {
    RemoveChildFrameSink();
    compositor_->compositor()->AddChildFrameSink(surface_id.frame_sink_id());
    child_frame_sink_ = surface_id.frame_sink_id();
    surface_layer_->AsSurface()->SetShowSurface(
        surface_id, surface_layer_->bounds().size(),
        cc::DeadlinePolicy::UseDefaultDeadline(),
        /*stretch_content_to_fill_bounds=*/true);
  }

  // The system window has its own fixed controls (play/pause, skip, Skip Ad,
  // close, back to tab). It has no button for these, and it takes every click
  // itself, so buttons drawn into our own view could never be pressed
  // (checked on macOS 27). Track and slide changes stay on the Now Playing
  // media keys.
  void SetPlayPauseButtonVisibility(bool is_visible) override {}
  // The site offers "skip ad" (Media Session skipad action): the system window
  // shows its own Ad badge and Skip Ad button.
  void SetSkipAdButtonVisibility(bool is_visible) override {
    if (skip_ad_visible_ == is_visible) {
      return;
    }
    skip_ad_visible_ = is_visible;
    PushPlaybackState();
  }
  void SetNextTrackButtonVisibility(bool is_visible) override {}
  void SetPreviousTrackButtonVisibility(bool is_visible) override {}
  void SetHidePictureInPictureButtonVisibility(bool is_visible) override {}
  void SetMicrophoneMuted(bool muted) override {}
  void SetCameraState(bool turned_on) override {}
  void SetMediaMuted(bool muted) override {}
  void SetToggleMicrophoneButtonVisibility(bool is_visible) override {}
  void SetToggleCameraButtonVisibility(bool is_visible) override {}
  void SetHangUpButtonVisibility(bool is_visible) override {}
  void SetNextSlideButtonVisibility(bool is_visible) override {}
  void SetPreviousSlideButtonVisibility(bool is_visible) override {}
  void SetMediaPosition(const media_session::MediaPosition& position) override {
    position_ = position;
    PushPlaybackState();
  }
  void SetSourceTitle(const std::u16string& source_title) override {}
  void SetFaviconImages(
      const std::vector<media_session::MediaImage>& images) override {}
  void SetPlaybackControlsVisibility(bool is_visible) override {}
  void SetImmersiveVideoOptions(const content::ImmersiveOptions& options) override {}

  // ui::AcceleratedWidgetMacNSView:
  void AcceleratedWidgetCALayerParamsUpdated(
      gfx::CALayerParams ca_layer_params) override {
    ca_layer_tree_->UpdateCALayerTree(std::move(ca_layer_params));
  }

 private:
  NSSize AspectRatio() const {
    if (natural_size_.IsEmpty()) {
      return NSMakeSize(16, 9);
    }
    return NSMakeSize(natural_size_.width(), natural_size_.height());
  }

  void OnViewSizeChanged() {
    UpdateCompositorSize();
    if (visible_) {
      // Tells the page (resize event on the PiP window) the new size.
      controller_->UpdateLayerBounds();
    }
  }

  void UpdateCompositorSize() {
    NSSize size = view_.bounds.size;
    gfx::Size dip_size(std::max<int>(1, size.width),
                       std::max<int>(1, size.height));
    display::Screen* screen = display::Screen::Get();
    display::Display display =
        view_.window ? screen->GetDisplayMatching(GetBounds())
                     : screen->GetPrimaryDisplay();
    float scale = view_.window ? view_.window.backingScaleFactor
                               : display.device_scale_factor();
    gfx::Size pixel_size(dip_size.width() * scale, dip_size.height() * scale);

    root_layer_->SetBounds(gfx::Rect(dip_size));
    surface_layer_->SetBounds(gfx::Rect(dip_size));
    surface_layer_->AsSurface()->SetSurfaceSize(dip_size);
    compositor_->UpdateSurface(pixel_size, scale, display.GetColorSpaces(),
                               display.id(), display.display_frequency());
  }

  // Tells the system window the duration, position and rate, which is what
  // makes it show its skip back / skip forward buttons. Live streams (no
  // finite duration) and videos without a position get no skip buttons.
  void PushPlaybackState() {
    if (!pip_ || ![pip_ respondsToSelector:@selector(
                                updatePlaybackStateUsingBlock:)]) {
      return;
    }
    double duration = 0;
    double elapsed = 0;
    double rate = 0;
    NSInteger content_type = 0;
    if (position_ && position_->duration().is_inf()) {
      content_type = 2;  // Live.
    } else if (position_ && position_->duration().is_positive()) {
      content_type = 1;  // On demand.
      duration = position_->duration().InSecondsF();
      elapsed = std::clamp(position_->GetPosition().InSecondsF(), 0.0,
                           duration);
      rate = playback_state_ == kPlaying ? position_->playback_rate() : 0;
    }
    // AVPlayerTimeControlStatus: 0 paused, 2 playing.
    NSInteger status = playback_state_ == kPlaying ? 2 : 0;
    id preroll = nil;
    if (skip_ad_visible_) {
      id<ParallaxPIPPrerollAttributesClass> preroll_class =
          (id<ParallaxPIPPrerollAttributesClass>)NSClassFromString(
              @"PIPPrerollAttributes");
      if ([preroll_class respondsToSelector:@selector
                         (prerollAttributesForAdContentWithRequiredLinearPlaybackEndTime:
                                                              preferredTintColor:)]) {
        preroll = [preroll_class
            prerollAttributesForAdContentWithRequiredLinearPlaybackEndTime:0
                                                        preferredTintColor:nil];
      }
    }
    @try {
      [pip_ updatePlaybackStateUsingBlock:^(PIPMutablePlaybackState* state) {
        if ([state respondsToSelector:@selector(setContentType:)]) {
          state.contentType = content_type;
        }
        if ([state respondsToSelector:@selector(setPrerollAttributes:)]) {
          state.prerollAttributes = preroll;
        }
        if ([state respondsToSelector:@selector(setContentDuration:)]) {
          state.contentDuration = duration;
        }
        if ([state respondsToSelector:@selector
                   (setPlaybackRate:elapsedTime:timeControlStatus:)]) {
          [state setPlaybackRate:rate elapsedTime:elapsed
               timeControlStatus:status];
        }
      }];
    } @catch (NSException* exception) {
      LOG(WARNING) << "PiP playback state failed: "
                   << base::SysNSStringToUTF8(exception.reason);
    }
  }

  // Skip back / forward buttons of the system window (interval in seconds,
  // negative for back).
  void OnSystemSkip(double interval) {
    if (!position_ || position_->duration().is_inf()) {
      return;
    }
    base::TimeDelta target =
        position_->GetPosition() + base::Seconds(interval);
    target = std::clamp(target, base::TimeDelta(), position_->duration());
    controller_->SeekTo(target);
  }

  // The close button (X) of the system window: close and pause, like the
  // close button of Chromium's window.
  void OnSystemStop() {
    if (visible_) {
      PostExit(PictureInPictureWindowManager::UiBehavior::
                   kCloseWindowAndPauseVideo);
    }
  }

  // The system window closed on its own: the button that sends the video back
  // to the tab (or the close button, already handled by OnSystemStop).
  void OnSystemWindowClosed() {
    if (!visible_) {
      // We dismissed it ourselves (Hide); nothing more to tell Chromium.
      return;
    }
    // Gone already; Hide() must not dismiss it again. visible_ stays true until
    // Chromium closes the window through Hide(), since the controller ignores
    // a close for a window that already reads as hidden.
    pip_ = nil;
    PostExit(PictureInPictureWindowManager::UiBehavior::
                 kCloseWindowAndFocusOpener);
  }

  void PostExit(PictureInPictureWindowManager::UiBehavior behavior) {
    if (exit_posted_) {
      return;
    }
    exit_posted_ = true;
    using UiBehavior = PictureInPictureWindowManager::UiBehavior;
    // Out of the PIP.framework callback before Chromium tears things down.
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(
                       [](UiBehavior behavior) {
                         PictureInPictureWindowManager::GetInstance()
                             ->ExitPictureInPictureViaWindowUi(behavior);
                       },
                       behavior));
  }

  void DismissSystemWindow() {
    if (!pip_) {
      return;
    }
    PIPViewController* pip = pip_;
    pip_ = nil;
    // The system window may already be closing on its own (its X button posts
    // the exit, then dismisses itself before our task runs). AppKit asserts if
    // we dismiss a controller it no longer presents, so only dismiss what is
    // still presented, and never let a stray assertion take the browser down.
    if (![pip.presentedViewControllers containsObject:content_controller_]) {
      return;
    }
    @try {
      [pip dismissViewController:content_controller_];
    } @catch (NSException* exception) {
      LOG(WARNING) << "PiP dismiss failed: "
                   << base::SysNSStringToUTF8(exception.reason);
    }
  }

  void RemoveChildFrameSink() {
    if (child_frame_sink_) {
      compositor_->compositor()->RemoveChildFrameSink(*child_frame_sink_);
      child_frame_sink_.reset();
    }
  }

  raw_ptr<content::VideoPictureInPictureWindowController> controller_;

  ParallaxPipContentView* __strong view_;
  NSViewController* __strong content_controller_;
  PIPViewController* __strong pip_;
  ParallaxPipDelegate* __strong delegate_;

  std::unique_ptr<ui::DisplayCALayerTree> ca_layer_tree_;
  std::unique_ptr<ui::RecyclableCompositorMac> compositor_;
  std::unique_ptr<ui::Layer> root_layer_;
  std::unique_ptr<ui::Layer> surface_layer_;
  std::optional<viz::FrameSinkId> child_frame_sink_;

  gfx::Size natural_size_;
  PlaybackState playback_state_ = kPaused;
  std::optional<media_session::MediaPosition> position_;
  bool skip_ad_visible_ = false;
  bool visible_ = false;
  bool exit_posted_ = false;

  base::WeakPtrFactory<ParallaxNativePipWindowMac> weak_factory_{this};
};

}  // namespace

std::unique_ptr<content::VideoOverlayWindow> ParallaxMaybeCreateNativePipWindow(
    content::VideoPictureInPictureWindowController* controller) {
  if (!PIPViewControllerClass()) {
    return nullptr;
  }
  // Video calls keep Chromium's window (camera, microphone, hang up).
  if (content::WebContents* contents = controller->GetWebContents()) {
    scoped_refptr<MediaStreamCaptureIndicator> indicator =
        MediaCaptureDevicesDispatcher::GetInstance()
            ->GetMediaStreamCaptureIndicator();
    if (indicator && indicator->IsCapturingUserMedia(contents)) {
      return nullptr;
    }
  }
  return std::make_unique<ParallaxNativePipWindowMac>(controller);
}
