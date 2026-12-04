import { fadeStops } from "../fade";

describe("the header fade", () => {
  it("is solid under the status bar and eases out to nothing at the bottom", () => {
    const stops = fadeStops(200, 62);
    expect(stops[0]).toEqual([0, 1]);
    expect(stops[stops.length - 1]).toEqual([1, 0]);
    const offsets = stops.map(([offset]) => offset);
    expect([...offsets].sort((a, b) => a - b)).toEqual(offsets);
  });

  it("flattens out at the end, so its last step is too small to see", () => {
    const stops = fadeStops(200, 62);
    const [before, last] = stops.slice(-2);
    expect(before[1] - last[1]).toBeLessThan(0.001);
    expect(stops.length).toBeGreaterThan(30);
  });
});
