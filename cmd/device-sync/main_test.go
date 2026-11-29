package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"cpa-usage-keeper/internal/deviceclient"
)

func TestStatusValidatesConfigAndStateBinding(t *testing.T) {
	dir := t.TempDir()
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("DEVICE_USAGE_STATE", dir)
	origArgs := os.Args
	defer func() { os.Args = origArgs }()
	os.Args = []string{"device-sync", "status"}

	// Empty JSON objects must be rejected so repair cannot register a broken task.
	if err := deviceclient.Save(filepath.Join(dir, "config.json"), map[string]any{}); err != nil {
		t.Fatal(err)
	}
	if err := deviceclient.Save(filepath.Join(dir, "state.json"), map[string]any{}); err != nil {
		t.Fatal(err)
	}
	if err := run(); err == nil {
		t.Fatal("status accepted empty config/state")
	}

	c := deviceclient.Config{
		URL:             "https://usage.example.com",
		Token:           strings.Repeat("a", 64),
		Collector:       filepath.Join(dir, "ccusage"),
		CollectorConfig: filepath.Join(dir, "ccusage.json"),
	}
	if err := deviceclient.Save(filepath.Join(dir, "config.json"), c); err != nil {
		t.Fatal(err)
	}
	// Destination mismatch must fail.
	if err := deviceclient.Save(filepath.Join(dir, "state.json"), deviceclient.State{
		Destination: "wrong",
		Entries:     map[string]deviceclient.Entry{},
	}); err != nil {
		t.Fatal(err)
	}
	if err := run(); err == nil {
		t.Fatal("status accepted mismatched destination")
	}
	// Nil entries map must fail.
	if err := deviceclient.Save(filepath.Join(dir, "state.json"), deviceclient.State{
		Destination: deviceclient.Destination(c),
	}); err != nil {
		t.Fatal(err)
	}
	if err := run(); err == nil {
		t.Fatal("status accepted nil entries")
	}
	// Valid config + state (even with 0 legacy sources) must succeed.
	if err := deviceclient.Save(filepath.Join(dir, "state.json"), deviceclient.State{
		Destination: deviceclient.Destination(c),
		Entries:     map[string]deviceclient.Entry{},
	}); err != nil {
		t.Fatal(err)
	}
	if err := run(); err != nil {
		t.Fatalf("status rejected valid config/state: %v", err)
	}
}
