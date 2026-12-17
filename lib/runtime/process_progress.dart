/// The reference timeline follows a point 70% down the viewport.
double processProgress({required double viewportHeight, required double timelineTop, required double timelineHeight}) =>
    (viewportHeight * .7 - timelineTop).clamp(0.0, timelineHeight);

bool processStepActive(double rowOffset, double progress) => rowOffset <= progress + 8;

/// Scroll distance for one sticky process step: responsive to touchpad gestures.
double processStepScrollDistance(double viewportHeight) => (viewportHeight * .28).clamp(180.0, 260.0);

/// Progress through the sticky pin. Zero when the panel first sticks.
double processPinProgress({required double scrollY, required double pinStart, required double verticalTravel}) {
  if (verticalTravel <= 0) return 1;
  return ((scrollY - pinStart) / verticalTravel).clamp(0.0, 1.0);
}

/// Nearest process step for a pin progress in `0...1`.
int processActiveStep({required double progress, required int stepCount}) {
  if (stepCount <= 1) return 0;
  return (progress * (stepCount - 1)).round().clamp(0, stepCount - 1);
}

/// Target step when settling from [anchorStep] at pin [progress] (`0...1`).
///
/// Uses a directional intent threshold so light touchpad swipes advance or
/// rewind one step instead of snapping back to [anchorStep].
int processSettleStep({
  required double progress,
  required int stepCount,
  required int anchorStep,
  double advanceThreshold = 0.12,
}) {
  if (stepCount <= 1) return 0;
  final boundedAnchor = anchorStep.clamp(0, stepCount - 1);
  final exact = progress.clamp(0.0, 1.0) * (stepCount - 1);
  final nearest = exact.round().clamp(0, stepCount - 1);
  if (nearest != boundedAnchor) return nearest;
  final delta = exact - boundedAnchor;
  if (delta >= advanceThreshold) return (boundedAnchor + 1).clamp(0, stepCount - 1);
  if (delta <= -advanceThreshold) return (boundedAnchor - 1).clamp(0, stepCount - 1);
  return boundedAnchor;
}
