// MacDisplay: the private virtual display, parking of minimized and hidden windows on it, window capture with
// ScreenCaptureKit, Vision OCR and window geometry through accessibility. A port of arc-cua's
// macos_parking.py and macos_ocr.py, plus the screenshot and settle-thumbnail parts of its driver.
import HostKit

let log = HostLog.logger("display")
