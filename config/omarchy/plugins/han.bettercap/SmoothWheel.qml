import QtQuick
import qs.Commons

// Browser-like kinetic touchpad fling and smooth mouse-wheel scrolling for Flickable/ListView.
WheelHandler {
  id: root

  required property var flickable
  property real wheelStep: Style.space(108)
  property real touchpadMultiplier: 3.4
  property bool activeScroll: animatingWheel || Math.abs(glideVelocity) > 15
  signal scrolled()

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

  function stop() {
    root.glideVelocity = 0
    root.animatingWheel = false
    if (root.flickable) {
      root.targetY = root.flickable.contentY
    }
  }

  function scrollTo(y, instant) {
    if (!root.flickable) return
    root.glideVelocity = 0
    var clamped = root.clampY(y)
    if (instant || Style.reduceMotion) {
      root.animatingWheel = false
      root.targetY = clamped
      if (clamped !== root.flickable.contentY) {
        root.flickable.contentY = clamped
        root.scrolled()
      }
    } else {
      root.targetY = clamped
      root.animatingWheel = Math.abs(clamped - root.flickable.contentY) >= 0.8
    }
  }

  property FrameAnimation glideAnim: FrameAnimation {
    running: !Style.reduceMotion && root.flickable !== null && root.flickable.visible && (root.animatingWheel || Math.abs(root.glideVelocity) > 15)
    onTriggered: {
      if (!root.flickable || root.flickable.contentHeight <= root.flickable.height) {
        root.glideVelocity = 0
        root.animatingWheel = false
        return
      }
      var dt = Math.min(0.05, Math.max(0.004, frameTime))
      if (root.animatingWheel) {
        var clampedTarget = root.clampY(root.targetY)
        root.targetY = clampedTarget
        var diff = clampedTarget - root.flickable.contentY
        if (Math.abs(diff) < 0.7) {
          if (root.flickable.contentY !== clampedTarget) {
            root.flickable.contentY = clampedTarget
            root.scrolled()
          }
          root.animatingWheel = false
        } else {
          var nextWheelY = root.clampY(root.flickable.contentY + diff * Math.min(1, dt * 22))
          if (nextWheelY !== root.flickable.contentY) {
            root.flickable.contentY = nextWheelY
            root.scrolled()
          }
        }
        return
      }
      // Brief pause (~28ms) before coasting so active two-finger drags stay 1:1.
      if (Date.now() - root.lastSwipeMs < 28) return
      var next = root.flickable.contentY - root.glideVelocity * dt
      var clamped = root.clampY(next)
      if (clamped !== root.flickable.contentY) {
        root.flickable.contentY = clamped
        root.scrolled()
      }
      if (clamped !== next) {
        root.glideVelocity = 0
      } else {
        root.glideVelocity *= Math.pow(0.0025, dt)
        if (Math.abs(root.glideVelocity) <= 15) {
          root.glideVelocity = 0
        }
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
      // Ignore predominantly horizontal touchpad gestures.
      if (Math.abs(event.pixelDelta.x) > Math.abs(event.pixelDelta.y) * 1.35) {
        event.accepted = false
        return
      }
      root.animatingWheel = false
      var dy = event.pixelDelta.y * root.touchpadMultiplier
      var nextPadY = root.clampY(root.flickable.contentY - dy)
      var movedPad = nextPadY !== root.flickable.contentY
      if (movedPad) {
        root.flickable.contentY = nextPadY
        root.scrolled()
      }
      if (!Style.reduceMotion) {
        var gap = now - root.lastSwipeMs
        if (gap > 120) {
          // Fresh swipe gesture: drop stale momentum from previous flick.
          root.glideVelocity = 0
        }
        var dt = Math.max(8, Math.min(60, gap))
        var instVel = (dy / dt) * 1000
        root.glideVelocity = movedPad
          ? Math.max(-3200, Math.min(3200, root.glideVelocity * 0.42 + instVel * 0.58))
          : 0
      } else {
        root.glideVelocity = 0
      }
      root.lastSwipeMs = now
      event.accepted = true
      return
    }
    if (event.angleDelta && Math.abs(event.angleDelta.y) > 0) {
      if (Math.abs(event.angleDelta.x) > Math.abs(event.angleDelta.y) * 1.35) {
        event.accepted = false
        return
      }
      root.glideVelocity = 0
      var stepDelta = (event.angleDelta.y / 120.0) * root.wheelStep
      var base = root.animatingWheel ? root.targetY : root.flickable.contentY
      var nextTarget = root.clampY(base - stepDelta)
      if (Style.reduceMotion) {
        if (nextTarget !== root.flickable.contentY) {
          root.flickable.contentY = nextTarget
          root.scrolled()
        }
      } else {
        root.targetY = nextTarget
        root.animatingWheel = Math.abs(nextTarget - root.flickable.contentY) >= 0.7
      }
      event.accepted = true
      return
    }
    event.accepted = false
  }
}
