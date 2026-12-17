import 'dart:math' as math;

import 'package:universal_web/js_interop.dart';
import 'package:universal_web/web.dart' as web;

import 'dom_utils.dart';
import 'motion_state.dart';
import 'process_progress.dart';

/// Owns motion preferences, visibility and the page's single canvas scheduler.
class MotionRuntime {
  MotionRuntime({required this.events});

  final EventScope events;
  final MotionState state = MotionState();
  final Set<void Function()> _listeners = {};
  final Map<int, (void Function(double), bool)> _tasks = {};
  final Map<web.Element, bool> _visibility = {};
  final Map<web.Element, web.Animation> _animations = {};
  final List<double> _frameCosts = [];
  late final web.MediaQueryList _reduction;
  late final web.HTMLElement _body;
  late final List<web.Element> _loops;
  web.IntersectionObserver? _observer;
  web.PerformanceObserver? _performanceObserver;
  _HeroMotion? _hero;
  final List<_PortfolioMotion> _portfolio = [];
  web.HTMLElement? _navIndicator;
  web.HTMLElement? _navLink;
  web.Element? _wire;
  int? _frame;
  int _taskId = 0;
  int _frameCount = 0;
  int _longTasks = 0;
  double _longTaskMax = 0;
  double _lastTime = 0;
  double deltaSeconds = 0;
  bool _disposed = false;
  bool _profile = false;
  bool _longTaskSupported = false;
  String accent = '#ff4433';
  String foreground = '#f3f3f0';

  bool get reduced => state.reduced;
  bool get documentVisible => state.documentVisible;
  bool get ambientAllowed => state.ambientAllowed;
  bool isVisible(web.Element element) => _visibility[element] ?? false;

  void mount() {
    _body = web.document.body!;
    final palette = web.window.getComputedStyle(_body);
    final accentToken = palette.getPropertyValue('--accent').trim();
    final foregroundToken = palette.getPropertyValue('--fg').trim();
    if (accentToken.isNotEmpty) accent = accentToken;
    if (foregroundToken.isNotEmpty) foreground = foregroundToken;
    _reduction = web.window.matchMedia('(prefers-reduced-motion: reduce)');
    state.update(reducedBySystem: _reduction.matches, documentVisible: !web.document.hidden);
    _loops = documentElements('[data-motion-loop]');
    events.listen(_reduction, 'change', (_) => _change(reducedBySystem: _reduction.matches));
    events.listen(web.document, 'visibilitychange', (_) => _change(documentVisible: !web.document.hidden));
    _mountMarquees();
    _profile = web.window.location.search.contains('motionProfile=1');
    if (_profile) _mountProfiling();
    _mountVisibility();
    final network = web.document.querySelector('.hero-network');
    if (network != null) _hero = _HeroMotion(this, network as web.HTMLElement)..mount();
    var index = 0;
    for (final thumb in documentElements('.work-thumb')) {
      _portfolio.add(_PortfolioMotion(this, thumb as web.HTMLElement, ++index)..mount());
    }
    _mountSupportingMotion();
    _sync();
  }

  void addPolicyListener(void Function() listener) => _listeners.add(listener);
  void removePolicyListener(void Function() listener) => _listeners.remove(listener);

  void setModalOpen(bool open) => _change(modalOpen: open);

  void _mountMarquees() {
    for (final band in documentElements('.motion-marquee-band')) {
      final track = band.querySelector('.motion-marquee') as web.HTMLElement?;
      final copy = track?.firstElementChild;
      if (track == null || copy == null) continue;

      void fit() {
        if (_disposed) return;
        final copyWidth = copy.getBoundingClientRect().width;
        if (copyWidth <= 0 || band.clientWidth <= 0) return;
        // Keep a full viewport of text after travelling one complete copy.
        final copies = math.max(2, (band.clientWidth / copyWidth).ceil() + 1);
        while (track.childElementCount < copies) {
          track.appendChild(copy.cloneNode(true));
        }
        while (track.childElementCount > copies) {
          track.lastElementChild!.remove();
        }
        track.style.setProperty('--marquee-shift', '-${copyWidth}px');
      }

      fit();
      try {
        final observer =
            web.ResizeObserver(
                ((JSArray<web.ResizeObserverEntry> entries, web.ResizeObserver observer) => fit()).toJS,
              )
              ..observe(band)
              ..observe(copy);
        _cleanup.add(() => observer.disconnect());
      } catch (_) {
        events.listen(web.window, 'resize', (_) => fit(), passive: true);
      }
    }
  }

  void _change({bool? reducedBySystem, bool? documentVisible, bool? modalOpen}) {
    if (_disposed) return;
    if (!state.update(
      reducedBySystem: reducedBySystem,
      documentVisible: documentVisible,
      modalOpen: modalOpen,
    )) {
      return;
    }
    if (!ambientAllowed) _cancelAnimations();
    _sync();
  }

  void _mountVisibility() {
    try {
      _observer = web.IntersectionObserver(
        ((JSArray<web.IntersectionObserverEntry> entries, web.IntersectionObserver observer) {
          for (final entry in entries.toDart) {
            _visibility[entry.target] = entry.isIntersecting;
          }
          _sync(notifyPolicy: false);
        }).toJS,
        web.IntersectionObserverInit(threshold: 0.toJS),
      );
      for (final element in _loops) {
        _observer!.observe(element);
      }
    } catch (_) {
      // Without observation, retain static artwork rather than invisible loops.
      _observer?.disconnect();
      _observer = null;
    }
  }

