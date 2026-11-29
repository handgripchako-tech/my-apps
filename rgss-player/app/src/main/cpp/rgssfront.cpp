// mkxp-z（ツクールXP/VX/VXA の libretro コア）を動かす最小の「枠」（フロントエンド）。
// RetroArch と違い、描画先（FBO）は RGBA8 のテクスチャで作る（Adreno で BGRA の FBO が作れず落ちたため）。
// 画面は EGL(OpenGL ES 3) で自前描画、音は AAudio、入力は JNI 経由。
// すべてのコア呼び出しは 1 本の実行スレッド（GL コンテキストを持つ）で行う。
#include <jni.h>
#include <android/log.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <aaudio/AAudio.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <dlfcn.h>
#include <signal.h>
#include <unwind.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>

#include <atomic>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <map>
#include <mutex>
#include <string>

#include "libretro.h"

#define TAG "rgssfront"

namespace {

// ---- ログ（logcat と ファイルの両方へ） ----
FILE *g_logf = nullptr;
std::mutex g_logMu;

void logv(int pr, const char *fmt, va_list ap) {
  va_list ap2;
  va_copy(ap2, ap);
  __android_log_vprint(pr, TAG, fmt, ap);
  std::lock_guard<std::mutex> lk(g_logMu);
  if (g_logf) {
    static timespec t0{};
    timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (t0.tv_sec == 0) t0 = now;
    fprintf(g_logf, "[%7.2f] ", (now.tv_sec - t0.tv_sec) + (now.tv_nsec - t0.tv_nsec) / 1e9);
    vfprintf(g_logf, fmt, ap2);
    size_t n = strlen(fmt);
    if (n == 0 || fmt[n - 1] != '\n') fputc('\n', g_logf);
    fflush(g_logf);
  }
  va_end(ap2);
}
void LOGI(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  logv(ANDROID_LOG_INFO, fmt, ap);
  va_end(ap);
}
void LOGE(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  logv(ANDROID_LOG_ERROR, fmt, ap);
  va_end(ap);
}
void RETRO_CALLCONV logCb(enum retro_log_level level, const char *fmt, ...) {
  if (level == RETRO_LOG_DEBUG) return;  // 量が多すぎるので捨てる
  va_list ap;
  va_start(ap, fmt);
  logv(level == RETRO_LOG_ERROR ? ANDROID_LOG_ERROR : ANDROID_LOG_INFO, fmt, ap);
  va_end(ap);
}

// ---- 落ちたときに、どこで落ちたかを記録に残す ----
struct BtState { void **cur, **end; };
_Unwind_Reason_Code btCb(struct _Unwind_Context *ctx, void *arg) {
  BtState *st = (BtState *)arg;
  uintptr_t pc = _Unwind_GetIP(ctx);
  if (pc) {
    if (st->cur == st->end) return _URC_END_OF_STACK;
    *st->cur++ = (void *)pc;
  }
  return _URC_NO_REASON;
}
struct sigaction g_oldSa[32];
void onCrash(int sig, siginfo_t *si, void *uc) {
  if (g_logf) {
    fprintf(g_logf, "*** crash: signal %d addr %p\n", sig, si ? si->si_addr : nullptr);
    void *buf[40];
    BtState st{buf, buf + 40};
    _Unwind_Backtrace(btCb, &st);
    for (void **p = buf; p < st.cur; p++) {
      Dl_info di;
      if (dladdr(*p, &di) && di.dli_fname) {
        const char *f = strrchr(di.dli_fname, '/');
        fprintf(g_logf, "  %s+0x%lx %s\n", f ? f + 1 : di.dli_fname,
                (unsigned long)((uintptr_t)*p - (uintptr_t)di.dli_fbase), di.dli_sname ? di.dli_sname : "");
      } else {
        fprintf(g_logf, "  %p\n", *p);
      }
    }
    fflush(g_logf);
  }
  sigaction(sig, &g_oldSa[sig], nullptr);
  raise(sig);
}
void installCrashHandler() {
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_sigaction = onCrash;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
  for (int sig : {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE}) sigaction(sig, &sa, &g_oldSa[sig]);
}

// ---- コアの関数 ----
void *g_core = nullptr;
void (*p_set_environment)(retro_environment_t);
void (*p_set_video_refresh)(retro_video_refresh_t);
void (*p_set_audio_sample)(retro_audio_sample_t);
void (*p_set_audio_sample_batch)(retro_audio_sample_batch_t);
void (*p_set_input_poll)(retro_input_poll_t);
void (*p_set_input_state)(retro_input_state_t);
void (*p_init)(void);
void (*p_deinit)(void);
void (*p_get_system_av_info)(struct retro_system_av_info *);
bool (*p_load_game)(const struct retro_game_info *);
void (*p_unload_game)(void);
void (*p_run)(void);

// ---- 状態 ----
std::string g_corePath, g_gamePath, g_sys, g_save;
std::map<std::string, std::string> g_opts;
retro_hw_render_callback *g_hw = nullptr;  // コア側の構造体（ここに関数を書き込む）
bool g_hwDepth = false, g_hwStencil = false;
double g_fps = 60.0;
int g_rate = 44100;
unsigned g_maxW = 640, g_maxH = 480;

// 0=準備中 1=動作中 2=起動失敗 3=終了
std::atomic<int> g_state{0};
std::atomic<bool> g_running{false};
std::atomic<bool> g_paused{false};
std::atomic<bool> g_shutdownReq{false};
std::mutex g_msgMu;
std::string g_msg;  // まだ画面に出していないコアからのメッセージ
void pushMsg(const char *m) {
  if (!m || !*m) return;
  std::lock_guard<std::mutex> lk(g_msgMu);
  if (!g_msg.empty()) g_msg += "\n";
  g_msg += m;
}
pthread_t g_thread;
bool g_threadStarted = false;

// ---- 画面 ----
ANativeWindow *g_pendingWin = nullptr;  // JNI から渡された新しい窓
std::atomic<bool> g_winChanged{false};
std::mutex g_winMu;
EGLDisplay g_dpy = EGL_NO_DISPLAY;
EGLContext g_ctx = EGL_NO_CONTEXT;
EGLConfig g_cfg = nullptr;
EGLSurface g_pbuf = EGL_NO_SURFACE;
EGLSurface g_winSurf = EGL_NO_SURFACE;
ANativeWindow *g_win = nullptr;
GLuint g_fbo = 0, g_tex = 0, g_rb = 0;
unsigned g_fbW = 0, g_fbH = 0;   // テクスチャの大きさ
unsigned g_vidW = 0, g_vidH = 0; // 直近のフレームの大きさ
bool g_haveFrame = false;
GLuint g_prog = 0, g_vao = 0, g_vbo = 0;
GLint g_uTex = -1;
void *g_gles = nullptr;

// ---- 入力 ----
std::atomic<int> g_joy{0};
std::atomic<int> g_speed{1};       // 早送りの倍率
std::atomic<bool> g_muteAudio{false};  // 早送り中の余分なフレームの音は捨てる

// ---- 音 ----
const uint32_t RING = 1 << 15;
int16_t g_ring[RING * 2];
std::atomic<uint32_t> g_wr{0}, g_rd{0};
AAudioStream *g_stream = nullptr;

double nowSec() {
  timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec * 1e-9;
}

// ---- コアの設定（"説明; 既定|他..." の先頭を既定値として覚える） ----
void parseVariables(const struct retro_variable *v) {
  for (; v && v->key; v++) {
    if (!v->value) continue;
    const char *semi = strchr(v->value, ';');
    if (!semi) continue;
    semi++;
    while (*semi == ' ') semi++;
    std::string val(semi);
    size_t bar = val.find('|');
    if (bar != std::string::npos) val = val.substr(0, bar);
    if (!g_opts.count(v->key)) g_opts[v->key] = val;
  }
}

uintptr_t RETRO_CALLCONV getFb() { return g_fbo; }

retro_proc_address_t RETRO_CALLCONV getProc(const char *sym) {
  void *p = (void *)eglGetProcAddress(sym);
  if (!p && g_gles) p = dlsym(g_gles, sym);
  return (retro_proc_address_t)p;
}

bool acceptHw(retro_hw_render_callback *hw) {
  switch (hw->context_type) {
    case RETRO_HW_CONTEXT_OPENGLES3:
    case RETRO_HW_CONTEXT_OPENGLES2:
      break;
    case RETRO_HW_CONTEXT_OPENGLES_VERSION:
      if (hw->version_major != 3 || hw->version_minor > 2) return false;
      break;
    default:
      return false;  // デスクトップ用 OpenGL は無い
  }
  hw->get_current_framebuffer = getFb;
  hw->get_proc_address = getProc;
  g_hw = hw;
  g_hwDepth = hw->depth;
  g_hwStencil = hw->stencil;
  LOGI("HW render accepted: type=%d ver=%u.%u depth=%d stencil=%d", (int)hw->context_type,
       hw->version_major, hw->version_minor, hw->depth, hw->stencil);
  return true;
}

// 新しい形式（v2）の設定一覧から既定値を覚える
void parseOptionsV2(const struct retro_core_options_v2 *o) {
  if (!o || !o->definitions) return;
  for (const retro_core_option_v2_definition *d = o->definitions; d->key; d++) {
    const char *def = d->default_value ? d->default_value : d->values[0].value;
    if (def && !g_opts.count(d->key)) g_opts[d->key] = def;
  }
  // 古い Ruby 向けの互換スクリプトを有効にする（mkxp-z 付属 + プレーヤーが置くもの）
  for (const char *name : {"ruby_classic_wrap.rb", "chako_compat.rb", "chako_cheat.rb"}) {
    static const char hex[] = "0123456789abcdef";
    std::string key = "mkxp-z_preload-";
    for (const char *p = name; *p; p++) {
      key.push_back(hex[(unsigned char)*p / 16]);
      key.push_back(hex[(unsigned char)*p % 16]);
    }
    if (g_opts.count(key)) {
      g_opts[key] = "enabled";
      LOGI("preload enabled: %s", name);
    }
  }
  LOGI("core options: %d", (int)g_opts.size());
}

bool RETRO_CALLCONV envCb(unsigned cmd, void *data) {
  unsigned c = cmd & ~RETRO_ENVIRONMENT_EXPERIMENTAL;
  if (c != RETRO_ENVIRONMENT_GET_VARIABLE && c != RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE &&
      c != RETRO_ENVIRONMENT_GET_CAN_DUPE)
    LOGI("env %u", c);  // どこで止まったか分かるように
  switch (c) {
    case RETRO_ENVIRONMENT_GET_CAN_DUPE:
      *(bool *)data = true;
      return true;
    case RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK:
    case RETRO_ENVIRONMENT_SET_GEOMETRY:
      return true;
    case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
      const retro_system_av_info *av = (const retro_system_av_info *)data;
      if (av->timing.fps > 1.0) g_fps = av->timing.fps;
      return true;
    }
    case RETRO_ENVIRONMENT_SET_MESSAGE: {
      const retro_message *m = (const retro_message *)data;
      LOGI("[message] %s", m && m->msg ? m->msg : "");
      if (m) pushMsg(m->msg);
      return true;
    }
    case RETRO_ENVIRONMENT_SET_MESSAGE_EXT: {
      const retro_message_ext *m = (const retro_message_ext *)data;
      LOGI("[message] %s", m && m->msg ? m->msg : "");
      if (m) pushMsg(m->msg);
      return true;
    }
    case RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION:
      *(unsigned *)data = 1;
      return true;
    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
      *(const char **)data = g_sys.c_str();
      return true;
    case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
      *(const char **)data = g_save.c_str();
      return true;
    case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT:
      return *(retro_pixel_format *)data == RETRO_PIXEL_FORMAT_XRGB8888;
    case RETRO_ENVIRONMENT_SET_HW_RENDER:
      return acceptHw((retro_hw_render_callback *)data);
    case RETRO_ENVIRONMENT_SET_VARIABLES:
      parseVariables((const struct retro_variable *)data);
      return true;
    case RETRO_ENVIRONMENT_GET_VARIABLE: {
      retro_variable *v = (retro_variable *)data;
      auto it = g_opts.find(v->key ? v->key : "");
      if (it == g_opts.end()) return false;
      v->value = it->second.c_str();
      return true;
    }
    case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
      *(bool *)data = false;
      return true;
    case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
      // v2 で受け取る（mkxp-z の古い形式への変換は既定値が無いと落ちるため）
      *(unsigned *)data = 2;
      return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
      parseOptionsV2((const struct retro_core_options_v2 *)data);
      return true;
    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
      ((retro_log_callback *)data)->log = logCb;
      return true;
    case RETRO_ENVIRONMENT_SHUTDOWN:
      LOGI("core requested shutdown");
      g_shutdownReq = true;
      return true;
    // 音は retro_run ごとに受け取る方式、時間はコアに任せる
    case RETRO_ENVIRONMENT_SET_AUDIO_CALLBACK:
    case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK:
    default:
      return false;
  }
}

