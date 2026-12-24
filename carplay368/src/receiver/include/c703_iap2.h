/* SPDX-License-Identifier: GPL-3.0-only
 * Linux port of DiPlay's CSM / wireless message codecs. See NOTICE.md.
 */
#ifndef C703_IAP2_H
#define C703_IAP2_H

#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define C703_CSM_MAX 65535u
#define C703_CSM_HEADER 6u
#define C703_IAP2_IPHONE_UUID "00000000-deca-fade-deca-deafdecacafe"

enum { C703_OK = 0, C703_INVALID = -1, C703_NO_SPACE = -2, C703_MFI_DENIED = -5 };

/* One parser per control session, owned by one thread. No heap allocation.
 * Feed only decoded iAP2 control-session payloads, NOT raw RFCOMM link bytes.
 * Callback storage is borrowed until callback return. Do not reenter the parser.
 * Reset on transport disconnect or receive timeout; do not splice sessions.
 */
typedef struct {
    uint8_t bytes[C703_CSM_MAX];
    size_t used;
} c703_csm_parser;

typedef void (*c703_frame_fn)(void *context, uint16_t message_id,
                              const uint8_t *body, size_t body_size);
void c703_csm_reset(c703_csm_parser *parser);
int c703_csm_feed(c703_csm_parser *parser, const uint8_t *data, size_t size,
                  c703_frame_fn on_frame, void *context);
int c703_csm_encode(uint16_t message_id, const uint8_t *body, size_t body_size,
                    uint8_t *out, size_t capacity, size_t *written);

/* Ordered, zero-copy TLV iteration. Duplicate IDs are significant.
 * Initialize with {body, body_size, 0}; next returns 1, 0 at end, or INVALID.
 * Validate the whole list before acting on any of its fields.
 */
typedef struct { const uint8_t *data; size_t size; size_t offset; } c703_tlv_cursor;
typedef struct { uint16_t id; const uint8_t *data; size_t size; } c703_tlv;
int c703_tlv_next(c703_tlv_cursor *cursor, c703_tlv *value);
int c703_tlv_validate(const uint8_t *data, size_t size);

typedef enum {
    C703_MFI_IDLE, C703_MFI_PENDING, C703_MFI_RESPONDED, C703_MFI_ACCEPTED, C703_MFI_FAILED
} c703_mfi_state;

/* The caller supplies a provisioned accessory certificate and an authorized
 * local signer. The library neither handles private keys nor chooses a peer.
 * The signer returns C703_OK and a nonzero size, or an error. */
typedef int (*c703_mfi_sign_fn)(void *context, const uint8_t *challenge, size_t size,
                               uint8_t *signature, size_t capacity, size_t *written);
typedef struct {
    c703_mfi_state state;
    const uint8_t *certificate;
    size_t certificate_size;
    c703_mfi_sign_fn sign;
    void *context;
} c703_mfi_session;

int c703_mfi_init(c703_mfi_session *session, const uint8_t *certificate, size_t size,
                  c703_mfi_sign_fn sign, void *context);

/* Pass only complete MFi CSM messages from the identified peer on this
 * session. Queue the returned CSM reply before processing the next message.
 * On transport loss or application timeout discard the entire session.
 * Only ACCEPTED permits the caller to send Wi-Fi or AirPlay endpoint data.
 * Input and output must not overlap. No reply means *written == 0. */
int c703_mfi_handle(c703_mfi_session *session, uint16_t id, const uint8_t *body, size_t size,
                    uint8_t *out, size_t capacity, size_t *written);

/* Strings are UTF-8 NUL-terminated inputs; no configuration is read from disk.
 * security: 0=open, 1=WEP, 2=WPA/WPA2, 3=WPA3 transition, 4=WPA3 only.
 * The caller supplies the existing AP's actual credentials/channel. Encoding
 * must happen only after the real identification/authentication state permits it.
 */
typedef struct {
    const char *ssid;
    const char *passphrase;
    uint8_t channel;
    uint8_t security;
    const uint8_t *bssid; /* optional, exactly six bytes when non-NULL */
} c703_wifi;