  void _sync({bool notifyPolicy = true}) {
    if (_disposed) return;
    setClass(_body, 'motion-reduced', state.reducedBySystem);
    final root = web.document.documentElement!;
    setClass(root, 'motion-reduced', state.reducedBySystem);
    for (final element in _loops) {
      setClass(element, 'motion-running', ambientAllowed && isVisible(element));
    }
    _hero?.sync();
    for (final effect in _portfolio) {
      effect.sync();
    }
    if (notifyPolicy) {
      for (final listener in _listeners.toList()) {
        listener();
      }
    }
    _ensureFrame();
    _publishProfile();
  }

  /// All frame-based effects share one browser callback. Background tasks are
  /// additionally suspended while a case dialog owns the visitor's attention.
  void Function() registerFrameTask(void Function(double timestamp) callback, {bool background = false}) {
    if (_disposed) return () {};
    final id = ++_taskId;
    _tasks[id] = (callback, background);
    _ensureFrame();
    return () {
      _tasks.remove(id);
      _ensureFrame();
      _publishProfile();
    };
  }

  bool get _hasRunnableTasks => !reduced && documentVisible && _tasks.values.any((task) => !task.$2 || ambientAllowed);

  void _ensureFrame() {
    if (_disposed || !_hasRunnableTasks) {
      if (_frame != null) web.window.cancelAnimationFrame(_frame!);
      _frame = null;
      _lastTime = 0;
      return;
    }
    _frame ??= web.window.requestAnimationFrame(_tick.toJS);
  }

  void _tick(double timestamp) {
    _frame = null;
    if (_disposed || !_hasRunnableTasks) return;
    deltaSeconds = _lastTime == 0 ? 1 / 60 : ((timestamp - _lastTime) / 1000).clamp(0.0, .032);
    _lastTime = timestamp;
    final start = _profile ? web.window.performance.now() : 0.0;
    for (final entry in _tasks.entries.toList()) {
      if (!_tasks.containsKey(entry.key) || (entry.value.$2 && !ambientAllowed)) continue;
      entry.value.$1(timestamp);
    }
    if (_profile) {
      _frameCosts.add(web.window.performance.now() - start);
      if (_frameCosts.length > 600) _frameCosts.removeAt(0);
      _frameCount++;
    }
    _ensureFrame();
    if (_profile && _frameCount % 60 == 0) _publishProfile();
  }

  void _mountProfiling() {
    try {
      _longTaskSupported = web.PerformanceObserver.supportedEntryTypes.toDart.any((type) => type.toDart == 'longtask');
      if (!_longTaskSupported) return;
      _performanceObserver = web.PerformanceObserver(
        ((web.PerformanceObserverEntryList list, web.PerformanceObserver observer) {
          for (final entry in list.getEntries().toDart) {
            _longTasks++;
            _longTaskMax = math.max(_longTaskMax, entry.duration);
          }
          _publishProfile();
        }).toJS,
      )..observe(web.PerformanceObserverInit(type: 'longtask'));
    } catch (_) {
      _performanceObserver = null;
      _longTaskSupported = false;
    }
  }

  void _publishProfile() {
    if (!_profile) return;
    final target = web.document.getElementById('agencyRuntime');
    if (target == null) return;
    final costs = [..._frameCosts]..sort();
    final p95 = costs.isEmpty ? 0.0 : costs[((costs.length - 1) * .95).ceil()];
    target
      ..setAttribute('data-motion-frame-p95', p95.toStringAsFixed(3))
      ..setAttribute('data-motion-frame-max', costs.isEmpty ? '0' : costs.last.toStringAsFixed(3))
      ..setAttribute('data-motion-frame-count', '$_frameCount')
      ..setAttribute('data-motion-tasks', '${_tasks.length}')
      ..setAttribute('data-motion-raf', _frame == null ? '0' : '1')
      ..setAttribute('data-motion-long-tasks', '$_longTasks')
      ..setAttribute('data-motion-long-task-supported', '$_longTaskSupported')
      ..setAttribute('data-motion-long-task-max', _longTaskMax.toStringAsFixed(3))
      ..setAttribute('data-motion-reduced', '$reduced')
      ..setAttribute('data-motion-visible', '$documentVisible');
  }

  void _play(web.Element target, Map<String, Object> frames, int milliseconds) {
    _animations.remove(target)?.cancel();
    if (reduced || !documentVisible || state.modalOpen) return;
    try {
      final animation = target.animate(
        frames.jsify()! as JSObject,
        web.KeyframeAnimationOptions(duration: milliseconds.toJS, easing: 'cubic-bezier(.16,1,.3,1)'),
      );
      _animations[target] = animation;
      animation.onfinish = ((web.Event event) {
        if (_animations[target] == animation) _animations.remove(target);
        animation.cancel();
      }).toJS;
    } catch (_) {
      // Canonical CSS and SVG attributes already represent the final state.
    }
  }

  void redrawConstellation() {
    for (final line in documentElements('#constel .cl.sel')) {
      _play(line, {
        'strokeDashoffset': ['1', '0'],
      }, 400);
    }
    final shape = web.document.getElementById('constShape');
    if (shape != null) {
      _play(shape, {
        'strokeDashoffset': ['1', '0'],
      }, 400);
    }
  }

