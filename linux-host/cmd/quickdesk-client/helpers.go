package main

import (
	"bytes"
	"compress/zlib"
	"encoding/binary"
	"os/exec"
)

// setClipboard writes text to the X11 clipboard via xclip/xsel (stock Ubuntu
// desktops ship xclip; xsel is the fallback).
func setClipboard(text string) {
	try := func(name string, args ...string) bool {
		p := startCmd(name, args...)
		if p == nil {
			return false
		}
		_, _ = p.Write([]byte(text))
		_ = p.CloseStdin()
		return p.Wait() == nil
	}
	if !try("xclip", "-selection", "clipboard") {
		try("xsel", "--clipboard", "--input")
	}
}

// pngFromRGBA builds a minimal valid PNG (RGBA, 8-bit) from raw pixel data
// so the tray icon needs no asset files.
func pngFromRGBA(w, h int, rgba []uint8) []byte {
	// IHDR: width, height, bit depth 8, color type 6 (RGBA)
	ihdr := make([]byte, 13)
	binary.BigEndian.PutUint32(ihdr[0:4], uint32(w))
	binary.BigEndian.PutUint32(ihdr[4:8], uint32(h))
	ihdr[8] = 8  // bit depth
	ihdr[9] = 6  // color type RGBA
	ihdr[10] = 0 // compression
	ihdr[11] = 0 // filter
	ihdr[12] = 0 // interlace

	// IDAT: zlib-compressed scanlines, each prefixed with filter byte 0
	raw := make([]byte, 0, h*(1+w*4))
	stride := w * 4
	for y := 0; y < h; y++ {
		raw = append(raw, 0)
		raw = append(raw, rgba[y*stride:(y+1)*stride]...)
	}
	var zbuf bytes.Buffer
	zw := zlib.NewWriter(&zbuf)
	_, _ = zw.Write(raw)
	_ = zw.Close()

	var out bytes.Buffer
	out.Write(chunk("IHDR", ihdr))
	out.Write(chunk("IDAT", zbuf.Bytes()))
	out.Write(chunk("IEND", nil))
	return out.Bytes()
}

// chunk appends one PNG chunk: length + type + data + CRC32.
func chunk(typ string, data []byte) []byte {
	out := make([]byte, 8, 12+len(data)+4)
	binary.BigEndian.PutUint32(out[0:4], uint32(len(data)))
	copy(out[4:8], typ)
	out = append(out, data...)
	crc := crc32IEEE(out[4 : 8+len(data)])
	var cb [4]byte
	binary.BigEndian.PutUint32(cb[:], crc)
	out = append(out, cb[:]...)
	return out
}

var crcTable [256]uint32

func init() {
	for n := 0; n < 256; n++ {
		c := uint32(n)
		for k := 0; k < 8; k++ {
			if c&1 != 0 {
				c = 0xEDB88320 ^ (c >> 1)
			} else {
				c >>= 1
			}
		}
		crcTable[n] = c
	}
}

func crc32IEEE(b []byte) uint32 {
	crc := ^uint32(0)
	for _, v := range b {
		crc = crcTable[(crc^uint32(v))&0xFF] ^ (crc >> 8)
	}
	return ^crc
}

// pipedCmd is a started process with its stdin pipe (for clipboard writers).
type pipedCmd struct {
	cmd   *exec.Cmd
	stdin interface {
		Write([]byte) (int, error)
		Close() error
	}
}

func (p *pipedCmd) Wait() error  { return p.cmd.Wait() }
func (p *pipedCmd) Write(b []byte) (int, error) { return p.stdin.Write(b) }
func (p *pipedCmd) CloseStdin() error { return p.stdin.Close() }

// startCmd spawns a process with stdin piped (for clipboard writers).
// Returns nil if the binary is missing.
func startCmd(name string, args ...string) *pipedCmd {
	path, err := exec.LookPath(name)
	if err != nil {
		return nil
	}
	cmd := exec.Command(path, args...)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil
	}
	if err := cmd.Start(); err != nil {
		return nil
	}
	return &pipedCmd{cmd: cmd, stdin: stdin}
}
