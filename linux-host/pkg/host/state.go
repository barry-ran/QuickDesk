package host

import (
	"encoding/json"
	"runtime"
	"os"
)

// HostState persists device identity across restarts.
type HostState struct {
	DeviceID     string `json:"device_id"`
	DeviceSecret string `json:"device_secret"`
	AccessCode   string `json:"access_code"`

	path string // state file location, set by NewHostState
}

func NewHostState(path string) *HostState {
	return &HostState{path: path}
}

func (s *HostState) Load() error {
	data, err := os.ReadFile(s.path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	return json.Unmarshal(data, s)
}

func (s *HostState) Save() error {
	data, _ := json.MarshalIndent(s, "", "  ")
	return os.WriteFile(s.path, data, 0600)
}

func ProbeOS() string { return runtime.GOOS }
