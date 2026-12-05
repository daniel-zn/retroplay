// SPDX-License-Identifier: GPL-3.0-or-later
#import "N64LibretroHost.h"
#import "Libretro/LibretroCommon.h"

#import <TargetConditionals.h>
#import <OpenGLES/ES3/gl.h>
#import <OpenGLES/ES3/glext.h>
#import <OpenGLES/EAGL.h>
#import <Foundation/Foundation.h>

#include <cstdarg>
#include <dlfcn.h>

// mupen64plus-next exports the libretro C API.
extern "C" {
unsigned retro_api_version(void);
void retro_init(void);
void retro_deinit(void);
void retro_get_system_info(struct retro_system_info *info);
void retro_get_system_av_info(struct retro_system_av_info *info);
void retro_set_environment(retro_environment_t);
void retro_set_video_refresh(retro_video_refresh_t);
void retro_set_audio_sample(retro_audio_sample_t);
void retro_set_audio_sample_batch(retro_audio_sample_batch_t);
void retro_set_input_poll(retro_input_poll_t);
void retro_set_input_state(retro_input_state_t);
bool retro_load_game(const struct retro_game_info *game);
void retro_unload_game(void);
void retro_run(void);
void retro_reset(void);
size_t retro_serialize_size(void);
bool retro_serialize(void *data, size_t size);
bool retro_unserialize(const void *data, size_t size);
void retro_set_controller_port_device(unsigned port, unsigned device);
void *retro_get_memory_data(unsigned id);
size_t retro_get_memory_size(unsigned id);
}

struct N64HostHandle {
    EAGLContext *context = nil;
    GLuint fbo = 0;
    GLuint colorRBO = 0;
    GLuint depthRBO = 0;
    int fbW = 640;
    int fbH = 480;
    int frameW = 640;
    int frameH = 480;
    struct retro_hw_render_callback hw {};
    bool hwValid = false;
    bool loaded = false;
    bool contextReady = false;
    /// GLideN64 finished a frame into the FBO; read back lazily in N64Host_Frame.
    bool hwFramePending = false;
    /// A frame came since the app last took one (a repeated frame doesn't count).
    bool newFrame = false;
    enum retro_pixel_format pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;

    uint32_t joypadMask = 0;
    int16_t stickX = 0;
    int16_t stickY = 0;

    std::vector<uint8_t> rgba;
    std::vector<uint8_t> readback;
    std::vector<uint8_t> romBytes;
    std::vector<int16_t> audio;
    double fps = 60.0;
    double sampleRate = 44100.0;
    std::string sramPath;
    std::vector<uint8_t> sramShadow;
    std::string systemDir;
    std::string saveDir;
    std::string lastVideoPath;
    // Defaults the core declares via SET_CORE_OPTIONS* / SET_VARIABLES.
    retroplay::OptionDefaults optionDefaults;
};

static N64HostHandle *gHost = nullptr;

// ~0.5 s of stereo audio; the emulation thread drains it after every frame.
static const size_t kMaxAudioSamples = 44100;

static void audio_sample(int16_t left, int16_t right) {
    if (!gHost) return;
    const int16_t frame[2] = {left, right};
    retroplay::appendAudio(gHost->audio, frame, 2, kMaxAudioSamples);
}

static size_t audio_sample_batch(const int16_t *data, size_t frames) {
    if (gHost && data) retroplay::appendAudio(gHost->audio, data, frames * 2, kMaxAudioSamples);
    return frames;
}

static void input_poll(void) {}

static int16_t input_state(unsigned port, unsigned device, unsigned index, unsigned id) {
    if (!gHost) return 0;
    return retroplay::inputState(gHost->joypadMask, gHost->stickX, gHost->stickY, port, device, index, id);
}