  void markNavigation(web.Element? link) {
    if (_navIndicator == null) return;
    if (link == null) {
      _navLink = null;
      _navIndicator!.classList.remove('is-visible');
      return;
    }
    _navLink = link as web.HTMLElement;
    final parent = web.document.getElementById('primaryNavigation')!.getBoundingClientRect();
    final rect = link.getBoundingClientRect();
    if (rect.width == 0) return;
    _navIndicator!.style
      ..setProperty('width', '5px')
      ..setProperty('transform', 'translateX(${rect.left - parent.left + rect.width / 2 - 2.5}px)');
    _navIndicator!.classList.add('is-visible');
  }

  void _mountSupportingMotion() {
    _navIndicator = web.document.querySelector('.nav-indicator') as web.HTMLElement?;
    final first = web.document.querySelector('#primaryNavigation a');
    markNavigation(first);
    events.listen(web.window, 'resize', (_) => markNavigation(_navLink));
    for (final link in documentElements('.nav-cta, .hero-ctas a')) {
      events.listen(link, 'click', (event) => _drawWire(link as web.HTMLElement, event));
    }
    _mountProcessTimeline();
  }

  void _mountProcessTimeline() {
    final stage = web.document.getElementById('timelineStage') as web.HTMLElement?;
    final pin = web.document.getElementById('timelinePin') as web.HTMLElement?;
    final timeline = web.document.getElementById('timelineEl') as web.HTMLElement?;
    final track = web.document.getElementById('processTrack') as web.HTMLElement?;
    if (stage == null || pin == null || timeline == null || track == null) return;
    final rtl = web.document.documentElement?.getAttribute('dir') == 'rtl';
    final rows = childElements(track, '.process-step').cast<web.HTMLElement>();
    final indicators = childElements(timeline, '.process-progress-step').cast<web.HTMLElement>();
    int? renderFrame;
    int? settleTimer;
    int? settleFrame;
    double horizontalTravel = 0;
    double verticalTravel = 0;
    double verticalStep = 0;
    double stickyTop = 0;
    double renderedTravel = 0;
    double lastFrameTime = 0;
    double lastWheelAt = 0;
    int anchorStep = 0;
    bool hasInitialRender = false;
    bool approachingFromOutside = true;
    bool isAutoSettling = false;
    double settleStartY = 0;
    double settleTargetY = 0;
    double settleStartTime = 0;
    double lastWrittenScrollY = 0;

    double stageTop() => stage.getBoundingClientRect().top + web.window.scrollY;

    double pinStart() => stageTop() - stickyTop;

    double scrollProgress() =>
        processPinProgress(scrollY: web.window.scrollY, pinStart: pinStart(), verticalTravel: verticalTravel);

    void setCurrentStep(int index) {
      for (var step = 0; step < rows.length; step++) {
        setClass(rows[step], 'is-current', step == index);
        setClass(rows[step], 'is-complete', step < index);
        if (step == index) {
          rows[step].setAttribute('aria-current', 'step');
        } else {
          rows[step].removeAttribute('aria-current');
        }
      }
      for (var step = 0; step < indicators.length; step++) {
        setClass(indicators[step], 'is-current', step == index);
        setClass(indicators[step], 'is-complete', step < index);
      }
    }

    void applyTrack(double travel) {
      final direction = rtl ? 1 : -1;
      track.style.transform = 'translate3d(${direction * travel}px,0,0)';
    }

    void clearSettleTimer() {
      if (settleTimer == null) return;
      web.window.clearTimeout(settleTimer!);
      settleTimer = null;
    }

    void stopAutoSettle() {
      if (settleFrame != null) {
        web.window.cancelAnimationFrame(settleFrame!);
        settleFrame = null;
      }
      isAutoSettling = false;
    }

    double measurePanelHeight() {
      final probe = timeline.cloneNode(true) as web.HTMLElement;
      probe
        ..removeAttribute('id')
        ..style.position = 'absolute'
        ..style.top = '0'
        ..style.left = '-10000px'
        ..style.width = '${timeline.clientWidth}px'
        ..style.height = 'auto'
        ..style.overflow = 'visible'
        ..style.visibility = 'hidden';
      final probeTrack = probe.querySelector('.process-list') as web.HTMLElement;
      probeTrack
        ..removeAttribute('id')
        ..style.position = 'relative'
        ..style.inset = 'auto'
        ..style.display = 'flex'
        ..style.flexDirection = 'column'
        ..style.alignItems = 'stretch'
        ..style.width = '100%'
        ..style.height = 'auto'
        ..style.transform = 'none'
        ..style.overflow = 'visible';
      final probeRows = childElements(probeTrack, '.process-step').cast<web.HTMLElement>();
      for (final row in probeRows) {
        row
          ..style.flex = '0 0 auto'
          ..style.width = '100%'
          ..style.height = 'auto'
          ..style.minHeight = '0'
          ..style.overflow = 'visible'
          ..style.alignSelf = 'stretch';
      }
      web.document.body!.append(probe);
      final height = probeRows.map((row) => row.getBoundingClientRect().height).fold<double>(0, math.max);
      probe.remove();
      return height;
    }

    void resetEnhancedLayout() {
      clearSettleTimer();
      stopAutoSettle();
      if (renderFrame != null) {
        web.window.cancelAnimationFrame(renderFrame!);
        renderFrame = null;
      }
      lastFrameTime = 0;
      hasInitialRender = false;
      approachingFromOutside = true;
      renderedTravel = 0;
      setClass(_body, 'process-scroll', false);
      stage.style.removeProperty('height');
      pin.style.removeProperty('top');
      timeline.style.removeProperty('height');
      track.style.removeProperty('transform');
      track.style.removeProperty('width');
      horizontalTravel = 0;
      verticalTravel = 0;
      verticalStep = 0;
      stickyTop = 0;
      for (final row in rows) {
        setClass(row, 'is-current', false);
        setClass(row, 'is-complete', false);
        row.removeAttribute('aria-current');
      }
      for (final indicator in indicators) {
        setClass(indicator, 'is-current', false);
        setClass(indicator, 'is-complete', false);
      }
    }

    void configure() {
      if (_disposed) return;
      final enhanced = !reduced && web.window.innerHeight >= 620;
      setClass(_body, 'process-scroll', enhanced);
      if (!enhanced) {
        resetEnhancedLayout();
        return;
      }
      final previousHorizontalTravel = horizontalTravel;
      track.style.width = '${timeline.clientWidth}px';
      final listTop = web.window.innerWidth <= 600 ? 30.0 : 36.0;
      final measuredTimelineHeight = measurePanelHeight() + listTop;
      final headerHeight =
          double.tryParse(
            web.window
                .getComputedStyle(web.document.documentElement!)
                .getPropertyValue('--header-height')
                .replaceAll('px', '')
                .trim(),
          ) ??
          72;
      final availableHeight = web.window.innerHeight - headerHeight - 24;
      timeline.style.height = '${measuredTimelineHeight}px';
      final pinHeight = pin.getBoundingClientRect().height;
      if (pinHeight > availableHeight) {
        // Dense translations use the simple reading flow instead of a clipped panel.
        resetEnhancedLayout();
        return;
      }
      final maxTop = math.max(headerHeight + 12, web.window.innerHeight - pinHeight - 12).toDouble();
      stickyTop = ((headerHeight + web.window.innerHeight - pinHeight) / 2)
          .clamp(headerHeight + 12, maxTop)
          .toDouble();
      pin.style.top = '${stickyTop}px';
      horizontalTravel = (timeline.clientWidth * math.max(0, rows.length - 1)).toDouble();
      if (hasInitialRender && previousHorizontalTravel > 0 && horizontalTravel != previousHorizontalTravel) {
        renderedTravel = renderedTravel * (horizontalTravel / previousHorizontalTravel);
      }
      // Each step gets a touchpad-friendly scroll span while the panel is pinned.
      verticalStep = processStepScrollDistance(web.window.innerHeight.toDouble());
      verticalTravel = verticalStep * math.max(0, rows.length - 1);
      stage.style.height = '${pin.offsetHeight + verticalTravel}px';
    }

    void renderNow({bool snap = false}) {
      if (_disposed) return;
      if (reduced) {
        configure();
        return;
      }
      if (!web.document.body!.classList.contains('process-scroll')) return;
      if (!documentVisible || state.modalOpen) return;
      final progress = scrollProgress();
      final targetTravel = horizontalTravel * progress;
      if (snap || !hasInitialRender) {
        renderedTravel = targetTravel;
        hasInitialRender = true;
      }
      final nearestStep = processActiveStep(progress: progress, stepCount: rows.length);
      final stepOffset = pinStart() + verticalStep * nearestStep;
      if (rows.length > 1 && (web.window.scrollY - stepOffset).abs() <= 2 && (targetTravel - renderedTravel).abs() < 0.5) {
        renderedTravel = horizontalTravel * nearestStep / (rows.length - 1);
      }
      final displayProgress = horizontalTravel > 0 ? (renderedTravel / horizontalTravel).clamp(0.0, 1.0) : progress;
      final displayStep = processActiveStep(progress: displayProgress, stepCount: rows.length);
      applyTrack(renderedTravel);
      if (rows.isNotEmpty) {
        setCurrentStep(displayStep);
        final offset = web.window.scrollY - pinStart();
        if (offset < -20) {
          anchorStep = 0;
          approachingFromOutside = true;
        } else if (offset > verticalTravel + 20) {
          anchorStep = rows.length - 1;
          approachingFromOutside = true;
        }
      }
    }

    void renderTick(double timestamp) {
      renderFrame = null;
      if (_disposed || reduced) {
        if (reduced) configure();
        return;
      }
      if (!web.document.body!.classList.contains('process-scroll')) return;
      if (!documentVisible || state.modalOpen) return;

      final progress = scrollProgress();
      var targetTravel = horizontalTravel * progress;
      final nearestStep = processActiveStep(progress: progress, stepCount: rows.length);
      final stepOffset = pinStart() + verticalStep * nearestStep;
      if (rows.length > 1 && (web.window.scrollY - stepOffset).abs() <= 2) {
        targetTravel = horizontalTravel * nearestStep / (rows.length - 1);
      }

      if (!hasInitialRender) {
        renderedTravel = targetTravel;
        hasInitialRender = true;
      } else {
        final dt = lastFrameTime == 0 ? 1 / 60 : ((timestamp - lastFrameTime) / 1000).clamp(0.001, 0.05);
        // Frame-rate independent damping smooths discrete wheel ticks and trackpad inertia.
        final alpha = 1 - math.exp(-18.0 * dt);
        renderedTravel += (targetTravel - renderedTravel) * alpha;
        if ((targetTravel - renderedTravel).abs() < 0.35) {
          renderedTravel = targetTravel;
        }
      }
      lastFrameTime = timestamp;

      final displayProgress = horizontalTravel > 0 ? (renderedTravel / horizontalTravel).clamp(0.0, 1.0) : progress;
      final displayStep = processActiveStep(progress: displayProgress, stepCount: rows.length);
      applyTrack(renderedTravel);
      if (rows.isNotEmpty) {
        setCurrentStep(displayStep);
        if (!isAutoSettling) {
          final offset = web.window.scrollY - pinStart();
          if (offset < -20) {
            anchorStep = 0;
            approachingFromOutside = true;
          } else if (offset > verticalTravel + 20) {
            anchorStep = rows.length - 1;
            approachingFromOutside = true;
          }
        }
      }

      if ((targetTravel - renderedTravel).abs() >= 0.35) {
        renderFrame ??= web.window.requestAnimationFrame(renderTick.toJS);
      } else {
        lastFrameTime = 0;
        if (rows.isNotEmpty) setCurrentStep(nearestStep);
      }
    }

    // Scroll feedback is event-driven, including while ambient motion is paused.
    // One pending callback coalesces scroll, resize and layout notifications.
    void schedule() {
      if (_disposed) return;
      if (reduced) {
        if (renderFrame != null) web.window.cancelAnimationFrame(renderFrame!);
        renderFrame = null;
        lastFrameTime = 0;
        stopAutoSettle();
        renderNow(snap: true);
        return;
      }
      if (!documentVisible || state.modalOpen) {
        if (renderFrame != null) web.window.cancelAnimationFrame(renderFrame!);
        renderFrame = null;
        lastFrameTime = 0;
        stopAutoSettle();
        return;
      }
      renderFrame ??= web.window.requestAnimationFrame(renderTick.toJS);
    }

    void beginSettleScroll(double targetY, int targetStep) {
      clearSettleTimer();
      stopAutoSettle();
      if ((web.window.scrollY - targetY).abs() <= 1.5) {
        anchorStep = targetStep;
        approachingFromOutside = false;
        schedule();
        return;
      }
      isAutoSettling = true;
      settleStartY = web.window.scrollY;
      settleTargetY = targetY;
      settleStartTime = 0;
      lastWrittenScrollY = settleStartY;
      final distance = (settleTargetY - settleStartY).abs();
      final durationMs = (200 + distance * 0.45).clamp(220.0, 380.0);

      void step(double timestamp) {
        settleFrame = null;
        if (_disposed || reduced || !isAutoSettling || !documentVisible || state.modalOpen) {
          stopAutoSettle();
          return;
        }
        if ((web.window.scrollY - lastWrittenScrollY).abs() > 4) {
          stopAutoSettle();
          return;
        }
        if (settleStartTime == 0) settleStartTime = timestamp - 16.0;
        final t = ((timestamp - settleStartTime) / durationMs).clamp(0.0, 1.0);
        final eased = 1 - math.pow(1 - t, 3).toDouble();
        final nextY = settleStartY + (settleTargetY - settleStartY) * eased;
        lastWrittenScrollY = nextY;
        web.window.scrollTo(web.ScrollToOptions(top: nextY, behavior: 'instant'));
        schedule();
        if (t < 1.0) {
          settleFrame = web.window.requestAnimationFrame(step.toJS);
        } else {
          isAutoSettling = false;
          anchorStep = targetStep;
          approachingFromOutside = false;
          schedule();
        }
      }

      settleFrame = web.window.requestAnimationFrame(step.toJS);
    }

    void scheduleSettle({int delayMs = 220}) {
      clearSettleTimer();
      if (isAutoSettling || reduced) return;
      settleTimer = web.window.setTimeout(
        (() {
          settleTimer = null;
          if (_disposed || reduced || verticalTravel <= 0 || rows.length < 2) return;
          if (!documentVisible || state.modalOpen || !_body.classList.contains('process-scroll')) return;
          final sinceWheel = web.window.performance.now() - lastWheelAt;
          if (sinceWheel < 200) {
            scheduleSettle(delayMs: (220 - sinceWheel).ceil());
            return;
          }
          final offset = web.window.scrollY - pinStart();
          if (offset <= 0 || offset >= verticalTravel) {
            if (offset < -20) {
              anchorStep = 0;
              approachingFromOutside = true;
            } else if (offset <= 0) {
              anchorStep = 0;
              approachingFromOutside = false;
            } else if (offset > verticalTravel + 20) {
              anchorStep = rows.length - 1;
              approachingFromOutside = true;
            } else {
              anchorStep = rows.length - 1;
              approachingFromOutside = false;
            }
            return;
          }
          final progress = scrollProgress();
          final targetStep = approachingFromOutside
              ? processActiveStep(progress: progress, stepCount: rows.length)
              : processSettleStep(progress: progress, stepCount: rows.length, anchorStep: anchorStep);
          final targetY = pinStart() + verticalStep * targetStep;
          beginSettleScroll(targetY, targetStep);
        }).toJS,
        null,
        delayMs,
      );
    }

    void goToStep(int index) {
      clearSettleTimer();
      stopAutoSettle();
      if (verticalTravel <= 0 || rows.isEmpty) return;
      final bounded = index.clamp(0, rows.length - 1).toInt();
      anchorStep = bounded;
      approachingFromOutside = false;
      final target = pinStart() + verticalStep * bounded;
      if ((web.window.scrollY - target).abs() > 2) {
        web.window.scrollTo(web.ScrollToOptions(top: target, behavior: 'instant'));
      }
      setCurrentStep(bounded);
      schedule();
    }

    events.listen(web.document, 'keydown', (event) {
      if (!track.matches(':focus')) return;
      if (!event.isA<web.KeyboardEvent>() || rows.isEmpty) return;
      final key = event as web.KeyboardEvent;
      if (!const {'ArrowLeft', 'ArrowRight', 'Home', 'End'}.contains(key.key)) return;
      key.preventDefault();
      if (key.key == 'Home') {
        goToStep(0);
      } else if (key.key == 'End') {
        goToStep(rows.length - 1);
      } else {
        final forward = rtl ? key.key == 'ArrowLeft' : key.key == 'ArrowRight';
        final current = processActiveStep(progress: scrollProgress(), stepCount: rows.length);
        goToStep(current + (forward ? 1 : -1));
      }
    });

    events.listen(web.window, 'scroll', (_) {
      schedule();
      if (!isAutoSettling) scheduleSettle();
    }, passive: true);
    events.listen(web.window, 'wheel', (_) {
      lastWheelAt = web.window.performance.now();
      stopAutoSettle();
      scheduleSettle();
    }, passive: true);
    events.listen(web.window, 'touchstart', (_) {
      stopAutoSettle();
      clearSettleTimer();
    }, passive: true);
    events.listen(web.window, 'touchmove', (_) {
      lastWheelAt = web.window.performance.now();
      stopAutoSettle();
      scheduleSettle();
    }, passive: true);
    events.listen(web.window, 'load', (_) {
      configure();
      renderNow(snap: true);
    });
    events.listen(web.window, 'resize', (_) {
      configure();
      renderNow(snap: true);
    }, passive: true);
    addPolicyListener(schedule);
    _cleanup.add(() {
      removePolicyListener(schedule);
      clearSettleTimer();
      stopAutoSettle();
      if (renderFrame != null) web.window.cancelAnimationFrame(renderFrame!);
      renderFrame = null;
    });
    try {
      final observer =
          web.ResizeObserver(
              ((JSArray<web.ResizeObserverEntry> entries, web.ResizeObserver observer) {
                configure();
                schedule();
              }).toJS,
            )
            ..observe(timeline)
            ..observe(web.document.body!);
      _cleanup.add(() => observer.disconnect());
    } catch (_) {
      // Initial, scroll, resize and load updates remain available without RO.
    }
    configure();
    renderNow(snap: true);
  }

