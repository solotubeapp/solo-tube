// A stand-in for YouTube's IFrame API (https://www.youtube.com/iframe_api) for end-to-end
// tests: CI runners get YouTube's bot check and the dev container can't reach YouTube.
// It plays on a wall clock, reports the same states and calls the same events, so the
// page's own player layer, captions, learning controls and word card can be tested.
// window.__ytEndAt (seconds) makes the video end there; window.__ytCalls records calls;
// window.__ytCard (HTML) is what the embed shows (the framing test card);
// window.__ytPlayers lists the players (state, id, time) for the tests.
// Like the real player in Chrome and Safari, playVideo() does nothing until the page has
// had a user gesture (autoplay policy), unless the player is muted: an "autoplay next
// video" that only works without that rule is a bug (QA, Chrome on a Mac, 2026-12-19).
// window.__ytAutoplayAllowed = true lifts the rule.
(function () {
  var calls = (window.__ytCalls = []);
  var players = (window.__ytPlayers = []);
  function gestured() {
    if (window.__ytAutoplayAllowed) return true;
    var ua = navigator.userActivation;
    return !ua || ua.hasBeenActive;
  }
  function Player(el, opts) {
    var f = document.createElement('iframe');
    f.title = 'YouTube video player';
    f.src = 'about:blank';
    f.style.background = 'linear-gradient(135deg,#2E6EBF,#173A6B)';
    // The framing matrix (e2e/framing.spec.ts) shows qa/testcard.mjs's test card here.
    if (window.__ytCard) f.srcdoc = window.__ytCard;
    el.replaceWith(f);
    this.f = f;
    this.ev = opts.events || {};
    this.t = (opts.playerVars && opts.playerVars.start) || 0;
    this.rate = 1;
    this.state = -1;
    this.id = opts.videoId;
    this.muted = false;
    players.push(this);
    calls.push('new:' + this.id);
    var self = this;
    // Like YouTube: the video is cued (state 5) when the player says it is ready; a
    // playVideo() in onReady then plays it.
    setTimeout(function () {
      if (self.destroyed) return;
      self.set(5);
      calls.push('ready');
      self.ev.onReady && self.ev.onReady({ target: self });
    }, 60);
  }
  Player.prototype.set = function (s) {
    this.state = s;
    this.ev.onStateChange && this.ev.onStateChange({ data: s });
  };
  Player.prototype.playVideo = function () {
    if (!this.muted && !gestured()) {
      calls.push('play-blocked');
      return;
    }
    calls.push('play');
    if (this.state === 1) return;
    var self = this;
    this.set(3);
    setTimeout(function () {
      self.base = self.t;
      self.at = performance.now();
      self.set(1);
      clearInterval(self.timer);
      self.timer = setInterval(function () {
        var end = window.__ytEndAt;
        if (end && self.getCurrentTime() >= end) {
          self.t = end;
          clearInterval(self.timer);
          self.set(0);
        }
      }, 100);
    }, 80);
  };
  Player.prototype.pauseVideo = function () {
    calls.push('pause');
    if (this.state !== 1) return;
    this.t = this.getCurrentTime();
    clearInterval(this.timer);
    this.set(2);
  };
  Player.prototype.seekTo = function (s) {
    calls.push('seek:' + Math.round(s * 10) / 10);
    this.t = s;
    this.base = s;
    this.at = performance.now();
  };
  Player.prototype.getCurrentTime = function () {
    return this.state === 1 ? this.base + ((performance.now() - this.at) / 1000) * this.rate : this.t;
  };
  Player.prototype.getDuration = function () {
    return 0;
  };
  Player.prototype.setPlaybackRate = function (r) {
    calls.push('rate:' + r);
    if (this.state === 1) {
      this.base = this.getCurrentTime();
      this.at = performance.now();
    }
    this.rate = r;
  };
  Player.prototype.mute = function () {
    calls.push('mute');
    this.muted = true;
  };
  Player.prototype.unMute = function () {
    calls.push('unmute');
    this.muted = false;
  };
  // Dictation reuses one player for sentences of other videos.
  Player.prototype.cueVideoById = function (o) {
    var id = typeof o === 'string' ? o : o.videoId;
    calls.push('cue:' + id);
    clearInterval(this.timer);
    this.id = id;
    this.t = (o && o.startSeconds) || 0;
    this.set(5);
  };
  Player.prototype.unloadModule = function () {};
  Player.prototype.getVideoData = function () {
    return { video_id: this.id };
  };
  Player.prototype.destroy = function () {
    calls.push('destroy');
    clearInterval(this.timer);
    this.f.remove();
    this.destroyed = true;
  };
  window.YT = { Player: Player };
  if (window.onYouTubeIframeAPIReady) window.onYouTubeIframeAPIReady();
})();
