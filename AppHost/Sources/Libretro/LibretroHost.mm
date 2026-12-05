// SPDX-License-Identifier: GPL-3.0-or-later
#import "LibretroHost.h"
#include "libretro.h"

#import <Foundation/Foundation.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES3/gl.h>
#import <OpenGLES/ES3/glext.h>
#import <TargetConditionals.h>

#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <map>
#include <string>
#include <vector>

/// The libretro C API, resolved from one core image.
struct LibretroAPI {
    void (*init)(void);
    void (*deinit)(void);
    void (*get_system_info)(struct retro_system_info *);
    void (*get_system_av_info)(struct retro_system_av_info *);
    void (*set_environment)(retro_environment_t);
    void (*set_video_refresh)(retro_video_refresh_t);
    void (*set_audio_sample)(retro_audio_sample_t);
    void (*set_audio_sample_batch)(retro_audio_sample_batch_t);
    void (*set_input_poll)(retro_input_poll_t);
    void (*set_input_state)(retro_input_state_t);
    void (*set_controller_port_device)(unsigned, unsigned);
    bool (*load_game)(const struct retro_game_info *);
    void (*unload_game)(void);
    void (*run)(void);
    size_t (*serialize_size)(void);
    bool (*serialize)(void *, size_t);
    bool (*unserialize)(const void *, size_t);
    void *(*get_memory_data)(unsigned);
    size_t (*get_memory_size)(unsigned);
};

struct LibretroHost {
    std::string name;
    LibretroAPI api {};
    bool initialized = false;
    bool loaded = false;
    std::string systemDir;
    std::string saveDir;
    std::string error;

    // Optional OpenGL ES hardware renderer (mupen64plus-next / GLideN64).
    EAGLContext *context = nil;
    GLuint fbo = 0;
    GLuint colorTex = 0;
    GLuint depthRBO = 0;
    int fbW = 640;
    int fbH = 480;
    struct retro_hw_render_callback hw {};
    bool hwValid = false;
    bool contextReady = false;
    bool hwFramePending = false;
    std::vector<uint8_t> readback;

    enum retro_pixel_format pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    std::vector<uint8_t> rgba;
    int frameW = 0;
    int frameH = 0;
    /// A frame came since the app last took one (a repeated frame doesn't count).
    bool newFrame = false;

    uint32_t joypad = 0;
    int16_t leftX = 0;
    int16_t leftY = 0;

    std::vector<int16_t> audio;
    size_t maxAudioSamples = 48000;
    double fps = 60.0;
    double sampleRate = 44100.0;

    std::vector<uint8_t> content;
    std::string sramPath;
    std::vector<uint8_t> sramShadow;

    std::map<std::string, std::string> overrides;
    std::map<std::string, std::string> defaults;
};

static LibretroHost *gHost = nullptr;

// MARK: - Helpers

static void appendAudio(LibretroHost *h, const int16_t *data, size_t samples) {
    h->audio.insert(h->audio.end(), data, data + samples);
    if (h->audio.size() > h->maxAudioSamples) {
        h->audio.erase(h->audio.begin(), h->audio.end() - (std::ptrdiff_t)h->maxAudioSamples);
    }
}

static bool readFile(const char *path, std::vector<uint8_t> &out) {
    out.clear();
    FILE *f = fopen(path, "rb");
    if (!f) return false;
    fseek(f, 0, SEEK_END);
    const long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (size > 0) {
        out.resize((size_t)size);
        if (fread(out.data(), 1, (size_t)size, f) != (size_t)size) out.clear();
    }
    fclose(f);
    return !out.empty();
}

static bool writeFile(const char *path, const void *data, size_t size) {
    FILE *f = fopen(path, "wb");
    if (!f) return false;
    const bool ok = fwrite(data, 1, size, f) == size;
    fclose(f);
    return ok;
}

