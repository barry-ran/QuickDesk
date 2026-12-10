//go:build linux

// Linux input injection backend via xdotool (X11).
package host

import (
	"fmt"
	"os/exec"
	"strings"
	"sync"
)

type linuxInjector struct {
	mu      sync.Mutex
	display string
}

func platformInjector(display string) injectorBackend {
	if display == "" {
		display = ":0"
	}
	return &linuxInjector{display: display}
}

func (in *linuxInjector) xdotool(args ...string) error {
	in.mu.Lock()
	defer in.mu.Unlock()
	cmd := exec.Command("xdotool", args...)
	cmd.Env = append(cmd.Environ(), "DISPLAY="+in.display)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("xdotool %s: %v (%s)", strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return nil
}

func (in *linuxInjector) mouseMove(x, y int) error {
	return in.xdotool("mousemove", itoa(x), itoa(y))
}

func (in *linuxInjector) mouseButtonEvt(btn uint32, down bool) error {
	sym, ok := mouseButtonSym[btn]
	if !ok {
		return fmt.Errorf("unknown button %d", btn)
	}
	action := "mousedown"
	if !down {
		action = "mouseup"
	}
	return in.xdotool(action, sym)
}

func (in *linuxInjector) wheel(x, y int, delta int32) error {
	_ = in.mouseMove(x, y)
	// xdotool click 4 = wheel up, 5 = wheel down
	dir := 4
	if delta > 0 {
		dir = 5
	}
	return in.xdotool("click", itoa(dir))
}

func (in *linuxInjector) keyEvt(usage uint32, down bool) error {
	sym, ok := usbToXsym[usage]
	if !ok {
		return fmt.Errorf("no keysym for usb usage 0x%02x", usage)
	}
	action := "keydown"
	if !down {
		action = "keyup"
	}
	return in.xdotool(action, sym)
}

func (in *linuxInjector) textEvt(text string) error {
	return in.xdotool("type", "--clearmodifiers", text)
}

func (in *linuxInjector) isShiftDown() bool { return false }

func itoa(v int) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	var b [12]byte
	i := len(b)
	for v > 0 {
		i--
		b[i] = byte('0' + v%10)
		v /= 10
	}
	if neg {
		i--
		b[i] = '-'
	}
	return string(b[i:])
}
