package api

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/charliecharlieO-o/ridedaemon-go/hud/core"
	hudnet "github.com/charliecharlieO-o/ridedaemon-go/hud/net"
)

type eventCaptureCallback struct {
	events chan []byte
}

func (c *eventCaptureCallback) OnError(string, bool) {}

func (c *eventCaptureCallback) OnEvent(_ int64, _ int, _ int, payload []byte) {
	c.events <- payload
}

func (c *eventCaptureCallback) OnStopped() {}

func TestNextAndSelectArriveOnceInOrder(t *testing.T) {
	cb := &eventCaptureCallback{events: make(chan []byte, 8)}
	session := &MobileSession{cb: cb}
	for i := 0; i < 100; i++ {
		for _, body := range []string{`{"code":4208,"type":2}`, `{"code":4359,"type":2}`} {
			msg := json.RawMessage(body)
			session.relayEvent(core.HudEvent{
				Source: core.EventSourcePXC, Cmd: int(hudnet.PxcNavigationKey), Data: msg,
			})
			msg[0] = 0
			select {
			case got := <-cb.events:
				if string(got) != body {
					t.Fatalf("unexpected navigation event %q", got)
				}
			default:
				t.Fatal("input was deferred past the next action")
			}
		}
	}
	if len(cb.events) != 0 {
		t.Fatal("duplicate input")
	}
}

func TestBuildAnnexBAUFromAVCCRejectsTruncatedNAL(t *testing.T) {
	_, err := BuildAnnexBAUFromAVCC([]byte{0, 0, 0, 4, 0x65})
	if err == nil {
		t.Fatal("BuildAnnexBAUFromAVCC() accepted a truncated NAL")
	}
}

// The 368G is fed frames exactly as the official app's MediaCodec writes them: no AUD.
func TestBuildAnnexBAUAddsNoAUD(t *testing.T) {
	annexB := []byte{0, 0, 0, 1, 0x67, 0x42, 0, 0, 0, 1, 0x68, 0xce, 0, 0, 0, 1, 0x65, 0x88}
	got, err := BuildAnnexBAU(annexB)
	if err != nil || string(got) != string(annexB) {
		t.Fatalf("BuildAnnexBAU(Annex-B) = %x, %v; want the input unchanged", got, err)
	}

	avcc := []byte{0, 0, 0, 2, 0x67, 0x42, 0, 0, 0, 2, 0x65, 0x88}
	got, err = BuildAnnexBAU(avcc)
	want := []byte{0, 0, 0, 1, 0x67, 0x42, 0, 0, 0, 1, 0x65, 0x88}
	if err != nil || string(got) != string(want) {
		t.Fatalf("BuildAnnexBAU(AVCC) = %x, %v; want %x", got, err, want)
	}
}

func TestNewMobileSessionAllowsLiveOnlyMode(t *testing.T) {
	config := NewMobileConfig(nil, 30, 10, 5, 10, 3)
	session, err := NewMobileSession(config, nil)
	if err != nil {
		t.Fatalf("create live-only mobile session: %v", err)
	}
	defer session.StopSession()
	if session.mux.NoSignal != nil {
		t.Fatal("live-only session unexpectedly has a static fallback")
	}
}

// A PXC body arrives as json.RawMessage. Relaying it through a plain []byte
// type assertion silently dropped it - see relayEvent - so this pins the shape
// the phone actually receives.
func TestRelayEventCopiesJSONRawMessagePayload(t *testing.T) {
	callback := &eventCaptureCallback{events: make(chan []byte, 1)}
	session := &MobileSession{cb: callback}
	payload := json.RawMessage(`{"HUName":"CFDL26"}`)

	session.relayEvent(core.HudEvent{
		Source: core.EventSourcePXC,
		Cmd:    65552,
		Data:   payload,
	})

	select {
	case received := <-callback.events:
		if string(received) != string(payload) {
			t.Fatalf("payload = %q, want %q", received, payload)
		}
	case <-time.After(time.Second):
		t.Fatal("PXC event payload was not relayed")
	}
}

func TestRelayEventStillCopiesPlainByteSlicePayload(t *testing.T) {
	callback := &eventCaptureCallback{events: make(chan []byte, 1)}
	session := &MobileSession{cb: callback}
	payload := []byte{0x00, 0x04, 0xbb, 0x01}

	session.relayEvent(core.HudEvent{
		Source: core.EventSourceMediaControl,
		Cmd:    16,
		Data:   payload,
	})

	select {
	case received := <-callback.events:
		if string(received) != string(payload) {
			t.Fatalf("payload = %x, want %x", received, payload)
		}
	case <-time.After(time.Second):
		t.Fatal("media control event payload was not relayed")
	}
}
