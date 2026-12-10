package host

// Input injection: decode Chromium remoting EventMessage protobufs from the
// `event` DataChannel and inject via xdotool (X11). Field numbers per
// WebClient js/protocol/protobuf-messages.js:
//   EventMessage: 1=timestamp(varint), 3=KeyEvent, 4=MouseEvent, 5=TextEvent
//   KeyEvent:     2=pressed(bool), 3=usbKeycode(varint), 4=lockStates,
//                 5=capsLockState, 6=numLockState
//   MouseEvent:   1=x(sint), 2=y(sint), 5=button(enum 1..5),
//                 6=buttonDown(bool), 7/8=wheelDeltaX/Y(float),
//                 9/10=wheelTicksX/Y(float)
//   TextEvent:    1=text(string)

import (
	"encoding/binary"
	"math"
)

// --- Minimal protobuf wire decoding ---

type pbField struct {
	num  int
	wire int
	// value slots
	varint uint64
	bytes  []byte
}

func parseProtoFields(data []byte) []pbField {
	var out []pbField
	i := 0
	for i < len(data) {
		key, n := binary.Uvarint(data[i:])
		if n <= 0 {
			return out
		}
		i += n
		num := int(key >> 3)
		wire := int(key & 7)
		f := pbField{num: num, wire: wire}
		switch wire {
		case 0: // varint
			v, n := binary.Uvarint(data[i:])
			if n <= 0 {
				return out
			}
			i += n
			f.varint = v
		case 1: // 64-bit
			if i+8 > len(data) {
				return out
			}
			f.varint = binary.LittleEndian.Uint64(data[i:])
			i += 8
		case 2: // length-delimited
			l, n := binary.Uvarint(data[i:])
			if n <= 0 || i+n+int(l) > len(data) {
				return out
			}
			i += n
			f.bytes = data[i : i+int(l)]
			i += int(l)
		case 5: // 32-bit
			if i+4 > len(data) {
				return out
			}
			f.varint = uint64(binary.LittleEndian.Uint32(data[i:]))
			i += 4
		default:
			return out // unsupported (groups), stop
		}
		out = append(out, f)
	}
	return out
}

func fieldByNum(fields []pbField, num int) *pbField {
	for idx := range fields {
		if fields[idx].num == num {
			return &fields[idx]
		}
	}
	return nil
}

// --- USB keycode → X keysym mapping ---
// usbKeycode = (USB_USAGE_PAGE << 16) | usage (0x07 page = keyboard).
// Mapping covers the common set; full table lands with production.

var usbToXsym = map[uint32]string{
	0x04: "a", 0x05: "b", 0x06: "c", 0x07: "d", 0x08: "e", 0x09: "f",
	0x0a: "g", 0x0b: "h", 0x0c: "i", 0x0d: "j", 0x0e: "k", 0x0f: "l",
	0x10: "m", 0x11: "n", 0x12: "o", 0x13: "p", 0x14: "q", 0x15: "r",
	0x16: "s", 0x17: "t", 0x18: "u", 0x19: "v", 0x1a: "w", 0x1b: "x",
	0x1c: "y", 0x1d: "z",
	0x1e: "1", 0x1f: "2", 0x20: "3", 0x21: "4", 0x22: "5",
	0x23: "6", 0x24: "7", 0x25: "8", 0x26: "9", 0x27: "0",
	0x28: "Return", 0x29: "Escape", 0x2a: "BackSpace", 0x2b: "Tab",
	0x2c: "space", 0x2d: "minus", 0x2e: "equal", 0x2f: "bracketleft",
	0x30: "bracketright", 0x31: "backslash", 0x33: "semicolon",
	0x34: "apostrophe", 0x35: "grave", 0x36: "comma", 0x37: "period",
	0x38: "slash", 0x39: "Caps_Lock",
	0x3a: "F1", 0x3b: "F2", 0x3c: "F3", 0x3d: "F4", 0x3e: "F5", 0x3f: "F6",
	0x40: "F7", 0x41: "F8", 0x42: "F9", 0x43: "F10", 0x44: "F11", 0x45: "F12",
	0x4c: "Delete", 0x4a: "Home", 0x4d: "End", 0x4b: "Page_Up", 0x4e: "Page_Down",
	0x4f: "Right", 0x50: "Left", 0x51: "Down", 0x52: "Up",
	0xe0: "Control_L", 0xe1: "Shift_L", 0xe2: "Alt_L", 0xe3: "Super_L",
	0xe4: "Control_R", 0xe5: "Shift_R", 0xe6: "Alt_R", 0xe7: "Super_R",
}

