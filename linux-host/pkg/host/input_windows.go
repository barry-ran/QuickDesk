//go:build windows

// Windows input injection via SendInput (golang.org/x/sys/windows). Same
// protobuf decode as the xdotool path (input.go); only the injection
// backend differs.
//
// Win32 layout notes: INPUT is { DWORD type; union { MOUSEINPUT; KEYBDINPUT;
// HARDWAREINPUT } }. MOUSEINPUT is the largest member; on x64 it is 40 bytes
// (dx/dy/mouseData/time = 16 bytes + 4 padding + uintptr extraInfo = 8 →
// 32, plus the union's 8-byte alignment headroom). We model the full INPUT
// as type + explicit union-alignment padding + a byte array for the union,
// then copy each member struct in — guaranteeing the exact layout SendInput
// expects.
package host

import (
	"fmt"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	inputMouse    = 0
	inputKeyboard = 1

	mouseeventMove      = 0x0001
	mouseeventLeftDown  = 0x0002
	mouseeventLeftUp    = 0x0004
	mouseeventRightDown = 0x0008
	mouseeventRightUp   = 0x0010
	mouseeventMidDown   = 0x0020
	mouseeventMidUp     = 0x0040
	mouseeventWheel     = 0x0800
	mouseeventAbsolute  = 0x8000

	keyeventkeyup    = 0x0002
	keyeventUnicode  = 0x0004
	keyeventExtended = 0x0001
)

// mouseInputData models MOUSEINPUT (x64: 32 bytes).
type mouseInputData struct {
	Dx        int32
	Dy        int32
	MouseData uint32
	Flags     uint32
	Time      uint32
	ExtraInfo uint32
}

// kbdInputData models KEYBDINPUT (x64: 24 bytes).
type kbdInputData struct {
	Vk        uint16
	Scan      uint16
	Flags     uint32
	Time      uint32
	ExtraInfo uint32
	_         uint32
}

// winInput models the full INPUT struct: type + union-alignment padding +
// union storage sized to the largest member (MOUSEINPUT, 32 bytes).
type winInput struct {
	Type uint32
	_    uint32   // union alignment padding (x64)
	U    [32]byte // union storage: max(MOUSEINPUT)=32
}

var (
	user32               = windows.NewLazyDLL("user32.dll")
	procSendInput        = user32.NewProc("SendInput")
	procGetSystemMetrics = user32.NewProc("GetSystemMetrics")
	procMapVirtualKey    = user32.NewProc("MapVirtualKeyW")
	procGetAsyncKeyState = user32.NewProc("GetAsyncKeyState")
)

const (
	smXvirtualScreen  = 76
	smYvirtualScreen  = 77
	smCxvirtualScreen = 78
	smCyvirtualScreen = 79
)

func marshalMouse(m mouseInputData) winInput {
	var in winInput
	in.Type = inputMouse
	copy(in.U[:], (*(*[unsafe.Sizeof(m)]byte)(unsafe.Pointer(&m)))[:])
	return in
}

func marshalKbd(k kbdInputData) winInput {
	var in winInput
	in.Type = inputKeyboard
	copy(in.U[:], (*(*[unsafe.Sizeof(k)]byte)(unsafe.Pointer(&k)))[:])
	return in
}

func sendInput(items ...winInput) error {
	total := len(items)
	if total == 0 {
		return nil
	}
	r1, _, err := procSendInput.Call(
		uintptr(total),
		uintptr(unsafe.Pointer(&items[0])),
		unsafe.Sizeof(items[0]),
	)
	if r1 != uintptr(total) {
		return fmt.Errorf("SendInput: %v (sent %d/%d)", err, r1, total)
	}
	return nil
}

func screenMetrics() (x, y, w, h int32) {
	g := func(i int) int32 {
		r, _, _ := procGetSystemMetrics.Call(uintptr(i))
		return int32(r)
	}
	return g(smXvirtualScreen), g(smYvirtualScreen), g(smCxvirtualScreen), g(smCyvirtualScreen)
}

// winInjector is the Windows Injector backend.
type winInjector struct {
	mu sync.Mutex
}

func platformInjector(display string) injectorBackend { return &winInjector{} }

func (w *winInjector) mouseMove(x, y int) error {
	sx, sy, sw, sh := screenMetrics()
	if sw == 0 || sh == 0 {
		return fmt.Errorf("no virtual screen")
	}
	ax := int32((int64(int32(x)-sx) * 65535) / int64(sw))
	ay := int32((int64(int32(y)-sy) * 65535) / int64(sh))
	return sendInput(marshalMouse(mouseInputData{Dx: ax, Dy: ay, Flags: mouseeventMove | mouseeventAbsolute}))
}

var winMouseButton = map[uint32]uint32{
	1: mouseeventLeftDown,
	3: mouseeventRightDown,
	2: mouseeventMidDown,
}

