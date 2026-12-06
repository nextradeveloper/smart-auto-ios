package net

import (
	"testing"
	"time"
)

func TestSwitchFrontIsOffByDefault(t *testing.T) {
	control := NewPXCControl(":0", nil, nil)
	control.switchFront.firstAfter = time.Millisecond
	_, server := openControlChannel(t, control)

	control.StartSwitchFrontWatch()

	if err := server.SetReadDeadline(time.Now().Add(100 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	if _, err := server.Read(make([]byte, 1)); err == nil {
		t.Fatal("switch front sent something without being enabled")
	}
	assertNoPXCError(t, control)
}

func TestSwitchFrontNudgesAQuietDashUntilItAsks(t *testing.T) {
	control := NewPXCControl(":0", nil, nil)
	control.SetSwitchFrontWhenIdle(true)
	control.switchFront.firstAfter = time.Millisecond
	control.switchFront.every = time.Millisecond
	tries := make(chan int, 8)
	control.OnSwitchFront = func(attempt int, err error) {
		if err != nil {
			t.Errorf("try %d reported %v", attempt, err)
		}
		tries <- attempt
	}

	_, server := openControlChannel(t, control)
	control.StartSwitchFrontWatch()
	control.StartSwitchFrontWatch() // every heartbeat calls it; one watch only

	for want := 1; want <= switchFrontMaxTries; want++ {
		got := readPXCResponse(t, server)
		if got.Command != PxcSwitchFront {
			t.Fatalf("command = 0x%x, want 0x%x", got.Command, PxcSwitchFront)
		}
		if len(got.Body) != 0 {
			t.Fatalf("body = %q, want empty", got.Body)
		}
		if attempt := <-tries; attempt != want {
			t.Fatalf("try = %d, want %d", attempt, want)
		}
	}
	if err := server.SetReadDeadline(time.Now().Add(50 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	if _, err := server.Read(make([]byte, 1)); err == nil {
		t.Fatal("sent more than the maximum number of tries")
	}
	assertNoPXCError(t, control)
}

func TestSwitchFrontStaysQuietOnceTheDashAsksForVideo(t *testing.T) {
	control := NewPXCControl(":0", nil, nil)
	control.SetSwitchFrontWhenIdle(true)
	control.switchFront.firstAfter = 30 * time.Millisecond
	_, server := openControlChannel(t, control)

	control.StartSwitchFrontWatch()
	control.NoteVideoRequested()

	if err := server.SetReadDeadline(time.Now().Add(120 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	if _, err := server.Read(make([]byte, 1)); err == nil {
		t.Fatal("switch front sent to a dash that had already asked for video")
	}
	assertNoPXCError(t, control)
}
