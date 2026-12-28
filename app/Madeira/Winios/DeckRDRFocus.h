// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
// Included by Winios.m. A click has a separate, short-lived request. It never
// writes the menu's refresh bit, window list or pending command.
#include <string.h>

enum { DECK_CLICK = 1, DECK_SURVEY, DECK_FRONT };
#define DECK_FOCUS_TTL_NS 250000000ull
typedef struct {
    uint64_t serial, start;
    uintptr_t game, helper;
    unsigned game_pid, helper_pid, generation;
    int slot, x, y;
} DeckFocus;
static DeckFocus deck_focus; // g_winlist_lock, never held across Wine queries
static _Atomic uint64_t deck_focus_session;
static _Atomic int deck_focus_state;
static _Thread_local uint64_t deck_focus_scan, deck_focus_offer;

static int deck_focus_opt_in(void) {
    const char *v;
    if (!(v = getenv("MADEIRA_STEAM_HOST_APPID")) || strcmp(v, "1174180") ||
        !(v = getenv("MADEIRA_DOCK_SESSION")) || strcmp(v, "1") ||
        !(v = getenv("MADEIRA_STEAM_HOST_LAUNCH")) || strcmp(v, "1") ||
        !(v = getenv("MADEIRA_EXE")) || strcmp(v, "explorer.exe") ||
        ((v = getenv("MADEIRA_DOCK_INSTALLS_SESSION")) && !strcmp(v, "1")) ||
        !(v = getenv("MADEIRA_CFG_GAME")) || !*v) return 0;
    // Use the runtime's own parser, but only the active game file. No global fallback.
    char value[4], *scratch = malloc(MADEIRA_CFG_MAX);
    if (!scratch) return 0;
    int ok = madeira_cfg__scan(v, "rdr2-minimized-focus", value, sizeof value, scratch) == 1 &&
             !strcmp(value, "1");
    free(scratch);
    return ok;
}

static void deck_focus_cancel(void) {
    if (!atomic_load_explicit(&deck_focus_state, memory_order_relaxed)) return;
    pthread_mutex_lock(&g_winlist_lock);
    atomic_store(&deck_focus_state, 0);
    pthread_mutex_unlock(&g_winlist_lock);
}

static void deck_focus_reset(void) {
    pthread_mutex_lock(&g_winlist_lock);
    uint64_t generation = (atomic_load(&deck_focus_session) | 1u) + 1u;
    atomic_store(&deck_focus_session, generation);
    atomic_store(&deck_focus_state, 0);
    pthread_mutex_unlock(&g_winlist_lock);
    if (deck_focus_opt_in())
        atomic_compare_exchange_strong(&deck_focus_session, &generation, generation + 1u);
}

static int deck_focus_menu(void) {
    return atomic_load(&g_winlist_wanted) || atomic_load(&g_wincmd_hwnd);
}

static void deck_focus_arm(uint64_t session, uint64_t start, uintptr_t game, int x, int y) {
    int slot = winios_swapchain_hwnd((void *)game);
    if (!(session & 1) || !slot) return;
    pthread_mutex_lock(&g_winlist_lock);
    if (session == atomic_load(&deck_focus_session) && !deck_focus_menu() &&
        winios_winlist_now_ns() - start <= DECK_FOCUS_TTL_NS) {
        deck_focus = (DeckFocus){ .serial = deck_focus.serial + 1, .start = start,
            .game = game, .slot = slot, .generation = winios_swapchain_slot_generation(slot - 1),
            .x = x, .y = y };
        atomic_store(&deck_focus_state, DECK_CLICK);
    }
    pthread_mutex_unlock(&g_winlist_lock);
}

static int deck_focus_valid_locked(uint64_t serial, int state) {
    if (!state || deck_focus.serial != serial || atomic_load(&deck_focus_state) != state) return 0;
    if (!deck_focus_menu() && winios_winlist_now_ns() - deck_focus.start <= DECK_FOCUS_TTL_NS) return 1;
    atomic_store(&deck_focus_state, 0);
    return 0;
}

static int deck_focus_name(const char *image, const char *name) {
    const char *end = memchr(image, 0, WINIOS_CENSUS_IMAGE);
    if (!end || end == image + WINIOS_CENSUS_IMAGE - 1) return 0;
    const char *base = strrchr(image, '\\');
    return base && !strcmp(base + 1, name);
}

