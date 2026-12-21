#ifndef VOXTYPE_BRIDGE_H
#define VOXTYPE_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VtRecognizer VtRecognizer;

VtRecognizer *vt_recognizer_create(const char *model_path,
                                   const char *tokens_path,
                                   const char *language,
                                   int32_t num_threads,
                                   int32_t use_itn);

char *vt_recognizer_transcribe(VtRecognizer *handle,
                               const float *samples,
                               int32_t num_samples,
                               int32_t sample_rate);

void vt_recognizer_free_string(char *str);
void vt_recognizer_destroy(VtRecognizer *handle);

/// Executes an Objective-C/Swift block inside @try/@catch so CoreAudio/AVAudioEngine
/// NSExceptions cannot crash the process. Returns true on success, false if an NSException
/// was caught (writing a brief message into err_buf).
bool vt_try_objc(void (^block)(void), char *err_buf, int32_t err_buf_len);

#ifdef __cplusplus
}
#endif

#endif // VOXTYPE_BRIDGE_H