var mouseButtonSym = map[uint32]string{
	1: "1", 2: "3", 3: "2", 4: "8", 5: "9", // left/right/middle/back/fwd
}

// injectorBackend abstracts per-platform input injection. Implemented by
// linuxInjector (xdotool, input_linux.go) and winInjector (SendInput,
// input_windows.go).
type injectorBackend interface {
	mouseMove(x, y int) error
	mouseButtonEvt(btn uint32, down bool) error
	wheel(x, y int, delta int32) error
	keyEvt(usage uint32, down bool) error
	textEvt(text string) error
	isShiftDown() bool
}

// Injector serializes protobuf-decoded input events into the platform
// backend (xdotool on Linux, SendInput on Windows).
type Injector struct {
	backend injectorBackend
}

func NewInjector(display string) *Injector {
	return &Injector{backend: platformInjector(display)}
}

// HandleEventMessage decodes one EventMessage and injects it.
func (in *Injector) HandleEventMessage(data []byte) error {
	fields := parseProtoFields(data)
	if kf := fieldByNum(fields, 3); kf != nil && kf.wire == 2 {
		return in.handleKeyEvent(parseProtoFields(kf.bytes))
	}
	if mf := fieldByNum(fields, 4); mf != nil && mf.wire == 2 {
		return in.handleMouseEvent(parseProtoFields(mf.bytes))
	}
	if tf := fieldByNum(fields, 5); tf != nil && tf.wire == 2 {
		return in.handleTextEvent(tf.bytes)
	}
	return nil // timestamp-only or unknown; ignore
}

func (in *Injector) handleKeyEvent(f []pbField) error {
	pressedF := fieldByNum(f, 2)
	codeF := fieldByNum(f, 3)
	if codeF == nil {
		return nil
	}
	usb := uint32(codeF.varint)
	usage := usb & 0xFFFF // low 16 bits = usage id (page 0x07 keyboard)
	if usb>>16 != 0x07 && usb > 0xFFFF {
		return nil // non-keyboard page
	}
	if usage < 4 { // 0..3 are error/rollover
		return nil
	}
	down := pressedF == nil || pressedF.varint == 1 // Chromium sends pressed explicitly; default down
	return in.backend.keyEvt(usage, down)
}

func (in *Injector) handleMouseEvent(f []pbField) error {
	if xf := fieldByNum(f, 1); xf != nil && xf.wire == 0 {
		if yf := fieldByNum(f, 2); yf != nil && yf.wire == 0 {
			// x/y are sint (zigzag) per proto, but Chromium sends plain int32
			// via varint for non-negative screen coords.
			x, y := int(xf.varint), int(yf.varint)
			if err := in.backend.mouseMove(x, y); err != nil {
				return err
			}
		}
	}
	if bf := fieldByNum(f, 5); bf != nil {
		btn := uint32(bf.varint)
		downF := fieldByNum(f, 6)
		down := downF != nil && downF.varint == 1
		return in.backend.mouseButtonEvt(btn, down)
	}
	// wheel: fields 7/8 are float deltas; 9/10 tick counts (integer clicks)
	if tickX := fieldByNum(f, 9); tickX != nil && tickX.wire == 1 {
		if v := math.Float64frombits(tickX.varint); v != 0 {
			_ = in.backend.wheel(0, 0, int32(v))
		}
	}
	if tickY := fieldByNum(f, 10); tickY != nil && tickY.wire == 1 {
		if v := math.Float64frombits(tickY.varint); v != 0 {
			_ = in.backend.wheel(0, 0, int32(v))
		}
	}
	return nil
}

func (in *Injector) handleTextEvent(data []byte) error {
	fields := parseProtoFields(data)
	tf := fieldByNum(fields, 1)
	if tf == nil || tf.wire != 2 {
		return nil
	}
	return in.backend.textEvt(string(tf.bytes))
}
