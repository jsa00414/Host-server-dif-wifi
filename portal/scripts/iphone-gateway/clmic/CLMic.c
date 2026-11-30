#include <CoreAudio/CoreAudioTypes.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define AUDIOTOOLBOX_SUFFIX "/AudioToolbox.framework/AudioToolbox"
#define ELLEKIT_PATH "/var/jb/usr/lib/libellekit.dylib"
#define OFF_PUSH_MIC_INPUT 0x1a8da4
#define OFF_SPEAKER_OUTPUT 0x1a9514
#define LOG_PATH "/private/var/tmp/clmic.log"
#define ENABLE_PATH "/private/var/tmp/clmic.enable"
#define FEED_PATH "/private/var/tmp/clmic.in"

typedef void (*push_mic_fn)(void *self, int idx, const AudioBufferList *abl, const AudioTimeStamp *ts);
typedef void (*hook_fn)(void *symbol, void *replace, void **result);

static push_mic_fn orig_push_mic;
static uint64_t mic_calls;
static float window_peak[4];
static unsigned window_calls;
static int feed_fd = -1;
static int inject_on;
static unsigned check_calls;
static float window_injected_peak;
static uint64_t injected_frames;

#define VOICE_BUFFER 2
#define MAX_FRAMES 4096

static void refresh_state(void) {
    int enabled = access(ENABLE_PATH, F_OK) == 0;
    if (enabled && feed_fd < 0) feed_fd = open(FEED_PATH, O_RDONLY | O_NONBLOCK);
    if (!enabled && feed_fd >= 0) {
        close(feed_fd);
        feed_fd = -1;
    }
    inject_on = enabled && feed_fd >= 0;
}

static void inject_voice(const AudioBufferList *abl) {
    if (++check_calls >= 83) {
        check_calls = 0;
        refresh_state();
    }
    if (!inject_on || abl->mNumberBuffers <= VOICE_BUFFER) return;

    AudioBufferList *list = (AudioBufferList *)abl;
    float *out = (float *)list->mBuffers[VOICE_BUFFER].mData;
    UInt32 frames = list->mBuffers[VOICE_BUFFER].mDataByteSize / sizeof(float);
    if (!out || frames == 0 || frames > MAX_FRAMES) return;

    int16_t pcm[MAX_FRAMES];
    ssize_t got = read(feed_fd, pcm, frames * sizeof(int16_t));
    if (got < 0) got = 0;
    UInt32 samples = (UInt32)(got / sizeof(int16_t));
    for (UInt32 i = 0; i < frames; i++) {
        out[i] = i < samples ? (float)pcm[i] / 32768.0f : 0.0f;
        float v = out[i] < 0 ? -out[i] : out[i];
        if (v > window_injected_peak) window_injected_peak = v;
    }
    injected_frames += samples;
    for (UInt32 b = 0; b < list->mNumberBuffers && b < 4; b++) {
        if (b == VOICE_BUFFER || !list->mBuffers[b].mData) continue;
        memset(list->mBuffers[b].mData, 0, list->mBuffers[b].mDataByteSize);
    }
}

static void clog(const char *fmt, ...) {
    FILE *f = fopen(LOG_PATH, "a");
    if (!f) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static void measure_peaks(const AudioBufferList *abl) {
    if (!abl) return;
    UInt32 n = abl->mNumberBuffers < 4 ? abl->mNumberBuffers : 4;
    for (UInt32 b = 0; b < n; b++) {
        const float *samples = (const float *)abl->mBuffers[b].mData;
        UInt32 count = abl->mBuffers[b].mDataByteSize / sizeof(float);
        if (!samples) continue;
        for (UInt32 i = 0; i < count; i++) {
            float v = samples[i] < 0 ? -samples[i] : samples[i];
            if (v > window_peak[b]) window_peak[b] = v;
        }
    }
    window_calls++;
    if (window_calls >= 83) {
        clog("peaks b0=%.4f b1=%.4f b2=%.4f b3=%.4f injected=%.4f injected_frames=%llu inject_on=%d",
             window_peak[0], window_peak[1], window_peak[2], window_peak[3],
             window_injected_peak, (unsigned long long)injected_frames, inject_on);
        for (int b = 0; b < 4; b++) window_peak[b] = 0;
        window_injected_peak = 0;
        window_calls = 0;
    }
}

static void hooked_push_mic(void *self, int idx, const AudioBufferList *abl, const AudioTimeStamp *ts) {
    mic_calls++;
    measure_peaks(abl);
    if (abl) inject_voice(abl);
    if (mic_calls <= 20 || mic_calls % 2000 == 0) {
        UInt32 n = abl ? abl->mNumberBuffers : 0;
        UInt32 bytes0 = n ? abl->mBuffers[0].mDataByteSize : 0;
        UInt32 ch0 = n ? abl->mBuffers[0].mNumberChannels : 0;
        clog("mic#%llu idx=%d buffers=%u bytes0=%u channels0=%u sampleTime=%.3f hostTime=%llu flags=%u",
             (unsigned long long)mic_calls, idx, (unsigned)n, (unsigned)bytes0, (unsigned)ch0,
             ts ? ts->mSampleTime : -1.0,
             (unsigned long long)(ts ? ts->mHostTime : 0),
             ts ? (unsigned)ts->mFlags : 0);
    }
    orig_push_mic(self, idx, abl, ts);
}

__attribute__((constructor))
static void clmic_init(void) {
    clog("CLMic loaded in pid=%d", getpid());

    intptr_t image_base = 0;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        size_t n = strlen(name), s = strlen(AUDIOTOOLBOX_SUFFIX);
        if (n >= s && strcmp(name + n - s, AUDIOTOOLBOX_SUFFIX) == 0) {
            image_base = (intptr_t)_dyld_get_image_header(i);
            break;
        }
    }
    if (!image_base) {
        clog("AudioToolbox image not found");
        return;
    }

    hook_fn MSHookFunction_ = (hook_fn)dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (!MSHookFunction_) {
        void *ek = dlopen(ELLEKIT_PATH, RTLD_NOW | RTLD_GLOBAL);
        if (ek) MSHookFunction_ = (hook_fn)dlsym(ek, "MSHookFunction");
    }
    if (!MSHookFunction_) {
        clog("MSHookFunction unavailable: %s", dlerror());
        return;
    }

    void *target = (void *)(image_base + OFF_PUSH_MIC_INPUT);
    MSHookFunction_(target, (void *)hooked_push_mic, (void **)&orig_push_mic);
    clog("hooked PushMicInput at %p (base %p)", target, (void *)image_base);
}
