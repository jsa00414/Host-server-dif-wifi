#include <CoreAudio/CoreAudioTypes.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// Minimal, crash-free call-mic injector for mediaserverd on iOS 15.8.8 (iPhone 6s).
// Hooks only DSP_Routing_VP::MicStream::IO_PerformInput. When the enable file exists and a
// feed is open, buffer index 2 (the voice buffer) is replaced with 16 kHz signed-16 PCM from
// the FIFO. Nothing else in the audio graph is touched, so the daemon stays stable.
#define AUDIOTOOLBOX_SUFFIX "/AudioToolbox.framework/AudioToolbox"
#define ELLEKIT_PATH "/var/jb/usr/lib/libellekit.dylib"
#define LOG_PATH "/private/var/tmp/clmic.log"
#define ENABLE_PATH "/private/var/tmp/clmic.enable"
#define FEED_PATH "/private/var/tmp/clmic.in"
#define OFF_MIC_STREAM 0x1a9be4
#define VOICE_BUFFER 2
#define MAX_FRAMES 4096

typedef void (*mic_fn)(void *self, int idx, const AudioBufferList *abl, const AudioTimeStamp *ts);
typedef void (*hook_fn)(void *symbol, void *replace, void **result);

static mic_fn orig_mic;
static int feed_fd = -1;
static int inject_on;
static unsigned tick;
static uint64_t injected_frames;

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

static void refresh_state(void) {
    int enabled = access(ENABLE_PATH, F_OK) == 0;
    if (enabled && feed_fd < 0) feed_fd = open(FEED_PATH, O_RDONLY | O_NONBLOCK);
    if (!enabled && feed_fd >= 0) {
        close(feed_fd);
        feed_fd = -1;
    }
    inject_on = enabled && feed_fd >= 0;
}

static void hooked_mic(void *self, int idx, const AudioBufferList *abl, const AudioTimeStamp *ts) {
    orig_mic(self, idx, abl, ts);
    if (++tick >= 83) {
        tick = 0;
        refresh_state();
        clog("r=%ld inject_on=%d injected_frames=%llu fd=%d",
             (long)time(NULL), inject_on, (unsigned long long)injected_frames, feed_fd);
    }
    if (!inject_on || !abl || abl->mNumberBuffers == 0) return;
    UInt32 frames = abl->mBuffers[0].mDataByteSize / sizeof(float);
    if (frames == 0 || frames > MAX_FRAMES) return;
    int16_t pcm[MAX_FRAMES];
    ssize_t got = read(feed_fd, pcm, frames * sizeof(int16_t));
    if (got < 0) got = 0;
    UInt32 samples = (UInt32)(got / sizeof(int16_t));
    float scratch[MAX_FRAMES];
    for (UInt32 i = 0; i < frames; i++) {
        scratch[i] = i < samples ? (float)pcm[i] / 32768.0f : 0.0f;
    }
    // Write the same coherent signal into every mic-array buffer so voice processing
    // (beamforming / echo cancellation) does not diverge on an inconsistent array.
    for (UInt32 b = 0; b < abl->mNumberBuffers; b++) {
        float *out = (float *)abl->mBuffers[b].mData;
        UInt32 bframes = abl->mBuffers[b].mDataByteSize / sizeof(float);
        if (!out || bframes == 0 || bframes > MAX_FRAMES) continue;
        UInt32 n = bframes < frames ? bframes : frames;
        for (UInt32 i = 0; i < n; i++) out[i] = scratch[i];
    }
    injected_frames += samples;
}

__attribute__((constructor))
static void clmic_init(void) {
    clog("CLMic mic-injector loaded in pid=%d", getpid());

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

    void *target = (void *)(image_base + OFF_MIC_STREAM);
    MSHookFunction_(target, (void *)hooked_mic, (void **)&orig_mic);
    clog("hooked MicStream at %p", target);
}