static void convertFrame(std::vector<uint8_t> &rgba, const void *data, int w, int h, size_t pitch,
                         enum retro_pixel_format format) {
    rgba.resize((size_t)w * (size_t)h * 4);
    const uint8_t *src = (const uint8_t *)data;
    for (int y = 0; y < h; y++) {
        uint8_t *dst = rgba.data() + (size_t)y * (size_t)w * 4;
        const uint8_t *row = src + (size_t)y * pitch;
        for (int x = 0; x < w; x++, dst += 4) {
            if (format == RETRO_PIXEL_FORMAT_XRGB8888) {
                const uint32_t px = ((const uint32_t *)row)[x];
                dst[0] = (px >> 16) & 0xff;
                dst[1] = (px >> 8) & 0xff;
                dst[2] = px & 0xff;
            } else {
                const uint16_t px = ((const uint16_t *)row)[x];
                const bool rgb565 = format == RETRO_PIXEL_FORMAT_RGB565;
                const uint8_t r = (px >> (rgb565 ? 11 : 10)) & 0x1f, b = px & 0x1f;
                const uint8_t g = rgb565 ? (px >> 5) & 0x3f : (px >> 5) & 0x1f;
                dst[0] = (uint8_t)((r << 3) | (r >> 2));
                dst[1] = rgb565 ? (uint8_t)((g << 2) | (g >> 4)) : (uint8_t)((g << 3) | (g >> 2));
                dst[2] = (uint8_t)((b << 3) | (b >> 2));
            }
            dst[3] = 0xff;
        }
    }
}

template <typename Definition>
static void recordDefaults(std::map<std::string, std::string> &defaults, const Definition *defs) {
    for (; defs && defs->key; defs++) {
        const char *def = defs->default_value ?: defs->values[0].value;
        if (def) defaults[defs->key] = def;
    }
}

static void recordVariableDefaults(std::map<std::string, std::string> &defaults, const struct retro_variable *vars) {
    for (; vars && vars->key; vars++) {
        if (!vars->value) continue;
        const char *p = strstr(vars->value, "; ");
        if (!p) continue;
        p += 2;
        const char *end = strchr(p, '|');
        defaults[vars->key] = end ? std::string(p, (size_t)(end - p)) : std::string(p);
    }
}

// MARK: - OpenGL ES hardware render

// GLideN64 + glsm bind FBO 0 as "default". On iOS/EAGL that is incomplete;
// remap 0 → our HW FBO so draws land where get_current_framebuffer points.
static void (*real_glBindFramebuffer)(GLenum, GLuint) = nullptr;
static void (*real_glBindFramebufferOES)(GLenum, GLuint) = nullptr;

static void RP_glBindFramebuffer(GLenum target, GLuint framebuffer) {
    if (framebuffer == 0 && gHost && gHost->fbo) framebuffer = gHost->fbo;
    if (real_glBindFramebuffer) real_glBindFramebuffer(target, framebuffer);
}

static void RP_glBindFramebufferOES(GLenum target, GLuint framebuffer) {
    if (framebuffer == 0 && gHost && gHost->fbo) framebuffer = gHost->fbo;
    if (real_glBindFramebufferOES) real_glBindFramebufferOES(target, framebuffer);
    else if (real_glBindFramebuffer) real_glBindFramebuffer(target, framebuffer);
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
    return (retro_proc_address_t)dlsym(RTLD_DEFAULT, sym);
}

static bool createGL(LibretroHost *h) {
    if (h->contextReady) return true;
    h->context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3]
              ?: [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    if (!h->context || ![EAGLContext setCurrentContext:h->context]) return false;

    glGenFramebuffers(1, &h->fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, h->fbo);

    glGenTextures(1, &h->colorTex);
    glBindTexture(GL_TEXTURE_2D, h->colorTex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, h->fbW, h->fbH, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, h->colorTex, 0);

    glGenRenderbuffers(1, &h->depthRBO);
    glBindRenderbuffer(GL_RENDERBUFFER, h->depthRBO);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, h->fbW, h->fbH);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, h->depthRBO);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, h->depthRBO);

    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) return false;
    glViewport(0, 0, h->fbW, h->fbH);
    glClearColor(0.f, 0.f, 0.f, 1.f);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    h->contextReady = true;
    return true;
}