void RETRO_CALLCONV videoCb(const void *data, unsigned w, unsigned h, size_t) {
  if (data == RETRO_HW_FRAME_BUFFER_VALID && w && h) {
    g_vidW = w;
    g_vidH = h;
    g_haveFrame = true;
  }
  // data==nullptr は前のフレームのまま
}

size_t RETRO_CALLCONV audioBatchCb(const int16_t *d, size_t frames) {
  if (g_muteAudio.load(std::memory_order_relaxed)) return frames;
  uint32_t wr = g_wr.load(std::memory_order_relaxed);
  uint32_t rd = g_rd.load(std::memory_order_acquire);
  uint32_t cap = g_rate / 5;  // 約200ms
  if (cap > RING) cap = RING;
  for (size_t i = 0; i < frames; i++) {
    if (wr - rd >= cap) break;
    g_ring[(wr & (RING - 1)) * 2] = d[i * 2];
    g_ring[(wr & (RING - 1)) * 2 + 1] = d[i * 2 + 1];
    wr++;
  }
  g_wr.store(wr, std::memory_order_release);
  return frames;
}

void RETRO_CALLCONV audioSampleCb(int16_t l, int16_t r) {
  int16_t s[2] = {l, r};
  audioBatchCb(s, 1);
}

void RETRO_CALLCONV pollCb() {}

