#include "bridge_opus.h"

#include <jni.h>

JNIEXPORT jlong JNICALL Java_app_localbridge_relay_OpusVoiceCodec_createNative(JNIEnv *env, jclass type) {
    return (jlong)(intptr_t)bridge_opus_create();
}

JNIEXPORT void JNICALL Java_app_localbridge_relay_OpusVoiceCodec_destroyNative(JNIEnv *env, jclass type, jlong handle) {
    bridge_opus_destroy((BridgeOpus *)(intptr_t)handle);
}

static jbyteArray copy_output(JNIEnv *env, const uint8_t *bytes, jsize size) {
    jbyteArray result = (*env)->NewByteArray(env, size);
    if (result != NULL) (*env)->SetByteArrayRegion(env, result, 0, size, (const jbyte *)bytes);
    return result;
}

JNIEXPORT jbyteArray JNICALL Java_app_localbridge_relay_OpusVoiceCodec_encodeNative(
    JNIEnv *env, jclass type, jlong handle, jbyteArray input
) {
    uint8_t pcm[BRIDGE_OPUS_PCM_BYTES], packet[BRIDGE_OPUS_PACKET_BYTES];
    if (handle == 0 || input == NULL || (*env)->GetArrayLength(env, input) != BRIDGE_OPUS_PCM_BYTES) return NULL;
    (*env)->GetByteArrayRegion(env, input, 0, BRIDGE_OPUS_PCM_BYTES, (jbyte *)pcm);
    if ((*env)->ExceptionCheck(env) || !bridge_opus_encode((BridgeOpus *)(intptr_t)handle, pcm, packet)) return NULL;
    return copy_output(env, packet, BRIDGE_OPUS_PACKET_BYTES);
}

JNIEXPORT jbyteArray JNICALL Java_app_localbridge_relay_OpusVoiceCodec_decodeNative(
    JNIEnv *env, jclass type, jlong handle, jbyteArray input
) {
    uint8_t packet[BRIDGE_OPUS_PACKET_BYTES], pcm[BRIDGE_OPUS_PCM_BYTES];
    if (handle == 0 || input == NULL || (*env)->GetArrayLength(env, input) != BRIDGE_OPUS_PACKET_BYTES) return NULL;
    (*env)->GetByteArrayRegion(env, input, 0, BRIDGE_OPUS_PACKET_BYTES, (jbyte *)packet);
    if ((*env)->ExceptionCheck(env) || !bridge_opus_decode((BridgeOpus *)(intptr_t)handle, packet, pcm)) return NULL;
    return copy_output(env, pcm, BRIDGE_OPUS_PCM_BYTES);
}
