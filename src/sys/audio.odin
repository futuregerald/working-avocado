package sys

import "jatelo:platform"

AUDIO_SAMPLE_RATE :: platform.AUDIO_CAPTURE_SAMPLE_RATE
AUDIO_MAX_SECONDS :: platform.AUDIO_CAPTURE_MAX_SECONDS
AUDIO_MAX_SAMPLES :: platform.AUDIO_CAPTURE_MAX_SAMPLES
AUDIO_MAX_BYTES   :: platform.AUDIO_CAPTURE_MAX_BYTES

Audio_Capture_Ops              :: platform.Audio_Capture_Ops
Mock_Audio_Capture             :: platform.Mock_Audio_Capture
mock_audio_capture_init        :: platform.mock_audio_capture_init
mock_audio_capture_set_samples :: platform.mock_audio_capture_set_samples
mock_audio_capture_destroy     :: platform.mock_audio_capture_destroy
mock_audio_capture_as_ops      :: platform.mock_audio_capture_as_ops
production_audio_capture_ops   :: platform.production_audio_capture_ops