/// Map RetroPlay N64Input (m64p BUTTON bits) → libretro joypad bits (alternate_mapping layout).
static uint32_t mapN64ToJoypad(uint32_t n64) {
    uint32_t j = 0;
    auto set = [&](uint32_t n64bit, unsigned joyId) {
        if (n64 & n64bit) j |= (1u << joyId);
    };
    // dpad
    set(0x0001, RETRO_DEVICE_ID_JOYPAD_RIGHT);
    set(0x0002, RETRO_DEVICE_ID_JOYPAD_LEFT);
    set(0x0004, RETRO_DEVICE_ID_JOYPAD_DOWN);
    set(0x0008, RETRO_DEVICE_ID_JOYPAD_UP);
    set(0x0010, RETRO_DEVICE_ID_JOYPAD_START);
    set(0x0020, RETRO_DEVICE_ID_JOYPAD_SELECT); // L (alternate)
    set(0x2000, RETRO_DEVICE_ID_JOYPAD_L2);     // Z
    set(0x4000, RETRO_DEVICE_ID_JOYPAD_Y);      // B
    set(0x8000, RETRO_DEVICE_ID_JOYPAD_B);      // A
    set(0x0100, RETRO_DEVICE_ID_JOYPAD_R);      // C-Right
    set(0x0200, RETRO_DEVICE_ID_JOYPAD_L);      // C-Left
    set(0x0400, RETRO_DEVICE_ID_JOYPAD_A);      // C-Down
    set(0x0800, RETRO_DEVICE_ID_JOYPAD_X);      // C-Up
    set(0x1000, RETRO_DEVICE_ID_JOYPAD_R2);     // R
    return j;
}


// GLideN64 + glsm often bind FBO 0 as "default". On iOS/EAGL that is incomplete;
// remap 0 → our HW FBO so draws land where get_current_framebuffer points.
static void (*real_glBindFramebuffer)(GLenum target, GLuint framebuffer) = nullptr;
static void (*real_glBindFramebufferOES)(GLenum target, GLuint framebuffer) = nullptr;
static void RP_glBindFramebuffer(GLenum target, GLuint framebuffer) {
    if (framebuffer == 0 && gHost && gHost->fbo)
        framebuffer = gHost->fbo;
    if (real_glBindFramebuffer)
        real_glBindFramebuffer(target, framebuffer);
}
static void RP_glBindFramebufferOES(GLenum target, GLuint framebuffer) {
    if (framebuffer == 0 && gHost && gHost->fbo)
        framebuffer = gHost->fbo;
    if (real_glBindFramebufferOES)
        real_glBindFramebufferOES(target, framebuffer);
    else if (real_glBindFramebuffer)
        real_glBindFramebuffer(target, framebuffer);
}

static uintptr_t get_current_framebuffer(void) {
    return gHost ? (uintptr_t)gHost->fbo : 0;
}

static retro_proc_address_t get_proc_address(const char *sym) {
    if (!sym) return nullptr;
    if (!strcmp(sym, "glBindFramebuffer")) {
        if (!real_glBindFramebuffer)
            real_glBindFramebuffer = (void (*)(GLenum, GLuint))dlsym(RTLD_DEFAULT, "glBindFramebuffer");
        return (retro_proc_address_t)RP_glBindFramebuffer;
    }
    if (!strcmp(sym, "glBindFramebufferOES")) {
        if (!real_glBindFramebufferOES)
            real_glBindFramebufferOES = (void (*)(GLenum, GLuint))dlsym(RTLD_DEFAULT, "glBindFramebufferOES");
        if (!real_glBindFramebuffer)
            real_glBindFramebuffer = (void (*)(GLenum, GLuint))dlsym(RTLD_DEFAULT, "glBindFramebuffer");
        return (retro_proc_address_t)RP_glBindFramebufferOES;
    }
    void *p = dlsym(RTLD_DEFAULT, sym);
    return (retro_proc_address_t)p;
}

