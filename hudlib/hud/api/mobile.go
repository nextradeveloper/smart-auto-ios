package api

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	stdnet "net"
	"os"
	"time"

	"github.com/charliecharlieO-o/ridedaemon-go/hud/core"
	hudnet "github.com/charliecharlieO-o/ridedaemon-go/hud/net"
	"github.com/charliecharlieO-o/ridedaemon-go/hud/stream"
	"github.com/charliecharlieO-o/ridedaemon-go/internal/logging"
)

// To make BuildAnnexBAUFromAVCC work well:
// Configure MediaCodec so that keyframes include SPS/PPS in the sample payload.
// That’s usually done with something like KEY_PREPEND_HEADER_TO_SYNC_FRAMES.
// Keep GOP = 1 or 2, no B-frames (you were already planning this).
// Then you don’t need to juggle SPS/PPS separately, they’ll appear as the first NALs in the keyframe sample, and
// our AVCC -> Annex-B converter just wraps them in start codes and keeps them.

// BuildAnnexBAUFromAVCC converts a single AVCC-formatted sample (one frame's worth of NAL units) into a single Annex-B AU.
// It assumes 4-byte big-endian NAL lengths.
func BuildAnnexBAUFromAVCC(avcc []byte) ([]byte, error) {
	if len(avcc) < 4 {
		return nil, fmt.Errorf("avcc sample too short")
	}

	out := make([]byte, 0, len(avcc)+32)

	// No AUD in front (smart-auto-ios): the official ZONTES app's EasyConn SDK sends each
	// MediaCodec output as is, SPS/PPS first, and the Zontes 368G pulled AUD-led frames for
	// minutes without painting one. The live queue finds IDRs by NAL type, not by AUD.

	i := 0
	nalCount := 0
	for {
		if i+4 > len(avcc) {
			break
		}
		nalLen := int(binary.BigEndian.Uint32(avcc[i : i+4]))
		i += 4
		if nalLen == 0 || i+nalLen > len(avcc) { // Truncated / malformed sample
			return nil, fmt.Errorf("invalid AVCC NAL length")
		}

		out = append(out, 0x00, 0x00, 0x00, 0x01) // Start code
		out = append(out, avcc[i:i+nalLen]...)    // NAL bytes
		i += nalLen
		nalCount++
	}

	if i != len(avcc) || nalCount == 0 {
		return nil, fmt.Errorf("no NAL units found in AVCC sample")
	}
	return out, nil
}

func BuildAnnexBAU(sample []byte) ([]byte, error) {
	if len(sample) < 4 {
		return nil, fmt.Errorf("sample too short")
	}

	// 1) Detect Annex-B: start code at beginning
	if bytes.HasPrefix(sample, []byte{0x00, 0x00, 0x00, 0x01}) ||
		bytes.HasPrefix(sample, []byte{0x00, 0x00, 0x01}) {
		// Passed on unchanged, without the AUD upstream prepends (see BuildAnnexBAUFromAVCC).
		return append([]byte(nil), sample...), nil
	}

	// 2) Otherwise, assume AVCC (4-byte lengths)
	return BuildAnnexBAUFromAVCC(sample)
}

type CanBeFatalErr interface {
	error
	IsFatal() bool
}

