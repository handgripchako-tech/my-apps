/* 変換の打ち切り。曲を切り替えたとき、アプリが render_abort(1) を呼ぶ */
#ifndef RENDER_H
#define RENDER_H
#ifdef __cplusplus
extern "C" {
#endif
extern volatile int render_abort_flag;
#define RENDER_ABORTED 4
#ifdef __cplusplus
}
#endif
#endif
