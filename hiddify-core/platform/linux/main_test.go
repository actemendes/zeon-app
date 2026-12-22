//go:build linux && !android

package main

import "testing"

func TestParseOptionsRequiresAbsolutePaths(t *testing.T) {
	valid := []string{"--base", "/a", "--working", "/b", "--temp", "/c", "--socket", "/d.sock"}
	if _, _, err := parseOptions(valid); err != nil {
		t.Fatal(err)
	}
	if _, _, err := parseOptions([]string{"--base", "a", "--working", "/b", "--temp", "/c", "--socket", "/d"}); err == nil {
		t.Fatal("relative base path accepted")
	}
	if _, _, err := parseOptions(valid[:6]); err == nil {
		t.Fatal("missing socket accepted")
	}
	if _, version, err := parseOptions([]string{"--version"}); err != nil || !version {
		t.Fatalf("version = %v, %v", version, err)
	}
}