static void destroyGL(LibretroHost *h) {
    if (h->context) {
        [EAGLContext setCurrentContext:h->context];
        if (h->colorTex) glDeleteTextures(1, &h->colorTex);
        if (h->depthRBO) glDeleteRenderbuffers(1, &h->depthRBO);
        if (h->fbo) glDeleteFramebuffers(1, &h->fbo);
        h->colorTex = h->depthRBO = h->fbo = 0;
        [EAGLContext setCurrentContext:nil];
        h->context = nil;
    }
    h->contextReady = false;
    h->hwFramePending = false;
}

static void readBackHWFrame(LibretroHost *h) {
    [EAGLContext setCurrentContext:h->context];
    glBindFramebuffer(GL_FRAMEBUFFER, h->fbo);
    const int w = h->fbW, hgt = h->fbH;
    const size_t stride = (size_t)w * 4;
    h->readback.resize(stride * (size_t)hgt);
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(0, 0, w, hgt, GL_RGBA, GL_UNSIGNED_BYTE, h->readback.data());
    h->rgba.resize(h->readback.size());
    for (int y = 0; y < hgt; y++) {
        memcpy(h->rgba.data() + (size_t)(hgt - 1 - y) * stride,
               h->readback.data() + (size_t)y * stride, stride);
    }
    h->frameW = w;
    h->frameH = hgt;
}

// MARK: - Core loading

// One dlopen per core for the life of the process: cores keep static state that isn't
// safe to unmap, and retro_init / retro_deinit bracket each game instead.
static void *openCore(const std::string &name, std::string &error) {
    static std::map<std::string, void *> handles;
    auto it = handles.find(name);
    if (it != handles.end()) return it->second;
    NSString *frameworks = NSBundle.mainBundle.privateFrameworksPath;
    NSString *fw = [NSString stringWithFormat:@"%s.framework/%s", name.c_str(), name.c_str()];
    NSString *path = [frameworks stringByAppendingPathComponent:fw];
    void *handle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        const char *reason = dlerror();
        error = std::string("could not open the ") + name + " core" + (reason ? std::string(": ") + reason : "");
        return nullptr;
    }
    handles[name] = handle;
    return handle;
}

template <typename T>
static bool resolve(void *handle, const char *symbol, T &out) {
    out = reinterpret_cast<T>(dlsym(handle, symbol));
    return out != nullptr;
}

static bool resolveAPI(void *handle, LibretroAPI &api) {
    return resolve(handle, "retro_init", api.init)
        && resolve(handle, "retro_deinit", api.deinit)
        && resolve(handle, "retro_get_system_info", api.get_system_info)
        && resolve(handle, "retro_get_system_av_info", api.get_system_av_info)
        && resolve(handle, "retro_set_environment", api.set_environment)
        && resolve(handle, "retro_set_video_refresh", api.set_video_refresh)
        && resolve(handle, "retro_set_audio_sample", api.set_audio_sample)
        && resolve(handle, "retro_set_audio_sample_batch", api.set_audio_sample_batch)
        && resolve(handle, "retro_set_input_poll", api.set_input_poll)
        && resolve(handle, "retro_set_input_state", api.set_input_state)
        && resolve(handle, "retro_set_controller_port_device", api.set_controller_port_device)
        && resolve(handle, "retro_load_game", api.load_game)
        && resolve(handle, "retro_unload_game", api.unload_game)
        && resolve(handle, "retro_run", api.run)
        && resolve(handle, "retro_serialize_size", api.serialize_size)
        && resolve(handle, "retro_serialize", api.serialize)
        && resolve(handle, "retro_unserialize", api.unserialize)
        && resolve(handle, "retro_get_memory_data", api.get_memory_data)
        && resolve(handle, "retro_get_memory_size", api.get_memory_size);
}

