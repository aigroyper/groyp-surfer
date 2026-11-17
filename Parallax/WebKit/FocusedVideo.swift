import WebKit

/// Lets one autoplaying video play at a time, the way Safari and Chrome treat feeds.
///
/// Muted autoplay videos (X, Reddit, Instagram) only play while they are the visible one
/// closest to the vertical middle of the viewport; the rest are paused and resumed when they
/// become the closest again. A video the person started, or one playing with sound, wins and
/// holds every muted one paused while it is on screen. Only videos this script paused are
/// resumed, so a video the person paused stays paused. Fewer decoding videos also keeps the
/// page's memory down, which is what gets long feeds' Web Content process killed.
///
/// Live video is never touched. A video fed by a MediaStream (`srcObject`: a Meet, Zoom or
/// Teams tile, a webcam preview, a screen share) is a call, not a feed. Those tiles are muted
/// and sit side by side, so the feed rule paused all but one, and Meet restarted them at once:
/// dozens of pause/play cycles a second and frozen tiles. A page that restarts a video this
/// script paused, without a click, gets that video back for good, so no site can end up in
/// that tug of war.
///
/// Main frame only: an iframe's viewport middle is not the window's middle.
enum FocusedVideo {
    static let pageSource = """
    (() => {
      if (window.__parallaxFocusedVideo) return;
      window.__parallaxFocusedVideo = true;
      const held = new WeakSet();     // paused by this script, may be resumed
      const ours = new WeakSet();     // a pause event this script caused
      const resuming = new WeakSet(); // a play event this script caused
      const pausedAt = new WeakMap(); // when this script last paused a video
      const spared = new WeakSet();   // the page restarted it after a pause: never hold again
      let chosen = null;              // started by the person, wins while on screen
      let timer = 0, last = 0;
      const playing = v => !v.paused && !v.ended;
      const quiet = v => v.muted || v.volume === 0;
      const special = v => v === document.pictureInPictureElement || v === document.fullscreenElement
        || (document.fullscreenElement && document.fullscreenElement.contains(v));
      const visible = (v, vh, vw) => {
        const r = v.getBoundingClientRect();
        if (r.width < 2 || r.height < 2) return 0;
        const h = Math.min(r.bottom, vh) - Math.max(r.top, 0);
        const w = Math.min(r.right, vw) - Math.max(r.left, 0);
        if (h <= 0 || w <= 0) return 0;
        return (h * w) / (r.width * r.height);
      };
      const live = v => !!v.srcObject || spared.has(v);
      const hold = v => { ours.add(v); held.add(v); pausedAt.set(v, Date.now()); v.pause(); };
      const update = () => {
        last = Date.now(); timer = 0;
        const vh = window.innerHeight, vw = window.innerWidth, mid = vh / 2;
        const videos = Array.from(document.getElementsByTagName("video")).filter(v => !live(v));
        if (chosen && (!chosen.isConnected || !playing(chosen) || visible(chosen, vh, vw) === 0)) chosen = null;
        let leader = chosen;
        if (!leader) {
          leader = videos.find(v => playing(v) && !quiet(v) && visible(v, vh, vw) > 0) || null;
        }
        if (!leader) {
          let best = Infinity;
          for (const v of videos) {
            if (!quiet(v) || !(playing(v) || held.has(v))) continue;
            if (visible(v, vh, vw) < 0.5) continue;
            const r = v.getBoundingClientRect();
            const d = Math.abs((r.top + r.bottom) / 2 - mid);
            if (d < best) { best = d; leader = v; }
          }
        }
        for (const v of videos) {
          if (special(v) || !quiet(v) || v === chosen) continue;
          if (v === leader) {
            if (held.has(v) && v.paused) { held.delete(v); resuming.add(v); v.play().catch(() => {}); }
          } else if (playing(v)) {
            hold(v);
          }
        }
      };
      const schedule = () => {
        if (timer) return;
        const wait = Math.max(0, 150 - (Date.now() - last));
        timer = setTimeout(update, wait);
      };
      document.addEventListener("play", e => {
        const v = e.target;
        if (!(v instanceof HTMLVideoElement)) return;
        const clicked = !!(navigator.userActivation && navigator.userActivation.isActive);
        if (resuming.has(v)) {
          resuming.delete(v);
        } else if (held.has(v) && !clicked && Date.now() - (pausedAt.get(v) || 0) < 2000) {
          spared.add(v);             // the page wants this one playing
        }
        held.delete(v);
        if (clicked) chosen = v;
        schedule();
      }, true);
      document.addEventListener("pause", e => {
        const v = e.target;
        if (!(v instanceof HTMLVideoElement)) return;
        if (ours.has(v)) { ours.delete(v); return; }
        held.delete(v);              // paused by the page or the person: leave it paused
        if (v === chosen) chosen = null;
        schedule();
      }, true);
      document.addEventListener("volumechange", schedule, true);
      document.addEventListener("scroll", schedule, {capture: true, passive: true});
      window.addEventListener("resize", schedule, {passive: true});
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
    }
}