int16_t RETRO_CALLCONV stateCb(unsigned port, unsigned device, unsigned, unsigned id) {
  if (port != 0 || device != RETRO_DEVICE_JOYPAD) return 0;
  int j = g_joy.load();
  if (id == RETRO_DEVICE_ID_JOYPAD_MASK) return (int16_t)(j & 0xFFFF);
  return id < 16 ? (j >> id) & 1 : 0;
}

// ---- 音の出力 ----
aaudio_data_callback_result_t aaCb(AAudioStream *, void *, void *out, int32_t n) {
  int16_t *o = (int16_t *)out;
  uint32_t rd = g_rd.load(std::memory_order_relaxed);
  uint32_t wr = g_wr.load(std::memory_order_acquire);
  for (int32_t i = 0; i < n; i++) {
    if (rd != wr && !g_paused.load(std::memory_order_relaxed)) {
      o[i * 2] = g_ring[(rd & (RING - 1)) * 2];
      o[i * 2 + 1] = g_ring[(rd & (RING - 1)) * 2 + 1];
      rd++;
    } else {
      o[i * 2] = 0;
      o[i * 2 + 1] = 0;
    }
  }
  g_rd.store(rd, std::memory_order_release);
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

void startAudio() {
  AAudioStreamBuilder *b = nullptr;
  if (AAudio_createStreamBuilder(&b) != AAUDIO_OK) return;
  AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_OUTPUT);
  AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
  AAudioStreamBuilder_setSharingMode(b, AAUDIO_SHARING_MODE_SHARED);
  AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_I16);
  AAudioStreamBuilder_setChannelCount(b, 2);
  AAudioStreamBuilder_setSampleRate(b, g_rate);
  AAudioStreamBuilder_setDataCallback(b, aaCb, nullptr);
  aaudio_result_t r = AAudioStreamBuilder_openStream(b, &g_stream);
  AAudioStreamBuilder_delete(b);
  if (r != AAUDIO_OK) {
    LOGE("AAudio open failed: %s", AAudio_convertResultToText(r));
    g_stream = nullptr;
    return;
  }
  AAudioStream_requestStart(g_stream);
}