  final List<void Function()> _cleanup = [];

  void _drawWire(web.HTMLElement link, web.Event event) {
    _wire?.remove();
    _wire = null;
    if (reduced || !documentVisible || state.modalOpen) return;
    final href = link.getAttribute('href');
    if (href == null || !href.startsWith('#')) return;
    final destination = web.document.getElementById(href.substring(1));
    if (destination == null) return;
    final sourceRect = link.getBoundingClientRect();
    final targetRect = destination.getBoundingClientRect();
    final click = event.isA<web.MouseEvent>() ? event as web.MouseEvent : null;
    final x1 = click != null && click.detail > 0 ? click.clientX.toDouble() : sourceRect.left + sourceRect.width / 2;
    final y1 = click != null && click.detail > 0 ? click.clientY.toDouble() : sourceRect.top + sourceRect.height / 2;
    final x2 = targetRect.left + math.min(240, targetRect.width / 2);
    final y2 = (targetRect.top + 60).clamp(80.0, math.max(80.0, web.window.innerHeight - 80.0));
    final svg = web.document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    svg
      ..setAttribute('class', 'motion-wire')
      ..setAttribute('aria-hidden', 'true')
      ..setAttribute('focusable', 'false')
      ..setAttribute('viewBox', '0 0 ${web.window.innerWidth} ${web.window.innerHeight}')
      ..setAttribute('width', '${web.window.innerWidth}')
      ..setAttribute('height', '${web.window.innerHeight}');
    final line = web.document.createElementNS('http://www.w3.org/2000/svg', 'line');
    line
      ..setAttribute('x1', '$x1')
      ..setAttribute('y1', '$y1')
      ..setAttribute('x2', '$x2')
      ..setAttribute('y2', '$y2')
      ..setAttribute('pathLength', '1')
      ..setAttribute('stroke-dasharray', '1');
    svg.append(line);
    web.document.body!.append(svg);
    _wire = svg;
    try {
      final animation = svg.animate(
        {
              'opacity': [1, 1, 0],
              'offset': [0, .7, 1],
            }.jsify()!
            as JSObject,
        web.KeyframeAnimationOptions(duration: 750.toJS),
      );
      _animations[svg] = animation;
      _play(line, {
        'strokeDashoffset': ['1', '0'],
      }, 550);
      animation.onfinish = ((web.Event event) {
        _animations.remove(svg);
        animation.cancel();
        svg.remove();
        if (_wire == svg) _wire = null;
      }).toJS;
    } catch (_) {
      svg.remove();
      _wire = null;
    }
  }

