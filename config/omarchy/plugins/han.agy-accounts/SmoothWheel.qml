import QtQuick
import qs.Commons

// Browser-like kinetic touchpad fling and smooth mouse-wheel scrolling for Flickable.
WheelHandler {
  id: root

  required property var flickable
  property real wheelStep: Style.space(120)
  property real touchpadMultiplier: 3.8

  acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
  target: null

  property real glideVelocity: 0
  property real lastSwipeMs: 0
  property real targetY: 0
  property bool animatingWheel: false

  function maxY() {
    if (!root.flickable) return 0
    return root.flickable.originY + Math.max(0, root.flickable.contentHeight - root.flickable.height)
  }

  function clampY(y) {
    if (!root.flickable) return 0
    return Math.max(root.flickable.originY, Math.min(maxY(), y))
  }

  property FrameAnimation glideAnim: FrameAnimation {
    running: !Style.reduceMotion && (root.animatingWheel || Math.abs(root.glideVelocity) > 20)
    onTriggered: {
      if (!root.flickable || root.flickable.contentHeight <= root.flickable.height) {
        root.glideVelocity = 0
        root.animatingWheel = false
        return
      }
      var dt = Math.min(0.05, Math.max(0.004, frameTime))
      if (root.animatingWheel) {
        var diff = root.targetY - root.flickable.contentY
        if (Math.abs(diff) < 0.8) {
          root.flickable.contentY = root.clampY(root.targetY)
          root.animatingWheel = false
        } else {
          root.flickable.contentY = root.clampY(root.flickable.contentY + diff * Math.min(1, dt * 24))
        }
        return
      }
      // Begin coasting briefly after touchpad stream pauses (~30ms) so active finger drag stays 1:1.
      if (Date.now() - root.lastSwipeMs < 30) return
      var next = root.flickable.contentY - root.glideVelocity * dt
      var clamped = root.clampY(next)
      root.flickable.contentY = clamped
      if (clamped !== next) {
        root.glideVelocity = 0
      } else {
        root.glideVelocity *= Math.pow(0.003, dt)
      }
    }
  }

  onWheel: function(event) {
    if (!root.flickable || root.flickable.contentHeight <= root.flickable.height) {
      event.accepted = false
      return
    }
    var now = Date.now()
    if (event.pixelDelta && Math.abs(event.pixelDelta.y) > 0) {
      root.animatingWheel = false
      var dy = event.pixelDelta.y * root.touchpadMultiplier
      root.flickable.contentY = root.clampY(root.flickable.contentY - dy)
      if (!Style.reduceMotion) {
        var dt = Math.max(8, Math.min(60, now - root.lastSwipeMs))
        var instVel = (dy / dt) * 1000
        root.glideVelocity = Math.max(-3200, Math.min(3200, root.glideVelocity * 0.45 + instVel * 0.55))
      } else {
        root.glideVelocity = 0
      }
      root.lastSwipeMs = now
      event.accepted = true
      return
    }
    if (event.angleDelta && Math.abs(event.angleDelta.y) > 0) {
      root.glideVelocity = 0
      var stepDelta = (event.angleDelta.y / 120.0) * root.wheelStep
      if (Style.reduceMotion) {
        root.flickable.contentY = root.clampY(root.flickable.contentY - stepDelta)
      } else {
        var base = root.animatingWheel ? root.targetY : root.flickable.contentY
        root.targetY = root.clampY(base - stepDelta)
        root.animatingWheel = true
      }
      event.accepted = true
      return
    }
    event.accepted = false
  }
}