static void video_refresh(const void *data, unsigned width, unsigned height, size_t pitch) {
    if (!gHost) return;
    if (data == nullptr) return; // dupe

    // Angrylion (and other software RDPs): CPU framebuffer
    if (data != RETRO_HW_FRAME_BUFFER_VALID) {
        if (!width || !height) return;
        const int w = (int)width;
        const int h = (int)height;
        gHost->frameW = w;
        gHost->frameH = h;
        retroplay::convertFrame(gHost->rgba, data, w, h, pitch, gHost->pixelFormat);
        gHost->hwFramePending = false;
        gHost->newFrame = true;
        return;
    }

    // HW path (GLideN64): only note the frame. The blocking GPU readback happens once, when
    // the app takes the frame; fast-forward runs several frames per tick and only shows the last.
    if (!gHost->contextReady) return;
    gHost->hwFramePending = true;
    gHost->newFrame = true;
}

/// Read the whole FBO back (GLideN64 renders at the 640x480 screen size), flipped upright into `dst`.
static void readBackHWFrameInto(N64HostHandle *host, uint8_t *dst) {
    [EAGLContext setCurrentContext:host->context];
    glBindFramebuffer(GL_FRAMEBUFFER, (GLuint)host->fbo);
    const int w = host->fbW;
    const int h = host->fbH;
    const size_t stride = (size_t)w * 4;
    host->readback.resize(stride * (size_t)h);
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, host->readback.data());
    // GL rows are bottom-up.
    for (int y = 0; y < h; y++) {
        memcpy(dst + (size_t)(h - 1 - y) * stride,
               host->readback.data() + (size_t)y * stride,
               stride);
    }
    host->frameW = w;
    host->frameH = h;
}

static void readBackHWFrame(N64HostHandle *host) {
    host->rgba.resize((size_t)host->fbW * (size_t)host->fbH * 4);
    readBackHWFrameInto(host, host->rgba.data());
}

static void ensureDirs(N64HostHandle *h) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *sys = [docs stringByAppendingPathComponent:@"N64System"];
    NSString *save = [[docs stringByAppendingPathComponent:@"Saves"] stringByAppendingPathComponent:@"n64"];
    [[NSFileManager defaultManager] createDirectoryAtPath:sys withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:save withIntermediateDirectories:YES attributes:nil error:nil];
    h->systemDir = sys.fileSystemRepresentation;
    h->saveDir = save.fileSystemRepresentation;
}

static void destroyGL(N64HostHandle *h);

static bool createGL(N64HostHandle *h) {
    h->context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
    if (!h->context) {
        h->context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    }
    if (!h->context) {
        fprintf(stderr, "N64Host: EAGLContext failed\n");
        return false;
    }
    if (![EAGLContext setCurrentContext:h->context]) {
        fprintf(stderr, "N64Host: setCurrentContext failed\n");
        destroyGL(h);
        return false;
    }

    glGenFramebuffers(1, &h->fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, h->fbo);

    glGenTextures(1, &h->colorRBO);
    glBindTexture(GL_TEXTURE_2D, h->colorRBO);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, h->fbW, h->fbH, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, h->colorRBO, 0);

    glGenRenderbuffers(1, &h->depthRBO);
    glBindRenderbuffer(GL_RENDERBUFFER, h->depthRBO);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, h->fbW, h->fbH);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, h->depthRBO);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, h->depthRBO);

    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        fprintf(stderr, "N64Host: FBO incomplete 0x%x\n", status);
        destroyGL(h);
        return false;
    }
    glViewport(0, 0, h->fbW, h->fbH);
    glClearColor(1.f, 0.f, 1.f, 1.f);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    h->contextReady = true;
    return true;
}

static void destroyGL(N64HostHandle *h) {
    if (h->context) {
        [EAGLContext setCurrentContext:h->context];
        if (h->colorRBO) glDeleteTextures(1, &h->colorRBO);
        if (h->depthRBO) glDeleteRenderbuffers(1, &h->depthRBO);
        if (h->fbo) glDeleteFramebuffers(1, &h->fbo);
        h->colorRBO = h->depthRBO = h->fbo = 0;
        [EAGLContext setCurrentContext:nil];
        h->context = nil;
    }
    h->contextReady = false;
}