  void _cancelAnimations() {
    for (final animation in _animations.values) {
      animation.cancel();
    }
    _animations.clear();
    _wire?.remove();
    _wire = null;
  }

  void dispose() {
    _disposed = true;
    _hero?.dispose();
    for (final effect in _portfolio) {
      effect.dispose();
    }
    _observer?.disconnect();
    _performanceObserver?.disconnect();
    for (final cleanup in _cleanup) {
      cleanup();
    }
    _cancelAnimations();
    if (_frame != null) web.window.cancelAnimationFrame(_frame!);
    _frame = null;
    _tasks.clear();
    _listeners.clear();
    for (final loop in _loops) {
      loop.classList.remove('motion-running');
    }
    web.document.documentElement?.classList.remove('motion-reduced');
  }
}

abstract class _CanvasMotion {
  _CanvasMotion(this.motion, this.container, this.selector);
  final MotionRuntime motion;
  final web.HTMLElement container;
  final String selector;
  late final web.HTMLCanvasElement canvas;
  web.CanvasRenderingContext2D? context;
  web.ResizeObserver? observer;
  void Function()? cancelFrame;
  double width = 0;
  double height = 0;
  double left = 0;
  double top = 0;

  void mountCanvas() {
    canvas = container.querySelector(selector)! as web.HTMLCanvasElement;
    try {
      context = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
      if (context == null) return;
      resize();
      observer = web.ResizeObserver(
        ((JSArray<web.ResizeObserverEntry> entries, web.ResizeObserver observer) => resize()).toJS,
      )..observe(container);
      motion.events.listen(web.window, 'scroll', (_) => cachePosition(), passive: true);
      container.classList.add('motion-ready');
    } catch (_) {
      context = null;
      container.classList.remove('motion-ready');
      observer?.disconnect();
    }
  }