void stopAudio() {
  if (g_stream) {
    AAudioStream_requestStop(g_stream);
    AAudioStream_close(g_stream);
    g_stream = nullptr;
  }
}

// ---- GL ----
bool initEgl() {
  g_gles = dlopen("libGLESv3.so", RTLD_NOW | RTLD_LOCAL);
  g_dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
  if (g_dpy == EGL_NO_DISPLAY || !eglInitialize(g_dpy, nullptr, nullptr)) {
    LOGE("eglInitialize failed");
    return false;
  }
  const EGLint attrs[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR,
                          EGL_SURFACE_TYPE, EGL_WINDOW_BIT | EGL_PBUFFER_BIT,
                          EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
                          EGL_NONE};
  EGLint n = 0;
  if (!eglChooseConfig(g_dpy, attrs, &g_cfg, 1, &n) || n < 1) {
    LOGE("eglChooseConfig failed");
    return false;
  }
  for (int minor = 2; minor >= 0 && g_ctx == EGL_NO_CONTEXT; minor--) {
    const EGLint cattrs[] = {EGL_CONTEXT_MAJOR_VERSION_KHR, 3, EGL_CONTEXT_MINOR_VERSION_KHR, minor,
                             EGL_NONE};
    g_ctx = eglCreateContext(g_dpy, g_cfg, EGL_NO_CONTEXT, cattrs);
  }
  if (g_ctx == EGL_NO_CONTEXT) {
    LOGE("eglCreateContext failed");
    return false;
  }
  const EGLint pattrs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
  g_pbuf = eglCreatePbufferSurface(g_dpy, g_cfg, pattrs);
  if (!eglMakeCurrent(g_dpy, g_pbuf, g_pbuf, g_ctx)) {
    LOGE("eglMakeCurrent failed");
    return false;
  }
  LOGI("GL: %s / %s", (const char *)glGetString(GL_RENDERER), (const char *)glGetString(GL_VERSION));
  return true;
}

