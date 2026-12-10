package host

// Screen capture via ffmpeg x11grab → libvpx VP8 → RTP over UDP loopback →
// pion outgoing track. ffmpeg handles capture and encoding; we receive its
// RTP packets on a loopback UDP socket (exact packet framing and timestamps
// preserved) and forward them into the pion track with a fixed SSRC.
//
// Requires: ffmpeg on the host, X11 session on DISPLAY=:0.

import (
	"runtime"
	"context"
	"fmt"
	"log"
	"net"
	"os/exec"
	"strings"
	"sync"
	"time"

	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
)

// ScreenCapture runs one ffmpeg process per session and forwards its RTP
// packets to the given video track.
type ScreenCapture struct {
	display string

	mu     sync.Mutex
	cmd    *exec.Cmd
	cancel context.CancelFunc
	conn   *net.UDPConn
	track  *webrtc.TrackLocalStaticRTP
}

func NewScreenCapture(display string) *ScreenCapture {
	if display == "" {
		display = ":0"
	}
	return &ScreenCapture{display: display}
}

// probeGeometry asks the platform for the screen size.
//   Linux: xdotool getdisplaygeometry on the X display.
//   Windows: ffmpeg gdigrab auto-detects the primary monitor, so the probe
//   only supplies a sane fallback.
func probeGeometry(display string) (w, h string) {
	if runtime.GOOS == "windows" {
		return "1920", "1080"
	}
	out, err := exec.Command("sh", "-c",
		fmt.Sprintf("DISPLAY=%s xdotool getdisplaygeometry 2>/dev/null", display)).Output()
	if err != nil {
		return "1280", "720" // PoC fallback
	}
	parts := strings.Split(strings.TrimSpace(string(out)), " ")
	if len(parts) == 2 {
		return parts[0], parts[1]
	}
	return "1280", "720"
}

// captureArgs returns the ffmpeg input args for the current platform:
//   Linux:  -f x11grab -video_size WxH -i :0
//   Windows: -f gdigrab -framerate 15 -i desktop (primary monitor)
func captureArgs(display string) (inputArgs []string, w, h string) {
	w, h = probeGeometry(display)
	if runtime.GOOS == "windows" {
		return []string{"-f", "gdigrab", "-framerate", "15", "-i", "desktop"}, w, h
	}
	return []string{"-f", "x11grab", "-framerate", "15", "-video_size", w + "x" + h, "-i", display}, w, h
}

// Start launches ffmpeg (RTP → UDP loopback) and pumps packets into track
// until Stop.
func (s *ScreenCapture) Start(track *webrtc.TrackLocalStaticRTP) error {
	s.mu.Lock()
	if s.cmd != nil {
		s.mu.Unlock()
		return fmt.Errorf("capture already running")
	}

	// Bind our receive port first so ffmpeg can send to it.
	listenAddr, err := net.ResolveUDPAddr("udp", "127.0.0.1:0")
	if err != nil {
		s.mu.Unlock()
		return err
	}
	conn, err := net.ListenUDP("udp", listenAddr)
	if err != nil {
		s.mu.Unlock()
		return fmt.Errorf("bind udp: %w", err)
	}
	sendPort := conn.LocalAddr().(*net.UDPAddr).Port

	// ffmpeg's RTP muxer needs a destination; point it back at our port.
	// (rtp:// works for output: it sends RTP to the given address.)
	inputArgs, w, h := captureArgs(s.display)
	ctx, cancel := context.WithCancel(context.Background())
	s.cancel = cancel
	s.conn = conn
	s.track = track
	args := append([]string{"-loglevel", "error"}, inputArgs...)
	args = append(args,
		"-pix_fmt", "yuv420p", // gdigrab emits BGRA; libvpx rejects alpha frames
		"-c:v", "libvpx", "-deadline", "realtime", "-cpu-used", "8",
		"-b:v", "2M",
		"-an", "-f", "rtp",
		fmt.Sprintf("rtp://127.0.0.1:%d", sendPort),
	)
	cmd := exec.CommandContext(ctx, "ffmpeg", args...)
	if err := cmd.Start(); err != nil {
		cancel()
		conn.Close()
		s.cancel, s.conn = nil, nil
		s.mu.Unlock()
		return fmt.Errorf("ffmpeg start: %w", err)
	}
	s.cmd = cmd
	s.mu.Unlock()

	log.Printf("[capture] ffmpeg started %sx%s display=%s -> rtp://127.0.0.1:%d", w, h, s.display, sendPort)

	go s.pump()
	return nil
}

// pump receives RTP packets from the loopback socket and writes them to the
// track. ffmpeg assigns its own SSRC; pion's TrackLocalStaticRTP rewrites
// SSRC/payload type on WriteRTP, so forwarding is byte-simple.
func (s *ScreenCapture) pump() {
	buf := make([]byte, 65536)
	for {
		n, _, err := s.conn.ReadFromUDP(buf)
		if err != nil {
			return // socket closed by Stop
		}
		if n < 12 {
			continue
		}
		pkt := &rtp.Packet{}
		if err := pkt.Unmarshal(buf[:n]); err != nil {
			continue
		}
		if s.track != nil {
			if err := s.track.WriteRTP(pkt); err != nil {
				log.Printf("[capture] write rtp: %v", err)
				return
			}
		}
	}
}

func (s *ScreenCapture) Stop() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cancel != nil {
		s.cancel()
		s.cancel = nil
	}
	if s.conn != nil {
		_ = s.conn.Close()
		s.conn = nil
	}
	if s.cmd != nil {
		done := make(chan struct{})
		go func() { _ = s.cmd.Wait(); close(done) }()
		select {
		case <-done:
		case <-time.After(2 * time.Second):
			_ = s.cmd.Process.Kill()
		}
		s.cmd = nil
	}
}