type MobileConfig struct {
	StaticSignal        []byte
	TargetFPS           int
	StartupTimeoutSec   int
	TeardownTimeoutSec  int
	DiscoveryTimeoutSec int
	DiscoveryTries      int
	// SupportFunction is sent in the MediaCtrlScreenConf reply.  Different
	// dashboards use it as a capability bitmask, so the Android host must be
	// able to select it from its resolved T-Box profile.
	SupportFunction int
	// ProactivePxcHeartbeatEnabled keeps both reverse PXC sockets alive on
	// firmware profiles known to tear down silent channels.
	ProactivePxcHeartbeatEnabled bool
	// PlainVideoFramingAllowed lets a dash reporting supportExtendProtocol=0 pull
	// video frames without the 4-byte index. Set it only for dashboards the host
	// could not identify, so recognised profiles keep today's wire format.
	PlainVideoFramingAllowed bool
	// PageSwitchProbeEnabled sends the phone-to-car page sequence once the dash says
	// STREAM_START, for one dashboard family that drains the video stream and paints
	// none of it. Off for everything else: it puts three unsolicited commands on the
	// wire that no reference implementation sends. See net.PXCControl.SetPageSwitchProbe.
	PageSwitchProbeEnabled bool
	// SwitchFrontWhenIdle sends ECP_P2C_SWITCH_FRONT, as the official ZONTES app does,
	// to a dash that has not asked for video a few seconds after the session is up: the
	// newer 368G stays on its own page until told. See net.PXCControl.SetSwitchFrontWhenIdle.
	SwitchFrontWhenIdle bool
	// JpegStillsEnabled negotiates encoder=1 (JPEG) with the dash instead of echoing the
	// H.264 it asked for, and switches the live queue to forwarding whole payloads. The
	// host must be pushing stills through PushStill when this is on; nothing here
	// transcodes. Off for every dashboard but the one the experiment is aimed at.
	JpegStillsEnabled bool
	// AppStatusNotifyEnabled makes the phone push ECP_P2C_APPSTATUS_BACKGROUND the way
	// the official EasyConn app does: once when PXC comes up, and again - as "the
	// mirror is live" - when the dash starts pulling frames. It is the only statement
	// the official app ever volunteers that a mirror exists, and no reference
	// implementation sends it. Off for every dashboard that paints a picture today.
	// See net.PXCControl.SetAppStatusNotify.
	AppStatusNotifyEnabled bool
	// PhoneScreenWidth, PhoneScreenHeight and PhoneScreenRotation are the phone's own
	// display metrics, carried inside that notification exactly as the official app
	// reads them off Display.getRealSize() and getRotation(). Only the host can know
	// them; zero is sent as zero rather than guessed.
	PhoneScreenWidth    int
	PhoneScreenHeight   int
	PhoneScreenRotation int
	// AppStatusTouchInput sets enableAccessibility in that notification: the host
	// forwards the dash's touches, the way the official app does through its
	// accessibility service. Only meaningful with AppStatusNotifyEnabled.
	AppStatusTouchInput bool
	// AppStatusLiveOnly sends only the "mirror is live" notification, never the one
	// when PXC comes up: the CFMOTO app's behaviour. See
	// net.PXCControl.SetAppStatusLiveOnly.
	AppStatusLiveOnly bool
	// AppStatusRepeatMode, when 1 or 2, replaces those one-shot notifications with the
	// official ZONTES app's: that mode, every second, from one second after the dash's
	// PXC session is up. 2 is its normal state (its own car screen), 1 a true mirror.
	// See net.PXCControl.SetAppStatusRepeat.
	AppStatusRepeatMode int
	// AppStatusForeground sends those as ECP_P2C_APPSTATUS_FOREGROUND (0x20020), what the
	// official app says while its screen is showing, rather than BACKGROUND (0x20030).
	AppStatusForeground bool
	// CfmotoAppReplies answers two PXC questions the way the CFMOTO app does: no
	// supportFunction in the CLIENT_INFO reply, and {"status":0} to
	// CHECK_APP_NETWORKING_CAPABILITY. See net.PXCControl.SetCfmotoAppReplies.
	CfmotoAppReplies bool
	// TimeZoneID is the host's IANA zone id ("Europe/Rome"), sent in the
	// QUERY_TIME reply. Android must supply it: Go's local location carries no
	// usable name on a device. Empty falls back to a fixed-offset id.
	TimeZoneID string
	// TimeZoneOffsetSeconds is the host's UTC offset for right now, DST already
	// applied. Required with TimeZoneID and applied only alongside it: the id
	// alone only ever labelled the reply, while the times inside it stayed on
	// Go's local location - UTC on Android - and dashes were being set hours
	// wrong. See net.PXCControl.SetTimeZoneOffsetSeconds.
	TimeZoneOffsetSeconds int
	// SkipDashClockSync answers 0x10450 with an empty body and never pushes
	// unsolicited clock JSON. For SSDQ01-0120 units that ask for time but keep
	// currentHUTime as uptime (01.01.1970 on the TFT). Default false leaves
	// panel-A Voge units on the JSON path that already sets their clock.
	SkipDashClockSync bool
	// DashAsksForTime says this dashboard sent 0x10450 on an earlier connection,
	// so the unsolicited clock push is not started at all. Only the host can know
	// this - a session cannot remember the one before it - and only the host keeps
	// it, per dashboard fingerprint rather than per motorcycle, because it is a
	// property of the firmware. Default false: an unknown dash is still offered
	// the push after the grace period.
	DashAsksForTime bool
	// ClientPackage, PhoneBrand and PhoneModel replace the identity the phone presents in
	// CLIENT_INFO_RLY and the EasyConn init command - by default the CFMOTO companion on a
	// "google Pixel 6a", which is the identity proven against most dashboards. Empty keeps the
	// default. A dash that advertises its own companion package over NSD and paints nothing for
	// the CFMOTO identity is the reason the host can override it: firmware licensed to one
	// companion may run its whole mirroring client headless for another.
	ClientPackage string
	PhoneBrand    string
	PhoneModel    string
	// ClientVersionCode and ClientVersionFingerprint go with ClientPackage: the
	// companion's versionCode and its "V:<name>(<code>)--ONLINE" fingerprint. Zero /
	// empty keep the defaults (121, "V:2.2.1(121)--ONLINE").
	ClientVersionCode        int
	ClientVersionFingerprint string
	// PhoneOsVersion is the Android SDK level to report ("35"); empty keeps "36".
	PhoneOsVersion string
	// ClientInfoSupportFunction echoes the dash's supportFunction (with
	// supportFunctionEx and haveSysScreenInSetting) in CLIENT_INFO_RLY, as the
	// EasyConn Java SDK does. Off keeps the proven reply unchanged.
	ClientInfoSupportFunction bool
	// PassthroughMode relays a stream this host did not encode (CarPlay from iCarCast): no
	// frame is ever dropped or repeated, a dash poll takes every queued AU, and the host is
	// asked for an IDR through OnEvent(source 4, command EventNeedIDR) whenever one is needed.
	// See stream.LiveStreamSource.SetPassthrough.
	PassthroughMode bool
	// CaptureWidth and CaptureHeight, when both set, are announced to the dash as the stream
	// size instead of echoing the size it asked for. Set them to the relayed stream's size.
	CaptureWidth  int
	CaptureHeight int
}

