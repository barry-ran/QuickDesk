/// Coalesce native per-pointer updates before classifying two-finger intent.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';

import 'touch_input.dart';
import '../protocol/proto/protobuf_messages.dart';

class TouchPointerRouter {
  final TouchInputController controller;
  final Map<int, Offset> _positions = {};
  int? _frame;
  int? _mousePointer;
  int _held = 0;
  static const _buttons = {
    kPrimaryMouseButton: MouseButton.left,
    kSecondaryMouseButton: MouseButton.right,
    kMiddleMouseButton: MouseButton.middle,
    kBackMouseButton: MouseButton.back,
    kForwardMouseButton: MouseButton.forward,
  };

  TouchPointerRouter(this.controller);

  bool _placeMouse(Offset position) {
    final point = controller.displayPoint(position);
    if (point == null) return false;
    controller.cursorX = point.dx;
    controller.cursorY = point.dy;
    controller.onCursorMoved?.call();
    return true;
  }

  void _sendMouse({MouseButton? button, bool? down, Offset? wheel}) {
    controller.dcHandler.sendMouseEvent(MouseEventMsg(
      x: controller.cursorX.round() + controller.remoteOriginX,
      y: controller.cursorY.round() + controller.remoteOriginY,
      button: button?.value,
      buttonDown: down,
      wheelDeltaX: wheel?.dx,
      wheelDeltaY: wheel == null ? null : -wheel.dy,
    ));
  }

  void _syncButtons(int next) {
    for (final button in _buttons.entries) {
      if (((next ^ _held) & button.key) != 0) {
        _sendMouse(button: button.value, down: next & button.key != 0);
      }
    }
    _held = next;
  }

  void hover(PointerHoverEvent event) {
    if (event.kind == PointerDeviceKind.mouse &&
        _mousePointer == null && _positions.isEmpty &&
        _placeMouse(event.localPosition)) {
      _sendMouse();
    }
  }

  void signal(PointerSignalEvent event) {
    if (event is PointerScrollEvent &&
        _positions.isEmpty && _placeMouse(event.localPosition)) {
      _sendMouse(wheel: event.scrollDelta);
    }
  }

  void down(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.mouse) {
      cancel();
      if (!_placeMouse(event.localPosition)) return;
      _mousePointer = event.pointer;
      _syncButtons(event.buttons);
      return;
    }
    if (_mousePointer != null || _positions.isEmpty &&
        controller.displayPoint(event.localPosition) == null) {
      return;
    }
    _positions[event.pointer] = event.localPosition;
    controller.onPointerDown(
      PointerDownEvent(pointer: event.pointer, position: event.localPosition),
      _positions.length,
    );
    if (_positions.length == 2) {
      final p = _positions.values.toList();
      controller.onTwoFingerStart(
        twoFingerCenterOf(p[0], p[1]),
        twoFingerDistance(p[0], p[1]),
      );
    }
  }

  void move(PointerMoveEvent event) {
    if (event.pointer == _mousePointer) {
      if (!_placeMouse(event.localPosition)) {
        cancel();
        return;
      }
      _syncButtons(event.buttons);
      _sendMouse();
      return;
    }
    if (!_positions.containsKey(event.pointer)) return;
    _positions[event.pointer] = event.localPosition;
    if (_positions.length == 2) {
      _frame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
        _frame = null;
        _sendPair();
      });
    } else {
      controller.onPointerMove(
        PointerMoveEvent(pointer: event.pointer, position: event.localPosition),
        _positions.length,
      );
    }
  }

  void _sendPair() {
    if (_positions.length != 2) return;
    final p = _positions.values.toList();
    controller.onPointerMove(
      PointerMoveEvent(position: p[0]),
      2,
      twoFingerCenter: twoFingerCenterOf(p[0], p[1]),
      twoFingerDistance: twoFingerDistance(p[0], p[1]),
    );
  }

  void up(PointerUpEvent event) {
    if (event.pointer == _mousePointer) {
      _placeMouse(event.localPosition);
      _syncButtons(0);
      _mousePointer = null;
      return;
    }
    if (!_positions.containsKey(event.pointer)) return;
    if (_frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_frame!);
      _frame = null;
      _sendPair();
    }
    _positions.remove(event.pointer);
    controller.onPointerUp(
      event,
      _positions.length,
      remainingPosition: _positions.length == 1
          ? _positions.values.first
          : null,
    );
  }

  void cancelPointer(PointerCancelEvent event) {
    if (event.pointer == _mousePointer) {
      cancel();
      return;
    }
    if (!_positions.containsKey(event.pointer)) return;
    if (_frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_frame!);
    }
    _frame = null;
    _positions.remove(event.pointer);
    controller.onPointerCancel(_positions.length);
  }

  void cancel() {
    _syncButtons(0);
    _mousePointer = null;
    if (_frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_frame!);
    }
    _frame = null;
    _positions.clear();
    controller.onPointerCancel(0);
  }
}
