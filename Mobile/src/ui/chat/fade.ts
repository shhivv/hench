/**
 * The header's fade, as [offset, opacity] stops: solid under the status bar and a little below it, then easing out to
 * nothing at the bottom, so there is no edge to see. Smootherstep, which flattens out at both ends (no change in
 * slope to catch the eye where it starts or stops), in enough stops that the straight lines between them don't show
 * as bands on a bright bubble.
 */
export function fadeStops(
  height: number,
  statusBar: number,
): [number, number][] {
  if (height <= 0)
    return [
      [0, 1],
      [1, 0],
    ];
  const solid = Math.min(0.9, (statusBar + 8) / height);
  const steps = 32;
  const stops: [number, number][] = [[0, 1]];
  for (let i = 0; i <= steps; i += 1) {
    const t = i / steps;
    const eased = t * t * t * (t * (6 * t - 15) + 10);
    stops.push([solid + (1 - solid) * t, 1 - eased]);
  }
  return stops;
}
