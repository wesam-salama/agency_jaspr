import 'package:agency_jaspr/runtime/process_progress.dart';
import 'package:test/test.dart';

void main() {
  double progress(double top, {double viewport = 1000, double height = 1800}) => processProgress(
    viewportHeight: viewport,
    timelineTop: top,
    timelineHeight: height,
  );

  test('clamps before the section, after its end, and for an empty timeline', () {
    expect(progress(900), 0);
    expect(progress(-2000), 1800);
    expect(progress(0, height: 0), 0);
    // The original first dot is active even when clamped to zero.
    expect(processStepActive(0, progress(900)), isTrue);
    expect(processStepActive(300, progress(900)), isFalse);
  });

  test('tracks the 70% viewport reference and the exact eight-pixel threshold', () {
    expect(progress(200), 500);
    expect(processStepActive(508, 500), isTrue);
    expect(processStepActive(509, 500), isFalse);
  });

  test('scrolling back retracts the line and deactivates previously passed dots', () {
    final offsets = [0.0, 300.0, 600.0, 900.0, 1200.0, 1500.0];
    final down = offsets.map((offset) => processStepActive(offset, progress(-250))).toList();
    final up = offsets.map((offset) => processStepActive(offset, progress(500))).toList();
    expect(down, [true, true, true, true, false, false]);
    expect(up, [true, false, false, false, false, false]);
  });

  test('recalculates from current viewport and timeline dimensions after layout changes', () {
    expect(progress(200), 500);
    expect(progress(200, viewport: 600), 220);
    expect(progress(-250, height: 800), 800);
    expect(progress(-250, height: 2000), 950);
  });

  test('step distance is 28% of the viewport, clamped between 180 and 260', () {
    expect(processStepScrollDistance(400), 180);
    expect(processStepScrollDistance(800), closeTo(224, 0.001));
    expect(processStepScrollDistance(2000), 260);
  });

  test('pin progress starts when the panel sticks, before the stage reaches the top', () {
    const stageTop = 1000.0;
    const stickyTop = 280.0;
    const travel = 1500.0;
    final pinStart = stageTop - stickyTop;

    expect(pinStart, lessThan(stageTop));
    expect(processPinProgress(scrollY: pinStart, pinStart: pinStart, verticalTravel: travel), 0);
    expect(processPinProgress(scrollY: pinStart - 40, pinStart: pinStart, verticalTravel: travel), 0);
    expect(processPinProgress(scrollY: stageTop, pinStart: pinStart, verticalTravel: travel), stickyTop / travel);
    expect(processPinProgress(scrollY: pinStart + travel, pinStart: pinStart, verticalTravel: travel), 1);
    expect(processPinProgress(scrollY: pinStart + travel + 80, pinStart: pinStart, verticalTravel: travel), 1);
    expect(processPinProgress(scrollY: stageTop, pinStart: pinStart, verticalTravel: 0), 1);
  });

  test('active step follows the nearest stop across the pin', () {
    expect(processActiveStep(progress: 0, stepCount: 6), 0);
    expect(processActiveStep(progress: 0.2, stepCount: 6), 1);
    expect(processActiveStep(progress: 1, stepCount: 6), 5);
    expect(processActiveStep(progress: 0.5, stepCount: 1), 0);
    expect(processActiveStep(progress: 0.4, stepCount: 0), 0);
  });

  test('settle step advances or rewinds on light directional touchpad swipes', () {
    // Tiny jitter below 12% of a step stays on the current step.
    expect(processSettleStep(progress: 0.02, stepCount: 6, anchorStep: 0), 0);
    // A light forward swipe (15% of a step = 0.03 progress across 5 intervals) advances.
    expect(processSettleStep(progress: 0.03, stepCount: 6, anchorStep: 0), 1);
    // A light backward swipe from step 3 rewinds to step 2.
    expect(processSettleStep(progress: 0.57, stepCount: 6, anchorStep: 3), 2);
    // Larger swipes settle on the nearest step reached.
    expect(processSettleStep(progress: 0.44, stepCount: 6, anchorStep: 0), 2);
    // Clamps cleanly at both ends.
    expect(processSettleStep(progress: 0.0, stepCount: 6, anchorStep: 0), 0);
    expect(processSettleStep(progress: 1.0, stepCount: 6, anchorStep: 5), 5);
    expect(processSettleStep(progress: 0.5, stepCount: 1, anchorStep: 0), 0);
  });
}