typedef struct {
    c703_wifi wifi;
    const char *const *addresses; /* actual reachable addresses, IPv4/IPv6 */
    size_t address_count;
    uint16_t airplay_port;
    const char *device_identifier;
    const char *public_key; /* AirPlay pairing key, NOT MFi accessory identity */
    const char *source_version;
} c703_endpoint;

/* Produce complete CSM messages 0x5703 and 0x4301. No socket I/O, authentication,
 * key generation, AP changes or logging. On error *written=0; output scratch
 * may be modified. It contains Wi-Fi credentials: never log it; clear after use.
 * Output storage must not overlap input strings/body/configuration.
 */
int c703_wifi_message(const c703_wifi *wifi, uint8_t *out,
                      size_t capacity, size_t *written);
int c703_start_message(const c703_endpoint *endpoint, uint8_t *out,
                       size_t capacity, size_t *written);

typedef struct {
    const char *name;
    const char *model;
    const char *manufacturer;
    const char *serial;
    const char *firmware;
    const char *hardware;
    const char *language;
    uint8_t bluetooth_address[6];
} c703_accessory;

typedef enum {
    C703_BOOT_FAILED = 0,
    C703_BOOT_WAIT_IDENTIFICATION,
    C703_BOOT_IDENTIFICATION_SENT,
    C703_BOOT_AUTHENTICATING,
    C703_BOOT_AUTHENTICATED,
    C703_BOOT_START_SENT
} c703_boot_stage;

enum { C703_BOOT_REJECTED = -6, C703_BOOT_ENDPOINT_LOST = -7, C703_BOOT_EXPIRED = -8 };

/* Return true only while the actual CarPlay listener, advertised identity
 * and existing AP described by endpoint are ready for this connection. */
typedef bool (*c703_endpoint_ready_fn)(void *context, const c703_endpoint *endpoint);

typedef struct {
    c703_boot_stage stage;
    const c703_accessory *accessory;
    const c703_endpoint *endpoint;
    c703_mfi_session auth;
    c703_endpoint_ready_fn endpoint_ready;
    void *context;
    uint64_t deadline_ms;
    uint8_t wifi_before, wifi_after, start_count;
    bool transport_seen;
} c703_bootstrap;

/* One instance for one explicitly authorized phone over a secure, peer-bound
 * RFCOMM link. Config and signer stay valid until close. Use a monotonic clock:
 * caller schedules expiry at deadline_ms (absolute), and closes on timeout,
 * transport loss, malformed/rejected frames, or failure to queue a complete
 * reply. Neither this nor peer acceptance proves that the phone joined Wi-Fi
 * or that CarPlay started streaming. Media/session ownership is external.
 */
int c703_bootstrap_init(c703_bootstrap *boot, const c703_accessory *accessory,
                        const c703_endpoint *endpoint,
                        const uint8_t *certificate, size_t certificate_size,
                        c703_mfi_sign_fn sign, void *sign_context,
                        c703_endpoint_ready_fn ready, void *ready_context,
                        uint64_t deadline_ms);

/* Feed complete control messages from the negotiated CSM session. Queue each
 * whole reply before accepting the next message. A negative result is terminal;
 * discard it and erase the caller's output and any queued credential bytes.
 * Bytes in out are sensitive, never log them. Buffers must not overlap. */
int c703_bootstrap_handle(c703_bootstrap *boot, uint16_t id, const uint8_t *body,
                          size_t size, uint64_t now_ms, uint8_t *out,
                          size_t capacity, size_t *written);
/* 0x4301 once more, while no control connection came after the first: the phone may have asked its
 * owner first, or been busy, and does not come back to an old one. */
int c703_bootstrap_start_again(c703_bootstrap *boot, uint64_t now_ms, uint8_t *out,
                               size_t capacity, size_t *written);
void c703_bootstrap_close(c703_bootstrap *boot);

#ifdef __cplusplus
}
#endif
#endif