// EventNeedIDR is the transport event (source 4) a video session raises when the host
// must make its stream send an IDR: at the start, after the dash restarts the stream, and
// after a queue overflow.
const EventNeedIDR = 4

func NewMobileConfig(staticSignal []byte, fps int, startupTimeoutSec, teardownTimeoutSec, discTimeout, discTries int) *MobileConfig {
	return &MobileConfig{
		StaticSignal:        staticSignal,
		TargetFPS:           fps,
		StartupTimeoutSec:   startupTimeoutSec,
		TeardownTimeoutSec:  teardownTimeoutSec,
		DiscoveryTimeoutSec: discTimeout,
		DiscoveryTries:      discTries,
	}
}

type MobileCallback interface {
	OnError(msg string, fatal bool)
	OnEvent(time int64, source int, command int, payload []byte)
	OnStopped()
}

type StreamHost struct {
	core.EcHost
}

func NewStreamHost(ip, port, pkg string) *StreamHost {
	return &StreamHost{
		core.EcHost{
			Ip:      ip,
			Port:    port,
			Package: pkg,
		},
	}
}

type MobileSession struct {
	cfg MobileConfig
	cb  MobileCallback

	hud      *core.CfmotoHUD
	mux      *stream.MuxSource
	streamer *stream.AUStreamer

	stopped chan struct{}
}