static void RETRO_CALLCONV host_log(enum retro_log_level level, const char *fmt, ...) {
    fprintf(stderr, "mupen[%d] ", (int)level);
    va_list ap; va_start(ap, fmt); vfprintf(stderr, fmt, ap); va_end(ap);
}

// Options RetroPlay pins regardless of the core's defaults.
static const char *hostOptionOverride(const char *key) {
    if (!strcmp(key, "mupen64plus-rdp-plugin")) {
#if TARGET_OS_SIMULATOR
        return "angrylion";
#else
        return "gliden64";
#endif
    }
    if (!strcmp(key, "mupen64plus-rsp-plugin")) {
#if TARGET_OS_SIMULATOR
        return "cxd4";
#else
        return "hle";
#endif
    }
    // iOS has no JIT, so never let a dynarec build pick the recompiler.
    if (!strcmp(key, "mupen64plus-cpucore")) return "cached_interpreter";
    // RetroPlay applies its own touch deadzone, so the core adds none.
    if (!strcmp(key, "mupen64plus-astick-sensitivity")) return "100";
    if (!strcmp(key, "mupen64plus-astick-deadzone")) return "0";
    if (!strcmp(key, "mupen64plus-alt-map")) return "True";
    if (!strcmp(key, "mupen64plus-ThreadedRenderer")) return "False";
    if (!strcmp(key, "mupen64plus-pak1")) return "memory";
    // FB emulation forces draws to FBO 0; on iOS that skips our HW FBO.
    if (!strcmp(key, "mupen64plus-EnableFBEmulation")) return "True";
    return nullptr;
}

static bool environ_cb(unsigned cmd, void *data) {
    if (!gHost) return false;
    switch (cmd) {
    case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
        auto *fmt = (enum retro_pixel_format *)data;
        if (!fmt) return false;
        if (*fmt == RETRO_PIXEL_FORMAT_XRGB8888 || *fmt == RETRO_PIXEL_FORMAT_RGB565 || *fmt == RETRO_PIXEL_FORMAT_0RGB1555) {
            gHost->pixelFormat = *fmt;
            fprintf(stderr, "N64Host: pixel format %d\n", (int)*fmt);
            return true;
        }
        return false;
    }
    case RETRO_ENVIRONMENT_GET_CAN_DUPE: {
        if (data) *(bool *)data = true;
        return true;
    }
    case RETRO_ENVIRONMENT_SET_HW_RENDER: {
        auto *cb = (struct retro_hw_render_callback *)data;
        if (!cb) return false;
        // Accept GLES2/3/OpenGL family
        if (cb->context_type != RETRO_HW_CONTEXT_OPENGLES2 &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGLES3 &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGLES_VERSION &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGL &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGL_CORE) {
            fprintf(stderr, "N64Host: unsupported HW context %d\n", (int)cb->context_type);
            return false;
        }
        cb->get_current_framebuffer = get_current_framebuffer;
        cb->get_proc_address = get_proc_address;
        gHost->hw = *cb;
        gHost->hwValid = true;
        return true;
    }
    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY: {
        if (!data) return false;
        *(const char **)data = gHost->systemDir.c_str();
        return true;
    }
    case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY: {
        if (!data) return false;
        *(const char **)data = gHost->saveDir.c_str();
        return true;
    }
    case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION: {
        if (!data) return false;
        *(unsigned *)data = 2;
        return true;
    }
    case RETRO_ENVIRONMENT_GET_LANGUAGE: {
        if (!data) return false;
        *(unsigned *)data = RETRO_LANGUAGE_ENGLISH;
        return true;
    }
    case RETRO_ENVIRONMENT_SET_VARIABLES:
        retroplay::recordVariableDefaults(gHost->optionDefaults, (const struct retro_variable *)data);
        return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
        retroplay::recordDefaults(gHost->optionDefaults, (const struct retro_core_option_definition *)data);
        return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL: {
        auto *intl = (const struct retro_core_options_intl *)data;
        if (intl) retroplay::recordDefaults(gHost->optionDefaults, intl->us);
        return true;
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2: {
        auto *opts = (const struct retro_core_options_v2 *)data;
        if (opts) retroplay::recordDefaults(gHost->optionDefaults, opts->definitions);
        return true;
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL: {
        auto *intl = (const struct retro_core_options_v2_intl *)data;
        if (intl && intl->us) retroplay::recordDefaults(gHost->optionDefaults, intl->us->definitions);
        return true;
    }
    case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
        if (data) *(bool *)data = false;
        return true;
    case RETRO_ENVIRONMENT_GET_VARIABLE: {
        auto *var = (struct retro_variable *)data;
        if (!var || !var->key) return false;
        // Host override first, then the core's declared default. Without the
        // default mupen leaves the setting at 0, which is not what it documents.
        if (const char *value = hostOptionOverride(var->key)) {
            var->value = value;
            return true;
        }
        auto it = gHost->optionDefaults.find(var->key);
        if (it != gHost->optionDefaults.end()) {
            var->value = it->second.c_str();
            return true;
        }
        var->value = nullptr;
        return false;
    }
    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
        auto *cb = (struct retro_log_callback *)data;
        if (!cb) return false;
        cb->log = host_log;
        return true;
    }
    case RETRO_ENVIRONMENT_SET_GEOMETRY: {
        auto *geom = (struct retro_game_geometry *)data;
        if (geom && geom->base_width && geom->base_height) {
            // Keep FBO at init size unless we recreate; store for info
        }
        return true;
    }
    case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
        auto *av = (const struct retro_system_av_info *)data;
        if (av && av->timing.fps > 1) gHost->fps = av->timing.fps;
        if (av && av->timing.sample_rate > 1) gHost->sampleRate = av->timing.sample_rate;
        return true;
    }
    case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
    case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
    case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO:
    case RETRO_ENVIRONMENT_SET_MEMORY_MAPS:
    case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
        return true;
    default:
        return false;
    }
}