// MARK: - Callbacks

static void audio_sample(int16_t left, int16_t right) {
    if (!gHost) return;
    const int16_t frame[2] = {left, right};
    appendAudio(gHost, frame, 2);
}

static size_t audio_sample_batch(const int16_t *data, size_t frames) {
    if (gHost && data) appendAudio(gHost, data, frames * 2);
    return frames;
}

static void input_poll(void) {}

static int16_t input_state(unsigned port, unsigned device, unsigned index, unsigned id) {
    if (!gHost || port != 0) return 0;
    if (device == RETRO_DEVICE_JOYPAD) {
        if (id == RETRO_DEVICE_ID_JOYPAD_MASK) return (int16_t)(gHost->joypad & 0xFFFF);
        if (id <= RETRO_DEVICE_ID_JOYPAD_R3) return (gHost->joypad & (1u << id)) ? 1 : 0;
    }
    if (device == RETRO_DEVICE_ANALOG && index == RETRO_DEVICE_INDEX_ANALOG_LEFT) {
        if (id == RETRO_DEVICE_ID_ANALOG_X) return gHost->leftX;
        if (id == RETRO_DEVICE_ID_ANALOG_Y) return gHost->leftY;
    }
    return 0;
}

static void video_refresh(const void *data, unsigned width, unsigned height, size_t pitch) {
    // NULL: the core repeats the previous frame (GET_CAN_DUPE).
    if (!gHost || !data) return;
    if (data == RETRO_HW_FRAME_BUFFER_VALID) {
        // Read back lazily in LibretroHost_Frame so fast-forward only reads the shown frame.
        if (gHost->contextReady) {
            gHost->hwFramePending = true;
            gHost->newFrame = true;
        }
        return;
    }
    if (!width || !height) return;
    gHost->frameW = (int)width;
    gHost->frameH = (int)height;
    convertFrame(gHost->rgba, data, (int)width, (int)height, pitch, gHost->pixelFormat);
    gHost->hwFramePending = false;
    gHost->newFrame = true;
}

static void RETRO_CALLCONV host_log(enum retro_log_level level, const char *fmt, ...) {
    if (level < RETRO_LOG_WARN) return;
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    NSLog(@"RP_LIBRETRO %s: %s", gHost ? gHost->name.c_str() : "?", line);
}