GLuint compile(GLenum type, const char *src) {
  GLuint s = glCreateShader(type);
  glShaderSource(s, 1, &src, nullptr);
  glCompileShader(s);
  GLint ok = 0;
  glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
  if (!ok) {
    char buf[512];
    glGetShaderInfoLog(s, sizeof buf, nullptr, buf);
    LOGE("shader: %s", buf);
  }
  return s;
}

void initBlit() {
  const char *vs =
      "#version 300 es\n"
      "layout(location=0) in vec2 p; layout(location=1) in vec2 t; out vec2 v;\n"
      "void main(){ v=t; gl_Position=vec4(p,0.0,1.0); }\n";
  const char *fs =
      "#version 300 es\nprecision mediump float;\n"
      "in vec2 v; uniform sampler2D tex; out vec4 o;\n"
      "void main(){ o=vec4(texture(tex,v).rgb,1.0); }\n";
  g_prog = glCreateProgram();
  glAttachShader(g_prog, compile(GL_VERTEX_SHADER, vs));
  glAttachShader(g_prog, compile(GL_FRAGMENT_SHADER, fs));
  glLinkProgram(g_prog);
  g_uTex = glGetUniformLocation(g_prog, "tex");
  glGenVertexArrays(1, &g_vao);
  glGenBuffers(1, &g_vbo);
}