N64HostHandle* N64Host_Create(void) {
    auto *h = new N64HostHandle();
    ensureDirs(h);
    h->rgba.assign((size_t)h->fbW * (size_t)h->fbH * 4, 0);
    return h;
}

// Battery saves (EEPROM / SRAM / FlashRAM / Controller Pak) live in one libretro
// SAVE_RAM block. mupen never writes it to disk itself, so the host does.
static void loadSRAM(N64HostHandle *h) {
    retroplay::loadSaveRAM(h->sramPath, (uint8_t *)retro_get_memory_data(RETRO_MEMORY_SAVE_RAM),
                           retro_get_memory_size(RETRO_MEMORY_SAVE_RAM), h->sramShadow);
}

static void flushSRAM(N64HostHandle *h) {
    if (!h->loaded) return;
    retroplay::flushSaveRAM(h->sramPath, (const uint8_t *)retro_get_memory_data(RETRO_MEMORY_SAVE_RAM),
                            retro_get_memory_size(RETRO_MEMORY_SAVE_RAM), h->sramShadow);
}

// retro_init creates mupen's 8 MiB emulation coroutine and never frees it, so
// each game load leaks one stack. It cannot be reused across games: mupen only
// stops that coroutine and closes the ROM in retro_deinit, and CoreStartup /
// CoreShutdown are paired with init/deinit. co_delete is not exported from the
// prebuilt dylib, so the host cannot free it either.
static void unloadGame(N64HostHandle *h) {
    if (!h->loaded) return;
    gHost = h;
    if (h->context) [EAGLContext setCurrentContext:h->context];
    flushSRAM(h);
    retro_unload_game();
    retro_deinit();
    // Let the core drop its GL state while our context is still alive.
    if (h->hwValid && h->hw.context_destroy && h->context) {
        [EAGLContext setCurrentContext:h->context];
        h->hw.context_destroy();
    }
    h->hwValid = false;
    h->loaded = false;
}

