import HostKit

/// arc-cua's rules for combining OCR with accessibility (`macos_hybrid.py`).
public enum OCRMerge {
    /// One element per region: of readings overlapping by IoU 0.55 or more, the most confident is kept.
    /// The result is ordered by confidence, as arc-cua's is.
    public static func dedupe(_ elements: [Element]) -> [Element] {
        var kept: [Element] = []
        let ordered = elements.enumerated().sorted { a, b in
            let (ca, cb) = (confidence(a.element), confidence(b.element))
            return ca != cb ? ca > cb : a.offset < b.offset
        }.map(\.element)
        for candidate in ordered {
            guard let bounds = candidate.bounds else { continue }
            if kept.contains(where: { $0.bounds.map { iou(bounds, $0) >= 0.55 } ?? false }) { continue }
            kept.append(candidate)
        }
        return kept
    }

    /// OCR text an actionable accessibility element already offers, centered inside it, is dropped: the
    /// accessibility element has stronger semantics, and one control should not have two ids. Names match by
    /// containment (OCR often reads a truncated label); values only when the OCR text covers most of the
    /// value, so one line of a document stays targetable.
    public static func dropSeenByAccessibility(_ ocr: [Element], accessibility: [Element]) -> [Element] {
        let labelled: [(Rect, String, String)] = accessibility.compactMap { element in
            guard element.visible, !element.actions.isEmpty, let bounds = element.bounds else { return nil }
            return (bounds, OCRText.normalized(element.name), element.value?.stringValue.map(OCRText.normalized) ?? "")
        }
        return ocr.filter { element in
            let text = OCRText.normalized(element.name)
            guard let bounds = element.bounds, text.count >= 3 else { return true }
            let center = bounds.center
            return !labelled.contains { area, name, value in
                (name.contains(text) || (value.contains(text) && 2 * text.count >= value.count)) && contains(area, center)
            }
        }
    }

    static func iou(_ a: Rect, _ b: Rect) -> Double {
        let width = max(0, min(a.maxX, b.maxX) - max(a.x, b.x))
        let height = max(0, min(a.maxY, b.maxY) - max(a.y, b.y))
        let intersection = width * height
        guard intersection > 0 else { return 0 }
        let union = a.width * a.height + b.width * b.height - intersection
        return union > 0 ? intersection / union : 0
    }

    /// Inclusive on every edge, as arc-cua's `_bounds_contains_point`.
    static func contains(_ rect: Rect, _ point: Point) -> Bool {
        point.x >= rect.x && point.x <= rect.maxX && point.y >= rect.y && point.y <= rect.maxY
    }

    private static func confidence(_ element: Element) -> Double {
        element.metadata["confidence"]?.doubleValue ?? 0
    }
}