// On the Wine event pump, validate the live windows before asking for a
// one-shot list, and again on the target's owning thread before consumption.
static int deck_focus_live(DeckFocus *p, int initial) {
    uint32_t saved = RtlGetLastWin32Error();
    void *front = NtUserGetForegroundWindow(), *game = (void *)p->game;
    unsigned fp, gp, style;
    char image[WINIOS_CENSUS_IMAGE];
    int ok = front && front != game && winios_drv_census_owner(front, &fp, &style) && fp &&
        (style & WINIOS_WS_MINIMIZE) && !(style & 0x08000000u) &&
        winios_drv_process_image(fp, image, sizeof image) && deck_focus_name(image, "socialclubhelper.exe") &&
        winios_drv_census_owner(game, &gp, &style) && gp && gp != fp &&
        (style & (WINIOS_WS_VISIBLE | WINIOS_WS_MINIMIZE | 0x08000000u)) == WINIOS_WS_VISIBLE &&
        winios_drv_process_image(gp, image, sizeof image) && deck_focus_name(image, "rdr2.exe") &&
        winios_swapchain_hwnd(game) == p->slot &&
        winios_swapchain_slot_generation(p->slot - 1) == p->generation &&
        front == NtUserGetForegroundWindow();
    if (ok && initial) { p->helper = (uintptr_t)front; p->helper_pid = fp; p->game_pid = gp; }
    RtlSetLastWin32Error(saved);
    return ok && p->helper == (uintptr_t)front && fp == p->helper_pid && gp == p->game_pid;
}

static int deck_focus_take(void) {
    pthread_mutex_lock(&g_winlist_lock);
    DeckFocus request = deck_focus;
    int take = deck_focus_valid_locked(request.serial, DECK_CLICK);
    if (take) atomic_store(&deck_focus_state, DECK_SURVEY);
    pthread_mutex_unlock(&g_winlist_lock);
    if (!take) return 0;
    int ok = deck_focus_live(&request, 1);
    pthread_mutex_lock(&g_winlist_lock);
    if (deck_focus_valid_locked(request.serial, DECK_SURVEY)) {
        if (ok) { deck_focus = request; deck_focus_scan = request.serial; }
        else atomic_store(&deck_focus_state, 0);
    }
    pthread_mutex_unlock(&g_winlist_lock);
    return deck_focus_scan != 0;
}

// A full list may be truncated. Decline other visible game windows, live
// helper dialogs and any overlapping window, including unknown owners.
static int deck_focus_match(const struct winios_listed_window *list, int n) {
    if (!list || n < 2 || n >= WINIOS_WINLIST_MAX) return 0;
    int front = 0, game = 0;
    for (int i = 0; i < n; ++i) {
        const struct winios_listed_window *w = list + i;
        if (w->foreground) {
            if (w->hwnd != deck_focus.helper || w->pid != deck_focus.helper_pid ||
                !w->minimized || w->visible || !deck_focus_name(w->image, "socialclubhelper.exe")) return 0;
            ++front;
        }
        if (!w->visible) continue;
        if (!w->pid || !w->image[0] || !memchr(w->image, 0, WINIOS_CENSUS_IMAGE - 1)) return 0;
        int hit = deck_focus.x >= w->x && deck_focus.y >= w->y &&
            (int64_t)deck_focus.x - w->x < w->w && (int64_t)deck_focus.y - w->y < w->h;
        if (deck_focus_name(w->image, "rdr2.exe")) {
            if (w->hwnd != deck_focus.game || w->pid != deck_focus.game_pid || !hit || w->minimized) return 0;
            ++game;
        } else if (hit || deck_focus_name(w->image, "socialclubhelper.exe")) return 0;
    }
    return front == 1 && game == 1;
}

static int deck_focus_peek(unsigned long long *hwnd, int *kind) {
    pthread_mutex_lock(&g_winlist_lock);
    int state = atomic_load(&deck_focus_state);
    if (deck_focus_valid_locked(deck_focus.serial, state) && state == DECK_FRONT) {
        deck_focus_offer = deck_focus.serial;
        *hwnd = deck_focus.game;
        *kind = WINIOS_WINCMD_FRONT;
    }
    pthread_mutex_unlock(&g_winlist_lock);
    return deck_focus_offer != 0;
}

static int deck_focus_consume(unsigned long long hwnd) {
    uint64_t offer = deck_focus_offer;
    deck_focus_offer = 0;
    pthread_mutex_lock(&g_winlist_lock);
    DeckFocus request = deck_focus;
    int ready = request.game == hwnd && deck_focus_valid_locked(offer, DECK_FRONT);
    pthread_mutex_unlock(&g_winlist_lock);
    if (!ready) return 0;
    int ok = deck_focus_live(&request, 0);
    pthread_mutex_lock(&g_winlist_lock);
    ready = deck_focus_valid_locked(offer, DECK_FRONT);
    if (ready) atomic_store(&deck_focus_state, 0);
    pthread_mutex_unlock(&g_winlist_lock);
    return ready && ok;
}
