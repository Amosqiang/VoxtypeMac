#include "VoxtypeBridge.h"
#include "sherpa-onnx/c-api/c-api.h"

#include <stdlib.h>
#include <string.h>

struct VtRecognizer {
  const SherpaOnnxOfflineRecognizer *recognizer;
};

VtRecognizer *vt_recognizer_create(const char *model_path,
                                   const char *tokens_path,
                                   const char *language,
                                   int32_t num_threads,
                                   int32_t use_itn) {
  if (!model_path || !tokens_path) {
    return NULL;
  }

  SherpaOnnxOfflineRecognizerConfig config;
  memset(&config, 0, sizeof(config));

  config.feat_config.sample_rate = 16000;
  config.feat_config.feature_dim = 80;

  config.model_config.sense_voice.model = model_path;
  config.model_config.sense_voice.language = (language && language[0] != '\0') ? language : "zh";
  config.model_config.sense_voice.use_itn = use_itn ? 1 : 0;

  config.model_config.tokens = tokens_path;
  config.model_config.num_threads = num_threads > 0 ? num_threads : 4;
  config.model_config.debug = 0;
  config.model_config.provider = "cpu";
  config.decoding_method = "greedy_search";

  const SherpaOnnxOfflineRecognizer *rec = SherpaOnnxCreateOfflineRecognizer(&config);
  if (!rec) {
    return NULL;
  }

  VtRecognizer *handle = (VtRecognizer *)calloc(1, sizeof(VtRecognizer));
  if (!handle) {
    SherpaOnnxDestroyOfflineRecognizer(rec);
    return NULL;
  }
  handle->recognizer = rec;
  return handle;
}

char *vt_recognizer_transcribe(VtRecognizer *handle,
                               const float *samples,
                               int32_t num_samples,
                               int32_t sample_rate) {
  if (!handle || !handle->recognizer || !samples || num_samples <= 0) {
    return NULL;
  }

  const SherpaOnnxOfflineStream *stream =
      SherpaOnnxCreateOfflineStream(handle->recognizer);
  if (!stream) {
    return NULL;
  }

  SherpaOnnxAcceptWaveformOffline(stream, sample_rate, samples, num_samples);
  SherpaOnnxDecodeOfflineStream(handle->recognizer, stream);

  const SherpaOnnxOfflineRecognizerResult *result =
      SherpaOnnxGetOfflineStreamResult(stream);

  char *copy = NULL;
  if (result && result->text) {
    copy = strdup(result->text);
  }

  if (result) {
    SherpaOnnxDestroyOfflineRecognizerResult(result);
  }
  SherpaOnnxDestroyOfflineStream(stream);
  return copy;
}

void vt_recognizer_free_string(char *str) {
  if (str) {
    free(str);
  }
}

void vt_recognizer_destroy(VtRecognizer *handle) {
  if (!handle) {
    return;
  }
  if (handle->recognizer) {
    SherpaOnnxDestroyOfflineRecognizer(handle->recognizer);
  }
  free(handle);
}