void N64Host_Destroy(N64HostHandle* h) {
    if (!h) return;
    unloadGame(h);
    destroyGL(h);
    if (gHost == h) gHost = nullptr;
    delete h;
}

bool N64Host_LoadROM(N64HostHandle* h, const char* path, const char* sramPath) {
    if (!h || !path) return false;
    // Runs on the caller's thread (RetroPlay's emulation thread). The GL context is
    // made current here and on every frame, so it never needs the main thread.
    unloadGame(h);
    destroyGL(h);
    h->sramPath = sramPath ? sramPath : "";

    if (!retroplay::readFile(path, h->romBytes)) {
        fprintf(stderr, "N64Host: the ROM could not be read\n");
        return false;
    }

    gHost = h;
    h->hwValid = false;
    h->hwFramePending = false;
    h->newFrame = false;
    h->optionDefaults.clear();
    h->audio.clear();
    if (!createGL(h)) {
#if TARGET_OS_SIMULATOR
        fprintf(stderr, "N64Host: createGL failed — continuing for software RDP\n");
#else
        gHost = nullptr;
        return false;
#endif
    }

    retro_set_environment(environ_cb);
    retro_set_video_refresh(video_refresh);
    retro_set_audio_sample(audio_sample);
    retro_set_audio_sample_batch(audio_sample_batch);
    retro_set_input_poll(input_poll);
    retro_set_input_state(input_state);
    retro_init();

    struct retro_game_info info {};
    info.path = path;
    info.data = h->romBytes.data();
    info.size = h->romBytes.size();
    info.meta = nullptr;

    if (!retro_load_game(&info)) {
        fprintf(stderr, "N64Host: retro_load_game failed\n");
        retro_deinit();
        if (h->hwValid && h->hw.context_destroy && h->context) {
            [EAGLContext setCurrentContext:h->context];
            h->hw.context_destroy();
        }
        h->hwValid = false;
        destroyGL(h);
        gHost = nullptr;
        return false;
    }

    if (h->hwValid && h->hw.context_reset) {
        [EAGLContext setCurrentContext:h->context];
        h->hw.context_reset();
    } else {
        fprintf(stderr, "N64Host: no HW context_reset (hwValid=%d)\n", (int)h->hwValid);
    }

    struct retro_system_av_info av {};
    retro_get_system_av_info(&av);
    if (av.timing.fps > 1) h->fps = av.timing.fps;
    if (av.timing.sample_rate > 1) h->sampleRate = av.timing.sample_rate;

    retro_set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
    h->audio.clear();
    h->newFrame = false;
    h->loaded = true;
    loadSRAM(h);
    return true;
}

void N64Host_SetKeys(N64HostHandle* h, uint32_t n64Bitmask, float stickX, float stickY) {
    if (!h) return;
    h->joypadMask = mapN64ToJoypad(n64Bitmask);
    h->stickX = retroplay::analogX(stickX);
    h->stickY = retroplay::analogY(stickY);
}

void N64Host_RunFrame(N64HostHandle* h) {
    if (!h || !h->loaded) return;
    gHost = h;
    if (h->context) {
        [EAGLContext setCurrentContext:h->context];
        if (h->fbo) glBindFramebuffer(GL_FRAMEBUFFER, h->fbo);
    }
    retro_run();
}

void N64Host_Reset(N64HostHandle* h) {
    if (!h || !h->loaded) return;
    gHost = h;
    if (h->context) [EAGLContext setCurrentContext:h->context];
    retro_reset();
}

const uint8_t* N64Host_Frame(N64HostHandle* h, int* outW, int* outH) {
    if (!h || !h->newFrame) return nullptr;
    if (h->hwFramePending && h->contextReady) {
        readBackHWFrame(h);
        h->hwFramePending = false;
    }
    if (h->rgba.empty()) return nullptr;
    const size_t need = (size_t)h->frameW * (size_t)h->frameH * 4;
    if (h->frameW <= 0 || h->frameH <= 0 || h->rgba.size() < need) return nullptr;
    if (outW) *outW = h->frameW;
    if (outH) *outH = h->frameH;
    h->newFrame = false;
    return h->rgba.data();
}

