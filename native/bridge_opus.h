#ifndef BRIDGE_OPUS_H
#define BRIDGE_OPUS_H

#include <stdbool.h>
#include <stdint.h>

typedef struct BridgeOpus BridgeOpus;

enum {
    BRIDGE_OPUS_RATE = 16000,
    BRIDGE_OPUS_SAMPLES = BRIDGE_OPUS_RATE / 50,
    BRIDGE_OPUS_PCM_BYTES = BRIDGE_OPUS_SAMPLES * 2,
    BRIDGE_OPUS_PACKET_BYTES = 40
};

BridgeOpus *bridge_opus_create(void);
void bridge_opus_destroy(BridgeOpus *codec);
bool bridge_opus_encode(BridgeOpus *codec, const uint8_t *pcm, uint8_t *packet);
bool bridge_opus_decode(BridgeOpus *codec, const uint8_t *packet, uint8_t *pcm);

#endif