static bool environ_cb(unsigned cmd, void *data) {
    LibretroHost *h = gHost;
    if (!h) return false;
    switch (cmd) {
    case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
        auto *fmt = (const enum retro_pixel_format *)data;
        if (!fmt) return false;
        if (*fmt != RETRO_PIXEL_FORMAT_XRGB8888 && *fmt != RETRO_PIXEL_FORMAT_RGB565 &&
            *fmt != RETRO_PIXEL_FORMAT_0RGB1555) return false;
        h->pixelFormat = *fmt;
        return true;
    }
    case RETRO_ENVIRONMENT_GET_CAN_DUPE:
        if (data) *(bool *)data = true;
        return true;
    case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
        return true;
    case RETRO_ENVIRONMENT_SET_HW_RENDER: {
        auto *cb = (struct retro_hw_render_callback *)data;
        if (!cb) return false;
        if (cb->context_type != RETRO_HW_CONTEXT_OPENGLES2 &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGLES3 &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGLES_VERSION &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGL &&
            cb->context_type != RETRO_HW_CONTEXT_OPENGL_CORE) {
            return false;
        }
        if (!createGL(h)) {
#if !TARGET_OS_SIMULATOR
            return false;
#endif
        }
        cb->get_current_framebuffer = get_current_framebuffer;
        cb->get_proc_address = get_proc_address;
        h->hw = *cb;
        h->hwValid = true;
        return true;
    }
    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
        *(const char **)data = h->systemDir.c_str();
        return true;
    case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
        *(const char **)data = h->saveDir.c_str();
        return true;
    case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
        if (!data) return false;
        *(unsigned *)data = 2;
        return true;
    case RETRO_ENVIRONMENT_GET_LANGUAGE:
        if (!data) return false;
        *(unsigned *)data = RETRO_LANGUAGE_ENGLISH;
        return true;
    case RETRO_ENVIRONMENT_SET_VARIABLES:
        recordVariableDefaults(h->defaults, (const struct retro_variable *)data);
        return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
        recordDefaults(h->defaults, (const struct retro_core_option_definition *)data);
        return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL: {
        auto *intl = (const struct retro_core_options_intl *)data;
        if (intl) recordDefaults(h->defaults, intl->us);
        return true;
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2: {
        auto *opts = (const struct retro_core_options_v2 *)data;
        if (opts) recordDefaults(h->defaults, opts->definitions);
        return true;
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL: {
        auto *intl = (const struct retro_core_options_v2_intl *)data;
        if (intl && intl->us) recordDefaults(h->defaults, intl->us->definitions);
        return true;
    }
    case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
        if (data) *(bool *)data = false;
        return true;
    case RETRO_ENVIRONMENT_GET_VARIABLE: {
        auto *var = (struct retro_variable *)data;
        if (!var || !var->key) return false;
        auto o = h->overrides.find(var->key);
        if (o != h->overrides.end()) { var->value = o->second.c_str(); return true; }
        auto d = h->defaults.find(var->key);
        if (d != h->defaults.end()) { var->value = d->second.c_str(); return true; }
        var->value = nullptr;
        return false;
    }
    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
        auto *cb = (struct retro_log_callback *)data;
        if (!cb) return false;
        cb->log = host_log;
        return true;
    }
    case RETRO_ENVIRONMENT_SET_MESSAGE: {
        auto *msg = (const struct retro_message *)data;
        if (msg && msg->msg) NSLog(@"RP_LIBRETRO %s message: %s", h->name.c_str(), msg->msg);
        return true;
    }
    case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
        auto *av = (const struct retro_system_av_info *)data;
        if (av && av->timing.fps > 1) h->fps = av->timing.fps;
        if (av && av->timing.sample_rate > 1) h->sampleRate = av->timing.sample_rate;
        return true;
    }
    case RETRO_ENVIRONMENT_SET_GEOMETRY:
    case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
    case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
    case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO:
    case RETRO_ENVIRONMENT_SET_MEMORY_MAPS:
    case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
    case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
    case RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS:
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK:
    case RETRO_ENVIRONMENT_SET_CONTENT_INFO_OVERRIDE:
    case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
        return true;
    default:
        return false;
    }
}

// MARK: - Save RAM

static void loadSRAM(LibretroHost *h) {
    h->sramShadow.clear();
    auto *mem = (uint8_t *)h->api.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    const size_t size = h->api.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    if (h->sramPath.empty() || !mem || size == 0) return;
    if (FILE *f = fopen(h->sramPath.c_str(), "rb")) {
        fread(mem, 1, size, f);
        fclose(f);
    }
    h->sramShadow.assign(mem, mem + size);
}

static void flushSRAM(LibretroHost *h) {
    if (!h->loaded) return;
    const auto *mem = (const uint8_t *)h->api.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    const size_t size = h->api.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    if (h->sramPath.empty() || !mem || size == 0) return;
    if (h->sramShadow.size() == size && memcmp(h->sramShadow.data(), mem, size) == 0) return;
    // Nothing was ever written: don't leave an all-zero file behind for games without saves.
    if (h->sramShadow.empty() && std::all_of(mem, mem + size, [](uint8_t b) { return b == 0; })) return;
    const std::string tmp = h->sramPath + ".tmp";
    if (writeFile(tmp.c_str(), mem, size) && rename(tmp.c_str(), h->sramPath.c_str()) == 0) {
        h->sramShadow.assign(mem, mem + size);
    } else {
        remove(tmp.c_str());
    }
}

