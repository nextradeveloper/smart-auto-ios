package net

import (
	"sync"
	"time"

	"github.com/charliecharlieO-o/ridedaemon-go/internal/logging"
)

// Asking the dash to show the phone's page.
//
// ECP_P2C_SWITCH_FRONT (131536 = 0x201D0, empty body) is how the official ZONTES app
// (EasyConn SDK in tayo.com.ZontesIntelligence 1.12, PXCForCar.switchEc2Front) brings
// its page to the front of the head unit. HomeActivity.shortCutStartFragment sends it
// when PXC is connected but "not mirroring": no frames are being pulled and the app is
// not in the dash's foreground. Channels 5414, 5417 and 5418 are the only ones it skips;
// the Zontes dashes report 21334.
//
// The newer 368G dash (JCDZ34-2081, a 16-character HUID) completes the whole PXC
// session, acks every app state, and then stays on its own page for minutes without
// ever sending CAPTURE_CONFIG. The older ones ask for video within a second. So the
// watch below sends nothing to a dash that asks on its own, and only nudges one that
// has been quiet for a few seconds.
const PxcSwitchFront uint32 = 0x201d0

const (
	switchFrontFirstAfter = 3 * time.Second
	switchFrontEvery      = 5 * time.Second
	switchFrontMaxTries   = 4
)

type switchFrontState struct {
	mu        sync.Mutex
	enabled   bool
	requested bool
	once      sync.Once
	// Tests shrink these.
	firstAfter time.Duration
	every      time.Duration
}

// SetSwitchFrontWhenIdle turns on the watch. Off by default. Configure it before Start.
func (s *PXCControl) SetSwitchFrontWhenIdle(enabled bool) {
	s.switchFront.mu.Lock()
	defer s.switchFront.mu.Unlock()
	s.switchFront.enabled = enabled
}

// NoteVideoRequested records that the dash asked for the picture (CAPTURE_CONFIG or
// STREAM_START); the watch stops for the rest of the session.
func (s *PXCControl) NoteVideoRequested() {
	s.switchFront.mu.Lock()
	defer s.switchFront.mu.Unlock()
	s.switchFront.requested = true
}

func (s *PXCControl) videoRequested() bool {
	s.switchFront.mu.Lock()
	defer s.switchFront.mu.Unlock()
	return s.switchFront.requested
}

// StartSwitchFrontWatch starts the watch once per session. Called on every dash
// heartbeat; only the first does anything.
func (s *PXCControl) StartSwitchFrontWatch() {
	s.switchFront.mu.Lock()
	on := s.switchFront.enabled
	s.switchFront.mu.Unlock()
	if !on || s.isStopping() {
		return
	}
	s.switchFront.once.Do(func() {
		s.wg.Add(1)
		go s.runSwitchFrontWatch()
	})
}

func (s *PXCControl) runSwitchFrontWatch() {
	defer s.wg.Done()

	s.switchFront.mu.Lock()
	wait := s.switchFront.firstAfter
	every := s.switchFront.every
	s.switchFront.mu.Unlock()
	if wait <= 0 {
		wait = switchFrontFirstAfter
	}
	if every <= 0 {
		every = switchFrontEvery
	}

	for attempt := 1; attempt <= switchFrontMaxTries; attempt++ {
		select {
		case <-s.quit:
			return
		case <-time.After(wait):
		}
		wait = every
		if s.isStopping() || s.videoRequested() {
			return
		}
		conn := s.appStatusConn()
		if conn == nil {
			logging.Printf("PXC switch front: no open PXC connection")
			return
		}
		err := s.writeResponse(&PXCResponse{Command: PxcSwitchFront}, conn, nil)
		logging.Printf("PXC switch front: sent 0x%x, try %d, err=%v", PxcSwitchFront, attempt, err)
		if s.OnSwitchFront != nil {
			s.OnSwitchFront(attempt, err)
		}
		if err != nil {
			if !s.isStopping() {
				s.emitError(s.connectionError(conn, PxcWriteErr, err))
			}
			return
		}
	}
}