bool N64Host_PendingFrameSize(N64HostHandle* h, int* outW, int* outH) {
    if (!h || !h->newFrame) return false;
    if (h->hwFramePending && h->contextReady) {
        if (h->fbW <= 0 || h->fbH <= 0) return false;
        if (outW) *outW = h->fbW;
        if (outH) *outH = h->fbH;
        return true;
    }
    if (h->frameW <= 0 || h->frameH <= 0) return false;
    const size_t need = (size_t)h->frameW * (size_t)h->frameH * 4;
    if (h->rgba.size() < need) return false;
    if (outW) *outW = h->frameW;
    if (outH) *outH = h->frameH;
    return true;
}

size_t N64Host_CopyRGBA(N64HostHandle* h, uint8_t* outRGBA, size_t outCapacity, int* outW, int* outH) {
    if (!h || !h->newFrame || !outRGBA) return 0;
    if (h->hwFramePending && h->contextReady) {
        if (h->fbW <= 0 || h->fbH <= 0) return 0;
        const size_t need = (size_t)h->fbW * (size_t)h->fbH * 4;
        if (outCapacity < need) return 0;
        readBackHWFrameInto(h, outRGBA);
        h->hwFramePending = false;
        h->newFrame = false;
        if (outW) *outW = h->frameW;
        if (outH) *outH = h->frameH;
        return need;
    }
    if (h->frameW <= 0 || h->frameH <= 0) return 0;
    const size_t need = (size_t)h->frameW * (size_t)h->frameH * 4;
    if (h->rgba.size() < need || outCapacity < need) return 0;
    memcpy(outRGBA, h->rgba.data(), need);
    h->newFrame = false;
    if (outW) *outW = h->frameW;
    if (outH) *outH = h->frameH;
    return need;
}

int N64Host_ReadAudio(N64HostHandle* h, int16_t* out, int maxFrames) {
    return h ? retroplay::readAudio(h->audio, out, maxFrames) : 0;
}

double N64Host_FrameRate(N64HostHandle* h) { return h ? h->fps : 60.0; }
double N64Host_SampleRate(N64HostHandle* h) { return h ? h->sampleRate : 44100.0; }

void N64Host_FlushSaveData(N64HostHandle* h) {
    if (h) flushSRAM(h);
}

bool N64Host_SaveState(N64HostHandle* h, const char* path) {
    if (!h || !h->loaded || !path) return false;
    gHost = h;
    if (h->context) [EAGLContext setCurrentContext:h->context];
    size_t sz = retro_serialize_size();
    if (!sz) return false;
    std::vector<uint8_t> buf(sz);
    return retro_serialize(buf.data(), sz) && retroplay::writeFile(path, buf.data(), sz);
}

bool N64Host_LoadState(N64HostHandle* h, const char* path) {
    if (!h || !h->loaded || !path) return false;
    gHost = h;
    if (h->context) [EAGLContext setCurrentContext:h->context];
    std::vector<uint8_t> buf;
    if (!retroplay::readFile(path, buf)) return false;
    // mupen's retro_unserialize returns true even when the load job fails, and
    // its retro_savestate_result is not exported from the dylib. Reject what the
    // core would reject before handing it over: the wrong size (truncated, other
    // core) or a header that is not "M64+SAVE" with major version 1. The core's
    // remaining check (ROM MD5) is not repeated here.
    const size_t expected = retro_serialize_size();
    if (expected < 10 || buf.size() != expected) {
        fprintf(stderr, "N64Host: state size %zu != %zu, refusing load\n", buf.size(), expected);
        return false;
    }
    if (memcmp(buf.data(), "M64+SAVE", 8) != 0 || buf[8] != 0x00 || buf[9] != 0x01) {
        fprintf(stderr, "N64Host: not a mupen64plus 1.x state, refusing load\n");
        return false;
    }
    return retro_unserialize(buf.data(), buf.size());
}