func NewMobileSession(cfg *MobileConfig, cb MobileCallback) (*MobileSession, error) {
	ms := &MobileSession{
		cfg:     *cfg,
		cb:      cb,
		stopped: make(chan struct{}),
	}

	// Setup Sources
	var static stream.FrameSource
	if len(cfg.StaticSignal) > 0 {
		var err error
		static, err = stream.NewRawFrameSource(cfg.StaticSignal, cfg.TargetFPS)
		if err != nil {
			return nil, err
		}
	}
	// 6 queued AUs ≈ 200ms at 30fps: absorbs producer/poll clock jitter without
	// breaking the prediction chain, while keeping buffered latency low.
	queue := 6
	if cfg.PassthroughMode {
		// About 1.5 s at CarPlay's 60 fps: a dash that stalls longer than that gets a fresh IDR.
		queue = 90
	}
	live := stream.NewLiveStreamSource(cfg.TargetFPS, 3*time.Second, queue)
	requestIDR := func() {
		if ms.cb != nil {
			ms.cb.OnEvent(time.Now().UnixMilli(), int(core.EventSourceTransport), EventNeedIDR, nil)
		}
	}
	if cfg.PassthroughMode {
		live.SetPassthrough(requestIDR)
	} else if !cfg.JpegStillsEnabled {
		live.SetIDRRequestHandler(requestIDR)
	}
	// Before anything is pushed: the constructor arms an IDR wait that no JPEG can ever
	// satisfy, so leaving it armed would drop every still in silence.
	live.SetOpaquePayloads(cfg.JpegStillsEnabled)
	ms.mux = &stream.MuxSource{NoSignal: static, Live: live}

	// Build streamer
	ms.streamer = stream.NewAUStreamer(live)

	// Build hud session
	ms.hud = core.NewCfmotoHUD(cfg.TargetFPS, ms.mux, cfg.SupportFunction)
	ms.hud.SetProactivePxcHeartbeat(cfg.ProactivePxcHeartbeatEnabled)
	ms.hud.SetPlainVideoFramingAllowed(cfg.PlainVideoFramingAllowed)
	ms.hud.SetPageSwitchProbe(cfg.PageSwitchProbeEnabled)
	ms.hud.SetSwitchFrontWhenIdle(cfg.SwitchFrontWhenIdle)
	ms.hud.SetJpegStills(cfg.JpegStillsEnabled)
	ms.hud.SetClientIdentity(cfg.ClientPackage, cfg.PhoneBrand, cfg.PhoneModel)
	ms.hud.SetClientVersion(cfg.ClientVersionCode, cfg.ClientVersionFingerprint)
	ms.hud.SetPhoneOsVersion(cfg.PhoneOsVersion)
	ms.hud.SetClientInfoSupportFunction(cfg.ClientInfoSupportFunction)
	ms.hud.SetAppStatusNotify(cfg.AppStatusNotifyEnabled)
	ms.hud.SetAppStatusLiveOnly(cfg.AppStatusLiveOnly)
	ms.hud.SetAppStatusRepeat(cfg.AppStatusRepeatMode, cfg.AppStatusForeground)
	ms.hud.SetCfmotoAppReplies(cfg.CfmotoAppReplies)
	ms.hud.SetPhoneScreen(cfg.PhoneScreenWidth, cfg.PhoneScreenHeight, cfg.PhoneScreenRotation, cfg.AppStatusTouchInput)
	ms.hud.SetCaptureSize(cfg.CaptureWidth, cfg.CaptureHeight)
	ms.hud.SetTimeZoneID(cfg.TimeZoneID)
	// Only together with the id: an offset on its own would silently pin the
	// clock replies to UTC for a host that never configured a zone, which is the
	// very bug this exists to fix.
	if cfg.TimeZoneID != "" {
		ms.hud.SetTimeZoneOffsetSeconds(cfg.TimeZoneOffsetSeconds)
	}
	ms.hud.SetSkipDashClockSync(cfg.SkipDashClockSync)
	ms.hud.SetDashAsksForTime(cfg.DashAsksForTime)
	go func() {
		for {
			select {
			case cErr, ok := <-ms.hud.Errors:
				if !ok {
					// if we close Errors, this lets us exit cleanly
					return
				}
				if cErr != nil {
					ms.relayError(cErr)
				}
			case <-ms.hud.Done():
				return // HUD session is over - stop relaying
			}
		}
	}()
	go func() {
		for {
			select {
			case evt, ok := <-ms.hud.Events:
				if !ok {
					return
				}
				ms.relayEvent(evt)
			case <-ms.hud.Done():
				return
			}
		}
	}()

	go ms.watchHud()

	return ms, nil
}

func (ms *MobileSession) relayError(err error) {
	msg := err.Error()
	fatal := true

	var fErr CanBeFatalErr
	if errors.As(err, &fErr) {
		fatal = fErr.IsFatal()
	}

	if ms.cb != nil {
		go ms.cb.OnError(msg, fatal)
	}
}

func (ms *MobileSession) relayEvent(evt core.HudEvent) {
	timestamp := time.Now().UnixMilli()
	src := int(evt.Source)
	command := evt.Cmd

	// A type switch, not an assertion: PXC bodies arrive as json.RawMessage,
	// which is a named type over []byte, and an assertion demands an exact
	// dynamic-type match. Asserting to []byte therefore failed silently for
	// every PXC event ever relayed - the phone saw a null payload, so T-Box
	// capabilities never decoded and every dash fell back to the generic
	// profile, while the session itself worked because the JSON is parsed here
	// in Go where the body is still intact. Media-control payloads are a plain
	// []byte and were unaffected, which is why only half the traffic looked
	// broken.
	var payload []byte
	switch data := evt.Data.(type) {
	case []byte:
		payload = append([]byte(nil), data...)
	case json.RawMessage:
		payload = append([]byte(nil), data...)
	}

	if ms.cb != nil {
		// iOS immediately enqueues the callback on its serial session queue.
		// Dispatch each navigation click in arrival order so SELECT cannot
		// overtake NEXT on a busy phone. Never retry physical input.
		if evt.Source == core.EventSourcePXC && command == int(hudnet.PxcNavigationKey) {
			ms.cb.OnEvent(timestamp, src, command, payload)
			return
		}
		go ms.cb.OnEvent(timestamp, src, command, payload)
	}
}