  void cachePosition() {
    final rect = container.getBoundingClientRect();
    left = rect.left;
    top = rect.top;
  }

  void resize() {
    final rect = container.getBoundingClientRect();
    left = rect.left;
    top = rect.top;
    width = rect.width;
    height = rect.height;
    if (width <= 0 || height <= 0) return;
    resized();
    final dpr = web.window.devicePixelRatio.clamp(1.0, 2.0);
    canvas.width = (width * dpr).round();
    canvas.height = (height * dpr).round();
    context?.setTransform(dpr.toJS, 0, 0, dpr, 0, 0);
  }

  bool get running => context != null && width > 0 && motion.ambientAllowed && motion.isVisible(container);
  void resized() {}
  void sync();
  void frame(double timestamp);
  void start() => cancelFrame ??= motion.registerFrameTask(frame, background: true);
  void stop() {
    cancelFrame?.call();
    cancelFrame = null;
  }

  void dispose() {
    stop();
    observer?.disconnect();
    motion.removePolicyListener(sync);
    container.classList.remove('motion-ready');
  }
}

class _HeroMotion extends _CanvasMotion {
  _HeroMotion(MotionRuntime motion, web.HTMLElement container) : super(motion, container, '.hero-ink');
  late final List<web.HTMLElement> nodes;
  late final List<web.SVGElement> lines;
  late final web.SVGElement center;
  late final web.MediaQueryList finePointer;
  final Set<int> discovered = {};
  final Map<int, double> drawn = {};
  final List<(double, double, double)> trail = [];
  double phase = 0;
  double mouseX = -10000;
  double mouseY = -10000;
  final List<double> _dotOffsets = [];