bool initFbo(unsigned w, unsigned h) {
  g_fbW = w;
  g_fbH = h;
  glGenTextures(1, &g_tex);
  glBindTexture(GL_TEXTURE_2D, g_tex);
  glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, w, h);  // ここが RetroArch との違い（BGRA にしない）
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glBindTexture(GL_TEXTURE_2D, 0);
  glGenFramebuffers(1, &g_fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, g_fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, g_tex, 0);
  if (g_hwDepth || g_hwStencil) {
    glGenRenderbuffers(1, &g_rb);
    glBindRenderbuffer(GL_RENDERBUFFER, g_rb);
    glRenderbufferStorage(GL_RENDERBUFFER, g_hwStencil ? GL_DEPTH24_STENCIL8 : GL_DEPTH_COMPONENT24, w, h);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, g_hwStencil ? GL_DEPTH_STENCIL_ATTACHMENT : GL_DEPTH_ATTACHMENT,
                              GL_RENDERBUFFER, g_rb);
    glBindRenderbuffer(GL_RENDERBUFFER, 0);
  }
  GLenum st = glCheckFramebufferStatus(GL_FRAMEBUFFER);
  glClearColor(0, 0, 0, 1);
  glClear(GL_COLOR_BUFFER_BIT);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  LOGI("FBO %ux%u status=0x%04x", w, h, st);
  return st == GL_FRAMEBUFFER_COMPLETE;
}

// 窓の差し替え（実行スレッドで）
void applyWindow() {
  ANativeWindow *nw;
  {
    std::lock_guard<std::mutex> lk(g_winMu);
    nw = g_pendingWin;
    g_pendingWin = nullptr;
    g_winChanged = false;
  }
  eglMakeCurrent(g_dpy, g_pbuf, g_pbuf, g_ctx);
  if (g_winSurf != EGL_NO_SURFACE) {
    eglDestroySurface(g_dpy, g_winSurf);
    g_winSurf = EGL_NO_SURFACE;
  }
  if (g_win) {
    ANativeWindow_release(g_win);
    g_win = nullptr;
  }
  if (nw) {
    g_win = nw;
    g_winSurf = eglCreateWindowSurface(g_dpy, g_cfg, nw, nullptr);
    if (g_winSurf == EGL_NO_SURFACE) LOGE("eglCreateWindowSurface failed 0x%x", eglGetError());
  }
  if (g_winSurf != EGL_NO_SURFACE) {
    eglMakeCurrent(g_dpy, g_winSurf, g_winSurf, g_ctx);
    eglSwapInterval(g_dpy, 0);
  }
}

void present() {
  if (g_winSurf == EGL_NO_SURFACE || !g_haveFrame) return;
  EGLint sw = 0, sh = 0;
  eglQuerySurface(g_dpy, g_winSurf, EGL_WIDTH, &sw);
  eglQuerySurface(g_dpy, g_winSurf, EGL_HEIGHT, &sh);
  if (sw <= 0 || sh <= 0) return;

  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  glViewport(0, 0, sw, sh);
  glDisable(GL_BLEND);
  glDisable(GL_SCISSOR_TEST);
  glDisable(GL_DEPTH_TEST);
  glDisable(GL_STENCIL_TEST);
  glDisable(GL_CULL_FACE);
  glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
  glClearColor(0, 0, 0, 1);
  glClear(GL_COLOR_BUFFER_BIT);

  // 縦横比を保って中央に（整数倍にはしない）
  float sx = (float)sw / g_vidW, sy = (float)sh / g_vidH;
  float s = sx < sy ? sx : sy;
  float w = g_vidW * s / sw, h = g_vidH * s / sh;
  float u = (float)g_vidW / g_fbW, v = (float)g_vidH / g_fbH;
  // コアは「左上が原点」で描く（bottom_left_origin=false）ので、テクスチャの v=0 が画面の上
  const float q[] = {-w, h, 0, 0, -w, -h, 0, v, w, h, u, 0, w, -h, u, v};
  glUseProgram(g_prog);
  glBindVertexArray(g_vao);
  glBindBuffer(GL_ARRAY_BUFFER, g_vbo);
  glBufferData(GL_ARRAY_BUFFER, sizeof q, q, GL_STREAM_DRAW);
  glEnableVertexAttribArray(0);
  glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 16, (void *)0);
  glEnableVertexAttribArray(1);
  glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 16, (void *)8);
  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_2D, g_tex);
  glUniform1i(g_uTex, 0);
  glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
  // コアの邪魔にならないよう戻しておく
  glBindTexture(GL_TEXTURE_2D, 0);
  glBindBuffer(GL_ARRAY_BUFFER, 0);
  glBindVertexArray(0);
  glUseProgram(0);
  eglSwapBuffers(g_dpy, g_winSurf);
}