func (w *winInjector) mouseButtonEvt(btn uint32, down bool) error {
	flag, ok := winMouseButton[btn]
	if !ok {
		return fmt.Errorf("unknown button %d", btn)
	}
	if !down {
		flag *= 2 // up flag is the down flag << 1
	}
	return sendInput(marshalMouse(mouseInputData{Flags: flag}))
}

func (w *winInjector) wheel(x, y int, delta int32) error {
	return sendInput(marshalMouse(mouseInputData{MouseData: uint32(delta), Flags: mouseeventWheel}))
}

// usbUsageToVK maps USB HID keyboard usage (page 0x07) to a Windows VK code.
var usbUsageToVK = map[uint32]uint16{
	0x04: 'A', 0x05: 'B', 0x06: 'C', 0x07: 'D', 0x08: 'E', 0x09: 'F',
	0x0a: 'G', 0x0b: 'H', 0x0c: 'I', 0x0d: 'J', 0x0e: 'K', 0x0f: 'L',
	0x10: 'M', 0x11: 'N', 0x12: 'O', 0x13: 'P', 0x14: 'Q', 0x15: 'R',
	0x16: 'S', 0x17: 'T', 0x18: 'U', 0x19: 'V', 0x1a: 'W', 0x1b: 'X',
	0x1c: 'Y', 0x1d: 'Z',
	0x1e: '1', 0x1f: '2', 0x20: '3', 0x21: '4', 0x22: '5',
	0x23: '6', 0x24: '7', 0x25: '8', 0x26: '9', 0x27: '0',
	0x28: 0x0D, 0x29: 0x1B, 0x2a: 0x08, 0x2b: 0x09, 0x2c: 0x20,
	0x2d: 0xBD, 0x2e: 0xBB, 0x2f: 0xDB, 0x30: 0xDD, 0x33: 0xBA,
	0x34: 0xDE, 0x35: 0xC0, 0x36: 0xBC, 0x37: 0xBE, 0x38: 0xBF,
	0x39: 0x14,
	0x3a: 0x70, 0x3b: 0x71, 0x3c: 0x72, 0x3d: 0x73, 0x3e: 0x74, 0x3f: 0x75,
	0x40: 0x76, 0x41: 0x77, 0x42: 0x78, 0x43: 0x79, 0x44: 0x7A, 0x45: 0x7B,
	0x4c: 0x2E, 0x4a: 0x24, 0x4d: 0x23, 0x4b: 0x21, 0x4e: 0x22,
	0x4f: 0x27, 0x50: 0x25, 0x51: 0x28, 0x52: 0x26,
	0xe0: 0x11, 0xe1: 0xA0, 0xe2: 0x12, 0xe3: 0x5B,
	0xe4: 0x11, 0xe5: 0xA1, 0xe6: 0x12, 0xe7: 0x5C,
}

// extendedVK marks VKs that require KEYEVENTF_EXTENDEDKEY.
var extendedVK = map[uint16]bool{
	0x25: true, 0x26: true, 0x27: true, 0x28: true, // arrows
	0x21: true, 0x22: true, 0x23: true, 0x24: true, // pgup/pgdn/home/end
	0x2E: true, // delete
	0x5B: true, 0x5C: true, // win keys
	0x11: true, // ctrl (R side comes as usage e4 with extended flag)
}

func (w *winInjector) keyEvt(usage uint32, down bool) error {
	vk, ok := usbUsageToVK[usage]
	if !ok {
		return fmt.Errorf("no VK for usb usage 0x%02x", usage)
	}
	scan := uint16(0)
	if r, _, _ := procMapVirtualKey.Call(uintptr(vk), 0); r != 0 {
		scan = uint16(r)
	}
	var flags uint32
	if !down {
		flags |= keyeventkeyup
	}
	// Right-side ctrl/alt and nav keys need the extended flag.
	if usage == 0xe4 || usage == 0xe6 || extendedVK[vk] {
		flags |= keyeventExtended
	}
	return sendInput(marshalKbd(kbdInputData{Vk: vk, Scan: scan, Flags: flags}))
}

func (w *winInjector) textEvt(text string) error {
	// Unicode injection: each rune via KEYEVENTF_UNICODE up+down.
	for _, r := range text {
		if err := sendInput(marshalKbd(kbdInputData{Scan: uint16(r), Flags: keyeventUnicode})); err != nil {
			return err
		}
		if err := sendInput(marshalKbd(kbdInputData{Scan: uint16(r), Flags: keyeventUnicode | keyeventkeyup})); err != nil {
			return err
		}
	}
	return nil
}

func (w *winInjector) isShiftDown() bool {
	r, _, _ := procGetAsyncKeyState.Call(0x10)
	return r&0x8000 != 0
}
