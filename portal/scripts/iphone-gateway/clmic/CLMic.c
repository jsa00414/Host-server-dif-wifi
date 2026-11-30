#include <CoreAudio/CoreAudioTypes.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define AUDIOTOOLBOX_SUFFIX "/AudioToolbox.framework/AudioToolbox"
#define ELLEKIT_PATH "/var/jb/usr/lib/libellekit.dylib"
#define LOG_PATH "/private/var/tmp/clmic.log"

typedef uintptr_t (*generic_fn)(uintptr_t, uintptr_t, uintptr_t, uintptr_t,
                                uintptr_t, uintptr_t, uintptr_t, uintptr_t);
typedef void (*hook_fn)(void *symbol, void *replace, void **result);

enum {
    FN_PUSH_MIC,
    FN_MIC_STREAM,
    FN_TAP_STREAM,
    FN_SPEAKER_OUT,
    FN_DEFERRED_RENDER,
    FN_DOWNLINK_PROC,
    FN_REINIT_UPLINK,
    FN_REINIT_DOWNLINK,
    FN_COUNT
};

static const char *fn_names[FN_COUNT] = {
    "PushMicInput", "MicStream", "TapStream", "SpeakerOut",
    "DeferredRender", "DownlinkProc", "ReinitUplink", "ReinitDownlink",
};

static const uintptr_t fn_offsets[FN_COUNT] = {
    0x1a8da4, 0x1a9be4, 0x1a8bcc, 0x1a9514,
    0x1abe34, 0x1a8484, 0x1a5c40, 0x1a7bac,
};

static const int fn_abl_arg[FN_COUNT] = {2, 2, 2, 2, 5, 3, -1, -1};

static generic_fn orig[FN_COUNT];
static uint64_t counts[FN_COUNT];
static float peaks[FN_COUNT];
static time_t current_sec;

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

static void measure(const AudioBufferList *abl, float *peak) {
    if (!abl || abl->mNumberBuffers == 0 || abl->mNumberBuffers > 8) return;
    for (UInt32 b = 0; b < abl->mNumberBuffers; b++) {
        const float *samples = (const float *)abl->mBuffers[b].mData;
        UInt32 bytes = abl->mBuffers[b].mDataByteSize;
        if (!samples || bytes == 0 || bytes > 65536) continue;
        UInt32 count = bytes / sizeof(float);
        for (UInt32 i = 0; i < count; i++) {
            float v = samples[i] < 0 ? -samples[i] : samples[i];
            if (v > *peak) *peak = v;
        }
    }
}

static void flush_summary(time_t sec) {
    char line[512];
    size_t used = 0;
    int any = 0;
    used += snprintf(line, sizeof(line), "t=%ld", (long)sec);
    for (int i = 0; i < FN_COUNT; i++) {
        if (counts[i] == 0) continue;
        any = 1;
        used += snprintf(line + used, sizeof(line) - used, " %s[n=%llu p=%.4f]",
                         fn_names[i], (unsigned long long)counts[i], peaks[i]);
        counts[i] = 0;
        peaks[i] = 0;
    }
    if (any) clog("%s", line);
}

static void tick(int id, const AudioBufferList *abl) {
    counts[id]++;
    if (abl) measure(abl, &peaks[id]);
    time_t now = time(NULL);
    if (now != current_sec) {
        flush_summary(current_sec);
        current_sec = now;
    }
}

#define INJECT_PATH "/private/var/tmp/clmic.enable"
#define FEED_PATH "/private/var/tmp/clmic.in"
#define MAX_FRAMES 4096

static int feed_fd = -1;
static int inject_on;
static unsigned tick_count;
static uint64_t injected_frames;
static float injected_peak;
static int render_logged;

static void refresh_inject(void) {
    int enabled = access(INJECT_PATH, F_OK) == 0;
    if (enabled && feed_fd < 0) feed_fd = open(FEED_PATH, O_RDONLY | O_NONBLOCK);
    if (!enabled && feed_fd >= 0) {
        close(feed_fd);
        feed_fd = -1;
    }
    inject_on = enabled && feed_fd >= 0;
}

