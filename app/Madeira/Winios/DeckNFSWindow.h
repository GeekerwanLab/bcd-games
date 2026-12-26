// SPDX-License-Identifier: GPL-3.0-only
#ifndef IDECK_NFS_WINDOW_H
#define IDECK_NFS_WINDOW_H

#include <stdint.h>
#include <stdatomic.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// Included in Winios.m. Wine calls stay on Wine threads. The rendering
// thread only signals that the hidden swapchain has produced drawables.
extern void *NtUserGetForegroundWindow(void);
extern int32_t NtUserShowWindowAsync(void *, int32_t);
extern uint32_t RtlGetLastWin32Error(void);
extern void RtlSetLastWin32Error(uint32_t);

typedef struct {
    uintptr_t hwnd;
    unsigned pid;
    uint64_t shown;
    int hidden, draws, finished;
} DeckNFSWindow;

static pthread_mutex_t deck_nfs_lock = PTHREAD_MUTEX_INITIALIZER;
static DeckNFSWindow deck_nfs;
static _Atomic(uintptr_t) deck_nfs_drawing;
static _Atomic(int) deck_nfs_pending;

static uint64_t deck_nfs_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000 + (uint64_t)t.tv_nsec / 1000000;
}

static void deck_nfs_finish_locked(void) {
    deck_nfs.finished = 1;
    atomic_store(&deck_nfs_drawing, 0);
    atomic_store(&deck_nfs_pending, 0);
}

static void deck_nfs_reset(void) {
    pthread_mutex_lock(&deck_nfs_lock);
    deck_nfs_finish_locked();
    deck_nfs = (DeckNFSWindow){0};
    pthread_mutex_unlock(&deck_nfs_lock);
}

static void deck_nfs_destroy(void *hwnd) {
    pthread_mutex_lock(&deck_nfs_lock);
    if (deck_nfs.hwnd && deck_nfs.hwnd == (uintptr_t)hwnd) deck_nfs_finish_locked();
    pthread_mutex_unlock(&deck_nfs_lock);
}

static int deck_nfs_owner(void *hwnd, unsigned *pid, unsigned expected) {
    unsigned style = 0;
    char image[512];
    if (!winios_drv_census_owner(hwnd, pid, &style) || style != expected || !*pid ||
        !winios_drv_process_image(*pid, image, sizeof(image))) return 0;
    // The Wine census returns a lower-case, backslash-delimited image path.
    const char *file = strrchr(image, '\\');
    return file && !strcmp(file + 1, "nfs13.exe");
}

// Most Wanted (2012) enters fullscreen with WS_VISIBLE | WS_CLIPSIBLINGS,
// immediately restores the old *hidden* captioned style, then keeps drawing.
// Never treat a minimized, disabled or initially invisible window as this case.
static void deck_nfs_frame(void *hwnd, int x, int y, int w, int h, int visible) {
    if (!hwnd || !winios_swapchain_hwnd(hwnd)) return;
    const char *enabled = getenv("MADEIRA_NFS13_WINDOW");
    if (!enabled || strcmp(enabled, "1")) return;
    uint32_t error = RtlGetLastWin32Error();
    unsigned pid = 0;
    int match = x == 0 && y == 0 && w >= 640 && h >= 360 &&
                deck_nfs_owner(hwnd, &pid, visible ? 0x14000000u : 0x04ca0000u);
    uint64_t now = deck_nfs_ms();
    pthread_mutex_lock(&deck_nfs_lock);
    if (!deck_nfs.finished) {
        if (!deck_nfs.hwnd && visible && match) {
            deck_nfs.hwnd = (uintptr_t)hwnd;
            deck_nfs.pid = pid;
            deck_nfs.shown = now;
        } else if (deck_nfs.hwnd == (uintptr_t)hwnd) {
            if (!match || pid != deck_nfs.pid || now - deck_nfs.shown > 2000 || (visible && deck_nfs.hidden)) {
                deck_nfs_finish_locked();
            } else if (!visible && !deck_nfs.hidden) {
                deck_nfs.hidden = 1;
                atomic_store(&deck_nfs_drawing, (uintptr_t)hwnd);
            }
        }
    }
    pthread_mutex_unlock(&deck_nfs_lock);
    RtlSetLastWin32Error(error);
}

static void deck_nfs_drawable(uintptr_t hwnd) {
    if (!hwnd || atomic_load_explicit(&deck_nfs_drawing, memory_order_relaxed) != hwnd) return;
    pthread_mutex_lock(&deck_nfs_lock);
    if (!deck_nfs.finished && deck_nfs.hidden && deck_nfs.hwnd == hwnd && ++deck_nfs.draws == 3) {
        atomic_store(&deck_nfs_drawing, 0);
        atomic_store(&deck_nfs_pending, 1);
    }
    pthread_mutex_unlock(&deck_nfs_lock);
}

// Only one Wine event pump claims the request. Recheck the live owner, style
// and focus outside the lock. An ordinary SW_SHOW updates Wine's visibility,
// window list and input routing together. Never make a hidden layer visible
// behind Wine's back or take focus from another program.
static void deck_nfs_poll(void) {
    if (!atomic_load_explicit(&deck_nfs_pending, memory_order_relaxed)) return;
    pthread_mutex_lock(&deck_nfs_lock);
    DeckNFSWindow request = deck_nfs;
    int ready = atomic_load(&deck_nfs_pending);
    if (ready) deck_nfs_finish_locked();
    pthread_mutex_unlock(&deck_nfs_lock);
    if (!ready || deck_nfs_ms() - request.shown > 30000) return;
    uint32_t error = RtlGetLastWin32Error();
    void *hwnd = (void *)request.hwnd;
    unsigned pid = 0;
    if (winios_swapchain_hwnd(hwnd) && deck_nfs_owner(hwnd, &pid, 0x04ca0000u) && pid == request.pid) {
        void *front = NtUserGetForegroundWindow();
        if (!front || front == hwnd) NtUserShowWindowAsync(hwnd, 5 /* SW_SHOW */);
    }
    RtlSetLastWin32Error(error);
}
#endif
