#ifndef CODA_ORT_H
#define CODA_ORT_H
#include <stddef.h>
#include <stdint.h>
typedef struct HapticEngineORTSession HapticEngineORTSession;
HapticEngineORTSession *haptic_engine_ort_open(const char *path);
void haptic_engine_ort_close(HapticEngineORTSession *);
int haptic_engine_ort_uvr(HapticEngineORTSession*, float *input, size_t count, float *output);
int haptic_engine_ort_kim_vocal2(HapticEngineORTSession*, float *input, size_t count, float *output);
/* Zero on success; positive ONNX Runtime code or negative bridge error. */
int haptic_engine_ort_kim_vocal2_error(HapticEngineORTSession*, float *input, size_t count, float *output);
int haptic_engine_ort_sofa(HapticEngineORTSession*, float *wave, size_t samples, int64_t frames,
                  int64_t *phones, size_t phone_count, size_t vocab,
                  float *edge_diff, float *edge_prob, float *phoneme_log_probs);
#endif

