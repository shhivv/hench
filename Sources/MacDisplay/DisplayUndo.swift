import HostKit

/// Runs the ledger undos MacDisplay's changes carry, for the engine's cleanup.
public enum DisplayUndo {
    /// Performs `undo` when it is one of MacDisplay's (`.unpark`, `.moveWindow`, `.minimizeWindow`, or a
    /// `WindowGeometry` custom kind); false when it belongs to another module.
    public static func perform(_ undo: LedgerEntry.Undo, parking: WindowParking = .shared) throws -> Bool {
        if parking.undo(undo) { return true }
        return try WindowGeometry().undo(undo)
    }
}