  void mount() {
    nodes = childElements(container, '.hero-node').cast<web.HTMLElement>();
    lines = childElements(container, '.hero-connection').cast<web.SVGElement>();
    center = container.querySelector('.hero-center')! as web.SVGElement;
    finePointer = web.window.matchMedia('(pointer: fine)');
    mountCanvas();
    motion.events.listen(container, 'pointerleave', (_) {
      mouseX = mouseY = -10000;
    });
    motion.events.listen(container, 'pointermove', (event) {
      if (!running || !finePointer.matches || !event.isA<web.PointerEvent>()) return;
      final pointer = event as web.PointerEvent;
      mouseX = pointer.clientX - left;
      mouseY = pointer.clientY - top;
      trail.add((mouseX, mouseY, web.window.performance.now()));
      if (trail.length > 40) trail.removeAt(0);
    }, passive: true);
    for (var i = 0; i < nodes.length; i++) {
      void discover(web.Event event) {
        discovered.add(i);
        nodes[i].classList.add('discovered');
        lines[i].classList.add('active');
        if (!running) drawn[i] = 1;
      }

      motion.events.listen(nodes[i], 'pointerenter', discover);
      motion.events.listen(nodes[i], 'focus', discover);
      motion.events.listen(nodes[i], 'pointerdown', discover, passive: true);
    }
    sync();
  }

  @override
  void resized() {
    _dotOffsets
      ..clear()
      ..addAll(nodes.map((node) => node.getBoundingClientRect().height / 2 + 7));
  }

  @override
  void sync() {
    if (running) {
      start();
    } else {
      stop();
      trail.clear();
      context?.clearRect(0, 0, width, height);
      if (motion.reduced) {
        for (final index in discovered) {
          drawn[index] = 1;
        }
      }
      _positionNodes(static: true);
    }
  }