func (ms *MobileSession) watchHud() {
	<-ms.hud.Done()
	// notify callback
	if ms.cb != nil {
		go ms.cb.OnStopped()
	}
	close(ms.stopped)
}

// DiscoverHost uses zeroconf to search for the mDNS service, use only if SELinux or the mobile OS allows for it
func (ms *MobileSession) DiscoverHost() error {
	ctxWithTimeout, cancel := context.WithTimeout(context.Background(), time.Duration(ms.cfg.StartupTimeoutSec)*time.Second)
	defer cancel()

	tries := 0
	for tries < ms.cfg.DiscoveryTries {
		tries++
		if err := ms.hud.SearchForHost(ctxWithTimeout, time.Duration(ms.cfg.DiscoveryTimeoutSec)*time.Second); err != nil {
			logging.Printf("error discovering host: %v\n", err)
			return err
		} else {
			return nil
		}
	}

	return errors.New("discovery timed out")
}

func (ms *MobileSession) SetECHost(host *StreamHost) error {
	if err := ms.hud.SetHost(&host.EcHost); err != nil {
		return err
	}
	return nil
}

func (ms *MobileSession) StartSession() error {
	ctxWithTimeout, cancel := context.WithTimeout(context.Background(), time.Duration(ms.cfg.StartupTimeoutSec)*time.Second)
	defer cancel()
	if err := ms.hud.StartStream(ctxWithTimeout); err != nil {
		return err
	}
	return nil
}

// StartSessionWithSocketFd uses an already-connected TCP socket supplied by Android.
// The descriptor ownership is transferred to this method and is always closed here.
func (ms *MobileSession) StartSessionWithSocketFd(fd int64) error {
	if fd < 0 {
		return errors.New("invalid EC init socket descriptor")
	}
	file := os.NewFile(uintptr(fd), "ec-init")
	if file == nil {
		return errors.New("unable to adopt EC init socket descriptor")
	}
	conn, err := stdnet.FileConn(file)
	closeErr := file.Close()
	if err != nil {
		return fmt.Errorf("unable to adopt EC init socket: %w", err)
	}
	if closeErr != nil {
		_ = conn.Close()
		return fmt.Errorf("unable to release EC init descriptor: %w", closeErr)
	}

	ctxWithTimeout, cancel := context.WithTimeout(context.Background(), time.Duration(ms.cfg.StartupTimeoutSec)*time.Second)
	defer cancel()
	if err := ms.hud.StartStreamWithInitConn(ctxWithTimeout, conn); err != nil {
		return err
	}
	return nil
}

func (ms *MobileSession) StopSession() error {
	ctxWithTimeout, cancel := context.WithTimeout(context.Background(), time.Duration(ms.cfg.TeardownTimeoutSec)*time.Second)
	defer cancel()
	logging.Printf("Stopping session\n")
	if err := ms.hud.StopStream(ctxWithTimeout); err != nil {
		return err
	}
	return nil
}

func (ms *MobileSession) PushFrame(avccChunk []byte) {
	if !ms.hud.IsRunning() {
		return
	}
	if len(avccChunk) == 0 {
		return
	}

	au, err := BuildAnnexBAU(avccChunk)
	if err != nil {
		if ms.cb != nil {
			go ms.cb.OnError("invalid AVCC: "+err.Error(), false)
		}
		logging.Printf("MobileSession: invalid AVCC: %v\n", err)
		return
	}

	ms.mux.Live.PushFrame(au)
}

// PushStill hands the dash one whole JPEG. It exists beside PushFrame rather than inside it
// because the two payloads share nothing: a still needs no AVCC-to-Annex-B conversion, has no
// NAL to inspect, and must not be measured against the IDR rules that make sense of a
// predictive stream. Only useful with MobileConfig.JpegStillsEnabled, which is what makes the
// queue accept these and the capture negotiation announce them.
func (ms *MobileSession) PushStill(jpeg []byte) {
	if !ms.hud.IsRunning() {
		return
	}
	if len(jpeg) == 0 {
		return
	}
	if !ms.cfg.JpegStillsEnabled {
		// Pushing a still into a session that negotiated H.264 would put a JPEG on the wire
		// inside a frame the dash is parsing as an access unit. Refusing loudly beats that.
		if ms.cb != nil {
			go ms.cb.OnError("PushStill called on a session that did not negotiate JPEG", false)
		}
		logging.Printf("MobileSession: PushStill ignored, JpegStillsEnabled is off\n")
		return
	}

	ms.mux.Live.PushFrame(jpeg)
}

func (ms *MobileSession) IsRunning() bool {
	select {
	case <-ms.stopped:
		return false
	default:
		return true
	}
}
