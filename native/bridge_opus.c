#include "bridge_opus.h"

#include <opus.h>
#include <stdlib.h>

struct BridgeOpus {
    OpusEncoder *encoder;
    OpusDecoder *decoder;
};

BridgeOpus *bridge_opus_create(void) {
    BridgeOpus *codec = calloc(1, sizeof(*codec));
    if (codec == NULL) return NULL;

    codec->encoder = opus_encoder_create(BRIDGE_OPUS_RATE, 1, OPUS_APPLICATION_VOIP, NULL);
    codec->decoder = opus_decoder_create(BRIDGE_OPUS_RATE, 1, NULL);
    int bitrate = BRIDGE_OPUS_PACKET_BYTES * 8 * 50;
    if (codec->encoder == NULL || codec->decoder == NULL ||
        opus_encoder_ctl(codec->encoder, OPUS_SET_BITRATE(bitrate)) != OPUS_OK ||
        opus_encoder_ctl(codec->encoder, OPUS_SET_VBR(0)) != OPUS_OK ||
        opus_encoder_ctl(codec->encoder, OPUS_SET_DTX(0)) != OPUS_OK ||
        opus_encoder_ctl(codec->encoder, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE)) != OPUS_OK) {
        bridge_opus_destroy(codec);
        return NULL;
    }
    return codec;
}

void bridge_opus_destroy(BridgeOpus *codec) {
    if (codec == NULL) return;
    if (codec->encoder != NULL) opus_encoder_destroy(codec->encoder);
    if (codec->decoder != NULL) opus_decoder_destroy(codec->decoder);
    free(codec);
}

bool bridge_opus_encode(BridgeOpus *codec, const uint8_t *pcm, uint8_t *packet) {
    opus_int16 samples[BRIDGE_OPUS_SAMPLES];
    for (int i = 0; i < BRIDGE_OPUS_SAMPLES; ++i) {
        uint16_t sample = pcm[2 * i] | ((uint16_t)pcm[2 * i + 1] << 8);
        samples[i] = sample <= INT16_MAX ? sample : (int)sample - 65536;
    }
    int written = opus_encode(codec->encoder, samples, BRIDGE_OPUS_SAMPLES, packet, BRIDGE_OPUS_PACKET_BYTES);
    if (written <= 0 || written > BRIDGE_OPUS_PACKET_BYTES) return false;
    return written == BRIDGE_OPUS_PACKET_BYTES || opus_packet_pad(packet, written, BRIDGE_OPUS_PACKET_BYTES) == OPUS_OK;
}

bool bridge_opus_decode(BridgeOpus *codec, const uint8_t *packet, uint8_t *pcm) {
    opus_int16 samples[BRIDGE_OPUS_SAMPLES];
    if (opus_decode(codec->decoder, packet, BRIDGE_OPUS_PACKET_BYTES, samples, BRIDGE_OPUS_SAMPLES, 0) != BRIDGE_OPUS_SAMPLES) {
        return false;
    }
    for (int i = 0; i < BRIDGE_OPUS_SAMPLES; ++i) {
        uint16_t sample = (uint16_t)samples[i];
        pcm[2 * i] = (uint8_t)sample;
        pcm[2 * i + 1] = (uint8_t)(sample >> 8);
    }
    return true;
}