  void _positionNodes({bool static = false}) {
    final settled = static;
    setClass(container, 'coarse-pointer', !finePointer.matches);
    final at = phase;
    final amplitude = width < 380 ? 4.0 : 8.0;
    final cx = 240.0 + (settled ? 0 : math.sin(at * 1.7) * 6);
    final cy = 220.0 + (settled ? 0 : math.cos(at * 1.4) * 6);
    center
      ..setAttribute('cx', '$cx')
      ..setAttribute('cy', '$cy');
    container.style
      ..setProperty('--hero-center-x', '${cx / 480 * 100}%')
      ..setProperty('--hero-center-y', '${cy / 440 * 100}%');
    for (var i = 0; i < nodes.length; i++) {
      final angle = i * math.pi / 3 - math.pi / 2;
      final dx = settled ? 0.0 : math.cos(at * (1.2 + i % 3 * .25) + i * 1.1) * amplitude;
      final dy = settled ? 0.0 : math.sin(at * 1.1 + i * 1.1) * amplitude;
      nodes[i].style
        ..setProperty('--drift-x', '${finePointer.matches ? dx * width / 480 : 0}px')
        ..setProperty('--drift-y', '${finePointer.matches ? dy * height / 440 : 0}px');
      final x = 240 + math.cos(angle) * 162 + dx;
      final y = 220 + math.sin(angle) * 162 + dy + (static || height == 0 ? 0 : _dotOffsets[i] * 440 / height);
      final progress = drawn[i] ?? (discovered.contains(i) ? 1.0 : 0.0);
      lines[i]
        ..setAttribute('x1', '$cx')
        ..setAttribute('y1', '$cy')
        ..setAttribute('x2', '$x')
        ..setAttribute('y2', '$y');
      // Only discovered connections draw; neutral spokes remain understandable.
      if (discovered.contains(i)) {
        lines[i].setAttribute('pathLength', '1');
        lines[i].style
          ..setProperty('stroke-dasharray', '1')
          ..setProperty('stroke-dashoffset', '${1 - progress}');
      }
      if (context != null && !static) {
        final px = x * width / 480;
        final py = y * height / 440;
        final near = (1 - math.sqrt(math.pow(mouseX - px, 2) + math.pow(mouseY - py, 2)) / 100).clamp(0.0, 1.0);
        context!
          ..beginPath()
          ..arc(px, py, 3 + near * 2, 0, math.pi * 2)
          ..fillStyle = (near > .1 || discovered.contains(i) ? motion.accent : motion.foreground).toJS;
        context!.fill();
      }
    }
    setClass(container, 'connections-complete', discovered.length == 6);
  }

  @override
  void frame(double timestamp) {
    phase += motion.deltaSeconds * .72;
    final ctx = context!;
    ctx.clearRect(0, 0, width, height);
    trail.removeWhere((point) => timestamp - point.$3 > 600);
    for (var i = 1; i < trail.length; i++) {
      final a = trail[i - 1];
      final b = trail[i];
      final alpha = .45 * (1 - (timestamp - b.$3) / 600).clamp(0.0, 1.0);
      ctx
        ..globalAlpha = alpha
        ..strokeStyle = motion.accent.toJS
        ..lineWidth = 1.4
        ..beginPath()
        ..moveTo(a.$1, a.$2)
        ..lineTo(b.$1, b.$2)
        ..stroke();
    }
    ctx.globalAlpha = 1;
    for (final index in discovered) {
      drawn[index] = math.min(1.0, (drawn[index] ?? 0) + motion.deltaSeconds / .4);
    }
    _positionNodes();
  }
}

class _PortfolioMotion extends _CanvasMotion {
  _PortfolioMotion(MotionRuntime motion, web.HTMLElement container, this.seed)
    : super(motion, container, '.work-particles');
  final int seed;
  final List<(double, double, double, double, bool)> particles = [];
  bool active = false;
  double progress = 0;
  double phase = 0;

  void mount() {
    mountCanvas();
    final item = container.closest('.work-item')!;
    motion.events.listen(item, 'pointerenter', (_) => active = true);
    motion.events.listen(item, 'pointerleave', (_) => active = false);
    motion.events.listen(item, 'focus', (_) => active = true);
    motion.events.listen(item, 'blur', (_) => active = false);
    sync();
  }

  @override
  void resized() {
    final random = math.Random(seed);
    particles.clear();
    final cols = math.max(1, (width / 26).round());
    final rows = math.max(1, (height / 26).round());
    for (var row = 0; row < rows; row++) {
      for (var column = 0; column < cols; column++) {
        if (particles.length >= 500) return;
        final angle = random.nextDouble() * math.pi * 2;
        final distance = 50 + random.nextDouble() * 90;
        particles.add((
          (column + .5) * width / cols,
          (row + .5) * height / rows,
          math.cos(angle) * distance,
          math.sin(angle) * distance,
          random.nextDouble() < .14,
        ));
      }
    }
  }

  @override
  void sync() {
    if (running) {
      start();
    } else {
      stop();
      context?.clearRect(0, 0, width, height);
    }
  }

  @override
  void frame(double timestamp) {
    phase += motion.deltaSeconds;
    final desired = active ? 1.0 : 0.0;
    progress += (desired - progress) * (1 - math.exp(-motion.deltaSeconds * 9));
    final eased = progress * progress * (3 - 2 * progress);
    final ctx = context!;
    ctx.clearRect(0, 0, width, height);
    for (var i = 0; i < particles.length; i++) {
      final dot = particles[i];
      ctx
        ..globalAlpha = (1 - eased) * (dot.$5 ? .65 : .24)
        ..fillStyle = (dot.$5 ? motion.accent : motion.foreground).toJS
        ..beginPath()
        ..arc(
          dot.$1 + dot.$3 * eased,
          dot.$2 + dot.$4 * eased,
          (dot.$5 ? 2.0 : 1.3) + math.sin(phase * 1.4 + i) * .18,
          0,
          math.pi * 2,
        )
        ..fill();
    }
    ctx.globalAlpha = 1;
  }
}
