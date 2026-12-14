// SPDX-License-Identifier: MIT
// The under-display fingerprint bright spot (Entry 48, F0778 §6): a white
// disk over the sensor at the panel's full backlight. The stock session gets
// its illumination from the panel's local-HBM dim layer, which this port has
// not implemented; the sensor is behind the panel, so without a lit spot the
// capture is too dark to enrol.
//
// Geometry: the panel is 1240x2772 at scale 2, so the compositor's logical
// size is 620x1386. The stock session's own touch log places the spot: the
// synaptics panel reports 0..19840 x 0..44352 (dmesg dts_max_x/dts_max_y) and
// the 19 enrol touches centre at (9149, 39487), i.e. (572, 2468) panel px and
// (286, 1234) logical px. The radius is 50 logical px (100 panel px, ~5.7 mm
// each way) so a finger that lands a few millimetres off still covers the
// sensor.
import QtQuick
import Quickshell
import Quickshell.Wayland

ShellRoot {
  PanelWindow {
    id: win
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "nord4-fp-spot"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    // No input: the whole screen's touches must reach the compositor and the
    // enrol loop's own clients.
    mask: Region {}

    property real spotX: 286
    property real spotY: 1234
    property real spotRadius: 50

    Rectangle {
      x: win.spotX - win.spotRadius
      y: win.spotY - win.spotRadius
      width: win.spotRadius * 2
      height: win.spotRadius * 2
      radius: win.spotRadius
      color: "white"
    }
  }
}