static void inject_render(AudioBufferList *list) {
    if (!inject_on || list->mNumberBuffers == 0) return;
    float *out = (float *)list->mBuffers[0].mData;
    UInt32 frames = list->mBuffers[0].mDataByteSize / sizeof(float);
    if (!out || frames == 0 || frames > MAX_FRAMES) return;
    int16_t pcm[MAX_FRAMES];
    ssize_t got = read(feed_fd, pcm, frames * sizeof(int16_t));
    if (got < 0) got = 0;
    UInt32 samples = (UInt32)(got / sizeof(int16_t));
    for (UInt32 i = 0; i < frames; i++) {
        out[i] = i < samples ? (float)pcm[i] / 32768.0f : 0.0f;
        float v = out[i] < 0 ? -out[i] : out[i];
        if (v > injected_peak) injected_peak = v;
    }
    injected_frames += samples;
    for (UInt32 b = 1; b < list->mNumberBuffers && b < 8; b++) {
        if (list->mBuffers[b].mData) memset(list->mBuffers[b].mData, 0, list->mBuffers[b].mDataByteSize);
    }
}

static void log_render_once(const AudioBufferList *abl) {
    if (render_logged) return;
    render_logged = 1;
    clog("render abl numbuf=%u bytes0=%u ch0=%u data0=%p",
         (unsigned)abl->mNumberBuffers,
         abl->mNumberBuffers ? (unsigned)abl->mBuffers[0].mDataByteSize : 0,
         abl->mNumberBuffers ? (unsigned)abl->mBuffers[0].mNumberChannels : 0,
         abl->mNumberBuffers ? abl->mBuffers[0].mData : NULL);
}

static uint64_t render_counts[2];
static float render_peaks[2];

static uintptr_t dispatch(int id, uintptr_t *a) {
    uintptr_t r = orig[id](a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
    const AudioBufferList *abl = NULL;
    if (fn_abl_arg[id] >= 0) abl = (const AudioBufferList *)a[fn_abl_arg[id]];
    if (id == FN_DEFERRED_RENDER && abl) {
        int bus = (int)(a[3] & 1);
        render_counts[bus]++;
        measure(abl, &render_peaks[bus]);
        if (++tick_count >= 125) {
            tick_count = 0;
            refresh_inject();
            clog("inject_on=%d injected_frames=%llu injected_peak=%.4f bus0[n=%llu p=%.4f] bus1[n=%llu p=%.4f]",
                 inject_on, (unsigned long long)injected_frames, injected_peak,
                 (unsigned long long)render_counts[0], render_peaks[0],
                 (unsigned long long)render_counts[1], render_peaks[1]);
            injected_peak = 0;
            render_peaks[0] = render_peaks[1] = 0;
            render_counts[0] = render_counts[1] = 0;
        }
        log_render_once(abl);
        if (bus == 0) inject_render((AudioBufferList *)abl);
    }
    tick(id, abl);
    return r;
}

#define WRAP(ID) \
    static uintptr_t w##ID(uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3, \
                           uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7) { \
        uintptr_t a[8] = {a0, a1, a2, a3, a4, a5, a6, a7}; \
        return dispatch(ID, a); \
    }

WRAP(0)
WRAP(1)
WRAP(2)
WRAP(3)
WRAP(4)
WRAP(5)
WRAP(6)
WRAP(7)

static generic_fn wrappers[FN_COUNT] = {w0, w1, w2, w3, w4, w5, w6, w7};

__attribute__((constructor))
static void clmic_init(void) {
    clog("CLMic discovery loaded in pid=%d", getpid());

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

    for (int i = 0; i < FN_COUNT; i++) {
        void *target = (void *)(image_base + fn_offsets[i]);
        MSHookFunction_(target, (void *)wrappers[i], (void **)&orig[i]);
        clog("hooked %s at %p", fn_names[i], target);
    }
}
