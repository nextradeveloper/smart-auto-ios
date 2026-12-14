package net

import (
	"context"
	"encoding/json"
	stdnet "net"
	"testing"
	"time"
)

// Use an in-memory stream with the same header, body reader and response path
// as the phone. Send no traffic to a device.
func TestNavigationDuringProjection(t *testing.T) {
	control := NewPXCControl(":0", nil, nil)
	peer, phone := stdnet.Pipe()
	control.wg.Add(1)
	go control.handleConn(phone)
	defer func() {
		peer.Close()
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		if err := control.Stop(ctx); err != nil {
			t.Fatal(err)
		}
	}()
	if err := peer.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	for _, code := range []int{4208, 4359, 4357, 4358, 4355, 4356} {
		body, err := json.Marshal(struct {
			Code int `json:"code"`
			Type int `json:"type"`
		}{code, 2})
		if err != nil {
			t.Fatal(err)
		}
		if err := control.writeResponse(&PXCResponse{Command: 0x10350, Body: body}, peer, nil); err != nil {
			t.Fatal(err)
		}
		ack := readPXCResponse(t, peer)
		if ack.Command != 0x10351 || len(ack.Body) != 0 {
			t.Fatalf("bad navigation ACK %x", ack.Command)
		}
		select {
		case event := <-control.Events:
			if event.Command != PxcNavigationKey || string(event.Body) != string(body) {
				t.Fatalf("unexpected navigation message %x %s", event.Command, event.Body)
			}
		case <-time.After(time.Second):
			t.Fatal("missing key event")
		}
	}
	if len(control.Events) != 0 {
		t.Fatal("unexpected duplicate")
	}
}