static void unloadGame(LibretroHost *h) {
    gHost = h;
    if (h->context) [EAGLContext setCurrentContext:h->context];
    if (h->loaded) {
        flushSRAM(h);
        h->api.unload_game();
        h->loaded = false;
    }
    if (h->initialized) {
        h->api.deinit();
        h->initialized = false;
    }
    if (h->hwValid && h->hw.context_destroy && h->context) {
        [EAGLContext setCurrentContext:h->context];
        h->hw.context_destroy();
    }
    h->hwValid = false;
    destroyGL(h);
}

// MARK: - API

LibretroHost* LibretroHost_Create(const char* frameworkName, const char* systemDir, const char* saveDir) {
    if (!frameworkName) return nullptr;
    auto *h = new LibretroHost();
    h->name = frameworkName;
    h->systemDir = systemDir ? systemDir : "";
    h->saveDir = saveDir ? saveDir : "";
    void *handle = openCore(h->name, h->error);
    if (!handle || !resolveAPI(handle, h->api)) {
        NSLog(@"RP_LIBRETRO %s", h->error.empty() ? "missing libretro symbols" : h->error.c_str());
        delete h;
        return nullptr;
    }
    return h;
}

void LibretroHost_Destroy(LibretroHost* h) {
    if (!h) return;
    unloadGame(h);
    if (gHost == h) gHost = nullptr;
    delete h;
}

void LibretroHost_SetOption(LibretroHost* h, const char* key, const char* value) {
    if (h && key && value) h->overrides[key] = value;
}

bool LibretroHost_Load(LibretroHost* h, const char* path, const char* sramPath, const char** errorOut) {
    if (!h || !path) return false;
    unloadGame(h);
    h->error.clear();
    h->sramPath = sramPath ? sramPath : "";
    h->defaults.clear();
    h->audio.clear();
    h->newFrame = false;
    h->pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    gHost = h;

    h->api.set_environment(environ_cb);
    h->api.set_video_refresh(video_refresh);
    h->api.set_audio_sample(audio_sample);
    h->api.set_audio_sample_batch(audio_sample_batch);
    h->api.set_input_poll(input_poll);
    h->api.set_input_state(input_state);
    h->api.init();
    h->initialized = true;

    struct retro_system_info sys {};
    h->api.get_system_info(&sys);
    struct retro_game_info info {};
    info.path = path;
    h->content.clear();
    if (!sys.need_fullpath) {
        if (!readFile(path, h->content)) {
            h->error = "the game file is missing, empty or unreadable";
            if (errorOut) *errorOut = h->error.c_str();
            unloadGame(h);
            return false;
        }
        info.data = h->content.data();
        info.size = h->content.size();
    }
    if (!h->api.load_game(&info)) {
        h->error = "the core could not start this game";
        if (errorOut) *errorOut = h->error.c_str();
        unloadGame(h);
        return false;
    }
    if (h->hwValid && h->hw.context_reset && h->context) {
        [EAGLContext setCurrentContext:h->context];
        h->hw.context_reset();
    }
    h->loaded = true;

    struct retro_system_av_info av {};
    h->api.get_system_av_info(&av);
    if (av.timing.fps > 1) h->fps = av.timing.fps;
    if (av.timing.sample_rate > 1) h->sampleRate = av.timing.sample_rate;
    h->maxAudioSamples = (size_t)(h->sampleRate) & ~(size_t)1; // ~0.5 s of stereo
    h->api.set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
    loadSRAM(h);
    NSLog(@"RP_LIBRETRO %s loaded %s %s: %ux%u @ %.3f fps, %.0f Hz, fullpath=%d, save RAM %zu bytes",
          h->name.c_str(), sys.library_name ?: "?", sys.library_version ?: "",
          av.geometry.base_width, av.geometry.base_height, h->fps, h->sampleRate,
          (int)sys.need_fullpath, h->api.get_memory_size(RETRO_MEMORY_SAVE_RAM));
    return true;
}