bool loadCore() {
  g_core = dlopen(g_corePath.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (!g_core) {
    LOGE("dlopen failed: %s", dlerror());
    return false;
  }
#define SYM(n)                                   \
  *(void **)&p_##n = dlsym(g_core, "retro_" #n); \
  if (!p_##n) {                                  \
    LOGE("symbol missing: retro_%s", #n);        \
    return false;                                \
  }
  SYM(set_environment)
  SYM(set_video_refresh)
  SYM(set_audio_sample)
  SYM(set_audio_sample_batch)
  SYM(set_input_poll)
  SYM(set_input_state)
  SYM(init)
  SYM(deinit)
  SYM(get_system_av_info)
  SYM(load_game)
  SYM(unload_game)
  SYM(run)
#undef SYM
  p_set_environment(envCb);
  p_set_video_refresh(videoCb);
  p_set_audio_sample(audioSampleCb);
  p_set_audio_sample_batch(audioBatchCb);
  p_set_input_poll(pollCb);
  p_set_input_state(stateCb);
  p_init();
  LOGI("core initialized");

  retro_game_info gi;
  memset(&gi, 0, sizeof gi);
  gi.path = g_gamePath.c_str();
  LOGI("loading: %s", g_gamePath.c_str());
  if (!p_load_game(&gi)) {
    LOGE("retro_load_game failed");
    return false;
  }
  if (!g_hw) {
    LOGE("core did not request a GLES context");
    return false;
  }
  retro_system_av_info av;
  memset(&av, 0, sizeof av);
  p_get_system_av_info(&av);
  if (av.timing.fps > 1.0) g_fps = av.timing.fps;
  if (av.timing.sample_rate > 8000.0) g_rate = (int)av.timing.sample_rate;
  g_maxW = av.geometry.max_width > 0 ? av.geometry.max_width : 640;
  g_maxH = av.geometry.max_height > 0 ? av.geometry.max_height : 480;
  LOGI("loaded: fps=%.2f rate=%d base=%ux%u max=%ux%u", g_fps, g_rate, av.geometry.base_width,
       av.geometry.base_height, g_maxW, g_maxH);
  return true;
}

void *mainLoop(void *) {
  if (!initEgl() || !loadCore()) {
    g_state = 2;
    return nullptr;
  }
  // 解像度の変更（Graphics.resize_screen）に備えて余裕を持たせる
  unsigned fw = g_maxW < 1280 ? 1280 : g_maxW, fh = g_maxH < 960 ? 960 : g_maxH;
  if (!initFbo(fw, fh)) {
    g_state = 2;
    return nullptr;
  }
  initBlit();
  if (g_hw->context_reset) g_hw->context_reset();
  startAudio();
  g_state = 1;
  LOGI("running");

  double next = nowSec();
  while (g_running.load() && !g_shutdownReq.load()) {
    if (g_winChanged.load()) applyWindow();
    if (g_paused.load()) {
      usleep(30000);
      next = nowSec();
      continue;
    }
    if (g_winSurf == EGL_NO_SURFACE) eglMakeCurrent(g_dpy, g_pbuf, g_pbuf, g_ctx);
    {
      // 起動の遅さを調べるため、最初のうちは重いフレームを記録する
      static unsigned frame = 0;
      double t = nowSec();
      p_run();
      // 早送り: 1回の表示の間に何フレームか余分に進める（その分の音は捨てる）
      int sp = g_speed.load();
      if (sp > 1) {
        g_muteAudio = true;
        for (int k = 1; k < sp && g_running.load(); k++) p_run();
        g_muteAudio = false;
      }
      double dt = nowSec() - t;
      frame++;
      if (frame <= 3600 && dt > 0.1 * sp) LOGI("frame %u: run %.2fs", frame, dt);
      if (frame == 60 || frame == 600 || frame == 1800) LOGI("frame %u reached", frame);
    }
    present();
    next += 1.0 / g_fps;
    double now = nowSec();
    if (next > now) {
      usleep((useconds_t)((next - now) * 1e6));
    } else if (now - next > 0.25) {
      next = now;
    }
  }
  stopAudio();
  if (g_hw && g_hw->context_destroy) g_hw->context_destroy();
  p_unload_game();
  p_deinit();
  g_state = 3;
  LOGI("stopped");
  return nullptr;
}

std::string jstr(JNIEnv *env, jstring s) {
  if (!s) return "";
  const char *c = env->GetStringUTFChars(s, nullptr);
  std::string r(c ? c : "");
  if (c) env->ReleaseStringUTFChars(s, c);
  return r;
}

}  // namespace

extern "C" {

JNIEXPORT void JNICALL Java_com_chako_rgss_Native_nStart(JNIEnv *env, jclass, jstring core, jstring game,
                                                          jstring sys, jstring save, jstring log) {
  if (g_threadStarted) return;
  g_corePath = jstr(env, core);
  g_gamePath = jstr(env, game);
  g_sys = jstr(env, sys);
  g_save = jstr(env, save);
  std::string lp = jstr(env, log);
  if (!lp.empty()) g_logf = fopen(lp.c_str(), "w");
  installCrashHandler();
  LOGI("rgss-player start");
  g_running = true;
  g_threadStarted = pthread_create(&g_thread, nullptr, mainLoop, nullptr) == 0;
}

JNIEXPORT jint JNICALL Java_com_chako_rgss_Native_nState(JNIEnv *, jclass) {
  int s = g_state.load();
  if (s == 1 && g_shutdownReq.load()) return 3;
  return s;
}

JNIEXPORT jstring JNICALL Java_com_chako_rgss_Native_nTakeMessage(JNIEnv *env, jclass) {
  std::string m;
  {
    std::lock_guard<std::mutex> lk(g_msgMu);
    m.swap(g_msg);
  }
  return m.empty() ? nullptr : env->NewStringUTF(m.c_str());
}

JNIEXPORT void JNICALL Java_com_chako_rgss_Native_nSetSpeed(JNIEnv *, jclass, jint n) {
  g_speed = n < 1 ? 1 : (n > 8 ? 8 : n);
  LOGI("speed x%d", (int)g_speed.load());
}

JNIEXPORT void JNICALL Java_com_chako_rgss_Native_nPause(JNIEnv *, jclass, jboolean p) { g_paused = p; }

JNIEXPORT void JNICALL Java_com_chako_rgss_Native_nStop(JNIEnv *, jclass) {
  g_running = false;
  if (g_threadStarted) {
    pthread_join(g_thread, nullptr);
    g_threadStarted = false;
  }
}

JNIEXPORT void JNICALL Java_com_chako_rgss_Native_nSetSurface(JNIEnv *env, jclass, jobject surface) {
  std::lock_guard<std::mutex> lk(g_winMu);
  if (g_pendingWin) ANativeWindow_release(g_pendingWin);
  g_pendingWin = surface ? ANativeWindow_fromSurface(env, surface) : nullptr;
  g_winChanged = true;
}

// 窓が消える前に、実行スレッドが手放すのを待つ（最大 1 秒）
JNIEXPORT void JNICALL Java_com_chako_rgss_Native_nWaitSurface(JNIEnv *, jclass) {
  for (int i = 0; i < 100 && g_winChanged.load() && g_state.load() <= 1 && g_threadStarted; i++) usleep(10000);
}

JNIEXPORT void JNICALL Java_com_chako_rgss_Native_nJoy(JNIEnv *, jclass, jint id, jboolean down) {
  if (id < 0 || id > 15) return;
  if (down) g_joy.fetch_or(1 << id);
  else g_joy.fetch_and(~(1 << id));
}

}  // extern "C"