void LibretroHost_SetInput(LibretroHost* h, uint32_t joypad, float leftX, float leftY) {
    if (!h) return;
    h->joypad = joypad;
    h->leftX = (int16_t)(std::clamp(leftX, -1.0f, 1.0f) * 32767.0f);
    h->leftY = (int16_t)(-std::clamp(leftY, -1.0f, 1.0f) * 32767.0f);
}

void LibretroHost_RunFrame(LibretroHost* h) {
    if (!h || !h->loaded) return;
    gHost = h;
    if (h->context) {
        [EAGLContext setCurrentContext:h->context];
        if (h->fbo) glBindFramebuffer(GL_FRAMEBUFFER, h->fbo);
    }
    h->api.run();
}

const uint8_t* LibretroHost_Frame(LibretroHost* h, int* outW, int* outH) {
    if (!h || !h->newFrame) return nullptr;
    if (h->hwFramePending && h->contextReady) {
        readBackHWFrame(h);
        h->hwFramePending = false;
    }
    if (h->frameW <= 0 || h->frameH <= 0 || h->rgba.size() < (size_t)h->frameW * (size_t)h->frameH * 4) return nullptr;
    if (outW) *outW = h->frameW;
    if (outH) *outH = h->frameH;
    h->newFrame = false;
    return h->rgba.data();
}

int LibretroHost_ReadAudio(LibretroHost* h, int16_t* out, int maxFrames) {
    if (!h || !out || maxFrames <= 0) return 0;
    const size_t frames = std::min(h->audio.size() / 2, (size_t)maxFrames);
    if (frames == 0) return 0;
    memcpy(out, h->audio.data(), frames * 2 * sizeof(int16_t));
    h->audio.erase(h->audio.begin(), h->audio.begin() + (std::ptrdiff_t)(frames * 2));
    return (int)frames;
}

double LibretroHost_FrameRate(LibretroHost* h) { return h ? h->fps : 60.0; }
double LibretroHost_SampleRate(LibretroHost* h) { return h ? h->sampleRate : 44100.0; }

void LibretroHost_FlushSaveData(LibretroHost* h) {
    if (!h) return;
    gHost = h;
    flushSRAM(h);
}

bool LibretroHost_SaveState(LibretroHost* h, const char* path) {
    if (!h || !h->loaded || !path) return false;
    gHost = h;
    if (h->context) [EAGLContext setCurrentContext:h->context];
    const size_t size = h->api.serialize_size();
    if (!size) return false;
    std::vector<uint8_t> buf(size);
    return h->api.serialize(buf.data(), size) && writeFile(path, buf.data(), size);
}

bool LibretroHost_LoadState(LibretroHost* h, const char* path) {
    if (!h || !h->loaded || !path) return false;
    gHost = h;
    if (h->context) [EAGLContext setCurrentContext:h->context];
    std::vector<uint8_t> buf;
    const size_t expected = h->api.serialize_size();
    if (!readFile(path, buf) || expected == 0 || buf.size() > expected) return false;
    // mupen's retro_unserialize returns true even when the load job fails: reject wrong size or
    // non-"M64+SAVE" 1.x headers before handing the buffer to the core.
    if (h->name == "mupen64plus") {
        if (buf.size() != expected || buf.size() < 10 ||
            memcmp(buf.data(), "M64+SAVE", 8) != 0 || buf[8] != 0x00 || buf[9] != 0x01) {
            return false;
        }
    }
    return h->api.unserialize(buf.data(), buf.size());
}
