// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdatomic.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "window.inc"

typedef void *HWND;
typedef uintptr_t UINT_PTR;
#define WINIOS_WS_VISIBLE 0x10000000u
#define WINIOS_WS_MINIMIZE 0x20000000u
#define WS_MINIMIZE WINIOS_WS_MINIMIZE
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include "madeira_cfg.h"
#pragma clang diagnostic pop
static uint64_t test_ns;
static unsigned slot_gen=42, game_style=WINIOS_WS_VISIBLE, helper_style=WINIOS_WS_MINIMIZE;
static unsigned helperpid=44, gamepid=55;
static const char *game_image="c:\\games\\rdr2.exe", *helper_image="c:\\tools\\socialclubhelper.exe";
static HWND front=(HWND)2;
static _Thread_local uint32_t last_error;
static _Atomic int owner_checks, enumerations, brings, top, posted;
static uint32_t RtlGetLastWin32Error(void) { return last_error; }
static void RtlSetLastWin32Error(uint32_t e) { last_error=e; }
static HWND NtUserGetForegroundWindow(void) { last_error=101; return front; }
static int winios_swapchain_hwnd(void *h) { return h==(HWND)1 || h==(HWND)3; }
static unsigned winios_swapchain_slot_generation(int slot) { return slot==0 ? slot_gen : 0; }
static int winios_drv_census_owner(HWND h,unsigned *pid,unsigned *style) {
    ++owner_checks;
    *pid=h==(HWND)2 ? helperpid : gamepid;
    *style=h==(HWND)2 ? helper_style : game_style;
    return h==(HWND)1 || h==(HWND)2;
}
static int winios_drv_process_image(unsigned pid, char *out, unsigned size) {
    snprintf(out,size,"%s",pid==helperpid ? helper_image : game_image);
    return 1;
}
#include "menu.inc"

@interface DeckLayer : NSObject
@property(nonatomic) BOOL hidden;
@property(nonatomic, strong) id superlayer;
@property(nonatomic, strong) id window;
@end
@implementation DeckLayer
@end
#define CALayer DeckLayer
@interface NSValue (FakeRect)
- (CGRect)CGRectValue;
@end
@implementation NSValue (FakeRect)
- (CGRect)CGRectValue { return self.rectValue; }
@end
static DeckLayer *g_compositor_view, *game_layer, *metal_layer;
static NSMutableDictionary<NSNumber *, DeckLayer *> *g_metal_layers, *g_layers;
static NSMutableDictionary<NSNumber *, NSValue *> *g_client_rects;
static BOOL g_comp_game;
static int g_compositor_backgrounded;
static int winios_pointer_map_apply(int *x,int *y) { (void)x; (void)y; return 0; }
#include "q.inc"
#include "click.inc"

static struct winios_listed_window windows[WINIOS_WINLIST_MAX];
static int nw;
static void setup(void) {
    nw=2;
    windows[0]=(struct winios_listed_window){.hwnd=2,.pid=44,.foreground=1,.minimized=1,.image="c:\\tools\\socialclubhelper.exe"};
    windows[1]=(struct winios_listed_window){.hwnd=1,.pid=55,.visible=1,.x=0,.y=0,.w=1024,.h=768,.image="c:\\games\\rdr2.exe"};
}
static void ios_window_menu_list(void) { ++enumerations; winios_windows_publish(windows,nw); }
static int is_window(HWND h) { return h != NULL; }
static unsigned get_window_thread(HWND h,unsigned *pid) { (void)h; (void)pid; return 1; }
static unsigned GetCurrentThreadId(void) { return 1; }
static unsigned get_window_long(HWND h,int code) { (void)code; return h==(HWND)1 ? game_style : helper_style; }
#define GWL_STYLE 0
#define NtUserPostMessage(...) (++posted)
#define NtUserSetWindowPos(...) (++top)
#define set_foreground_window(...) (++brings)
#define dprintf(...) ((void)0)
#include "poll.inc"
#undef dprintf

static void config(const char *content) {
    FILE *f=fopen("game.cfg","w");
    assert(f && fputs(content,f)>=0 && !fclose(f));
    deck_focus_reset();
}
static unsigned click_flags=MOUSEEVENTF_LEFTDOWN|MOUSEEVENTF_MOVE|MOUSEEVENTF_ABSOLUTE;
static void click(void) {
    unsigned before=g_input_q.head;
    winios_q_push_ev(WINIOS_EV_MOUSE,100,125,click_flags,0);
    assert(g_input_q.head==before+1 && g_input_q.buf[before].flags==click_flags);
}
static void ready(void) {
    click();
    assert(winios_windows_wanted());
    ios_window_menu_poll();
    assert(atomic_load(&deck_focus_state)==DECK_FRONT);
}

static void *poll_thread(void *unused) {
    (void)unused;
    ios_window_menu_poll();
    return NULL;
}
static void *off_main(void *unused) {
    (void)unused;
    click();
    return NULL;
}
static void run(void) {
    g_compositor_view=[DeckLayer new]; g_compositor_view.window=[NSObject new];
    game_layer=[DeckLayer new]; metal_layer=[DeckLayer new]; metal_layer.superlayer=game_layer;
    g_metal_layers=[@{@1:metal_layer} mutableCopy]; g_layers=[@{@1:game_layer} mutableCopy];
    g_client_rects=[@{@1:[NSValue valueWithRect:NSMakeRect(20,40,1000,700)]} mutableCopy];
    setup();
    const char *keys[]={"MADEIRA_STEAM_HOST_APPID","MADEIRA_DOCK_SESSION","MADEIRA_STEAM_HOST_LAUNCH","MADEIRA_EXE","MADEIRA_CFG_GAME"};
    const char *values[]={"1174180","1","1","explorer.exe","game.cfg"};
    for(unsigned i=0;i<5;i++) setenv(keys[i],values[i],1);
    unsetenv("MADEIRA_DOCK_INSTALLS_SESSION");
    setenv("MADEIRA_DOCS_DIR",".",1);
    FILE *global=fopen("bcd.cfg","w");
    assert(global && fputs("rdr2-minimized-focus = 1\n",global)>=0 && !fclose(global));
    const char *content="rdr2-minimized-focus = 1\n";
    config(""); click(); ios_window_menu_poll(); assert(!winios_windows_wanted());
    config("rdr2-minimized-focus=0\n"); assert(!(deck_focus_session&1));
    config("rdr2-minimized-focus=1\nrdr2-minimized-focus=0\n"); assert(!(deck_focus_session&1));
    config("rdr2-minimized-focus=10\n"); assert(!(deck_focus_session&1));
    config("rdr2-minimized-focus=1more\n"); assert(!(deck_focus_session&1));
    config("rdr2-minimized-focus=0\nrdr2-minimized-focus=1\n"); assert(deck_focus_session&1);
    config(content); assert(deck_focus_session&1);
    for(unsigned i=0;i<5;i++) {
        unsetenv(keys[i]); deck_focus_reset(); click(); assert(!winios_windows_wanted());
        setenv(keys[i],i==0 ? "11741800":"0",1); deck_focus_reset(); click(); assert(!winios_windows_wanted());
        setenv(keys[i],values[i],1);
    }
    setenv("MADEIRA_DOCK_INSTALLS_SESSION","1",1); deck_focus_reset(); assert(!(deck_focus_session&1));
    unsetenv("MADEIRA_DOCK_INSTALLS_SESSION"); deck_focus_reset();
    assert(deck_focus_session&1);
    for(int i=0;i<1000;i++) ios_window_menu_poll();
    assert(!owner_checks && !enumerations && !brings);
    winios_q_push_ev(WINIOS_EV_MOUSE,100,125,MOUSEEVENTF_LEFTDOWN,0);
    winios_q_push_ev(WINIOS_EV_MOUSE,100,125,MOUSEEVENTF_MOVE|MOUSEEVENTF_ABSOLUTE,0);
    winios_q_push_ev(WINIOS_EV_MOUSE,1,1,click_flags,0);
    game_layer.hidden=YES; click(); game_layer.hidden=NO;
    g_compositor_view.hidden=YES; click(); g_compositor_view.hidden=NO;
    g_comp_game=YES; click(); g_comp_game=NO;
    g_metal_layers[@3]=metal_layer; g_layers[@3]=game_layer; g_client_rects[@3]=g_client_rects[@1];
    click(); [g_metal_layers removeObjectForKey:@3];
    pthread_t th[8]; assert(!pthread_create(th,NULL,off_main,NULL)); pthread_join(*th,NULL);
    assert(!winios_windows_wanted() && !owner_checks && !enumerations);
    // Rectangles delivered as left, top, width, height by the compositor.
    g_client_rects[@1]=[NSValue valueWithRect:NSMakeRect(300,0,960,720)];
    winios_q_push_ev(WINIOS_EV_MOUSE,299,30,click_flags,0);
    winios_q_push_ev(WINIOS_EV_MOUSE,1260,30,click_flags,0);
    winios_q_push_ev(WINIOS_EV_MOUSE,1259,720,click_flags,0);
    assert(!winios_windows_wanted());
    winios_q_push_ev(WINIOS_EV_MOUSE,300,0,click_flags,0);
    assert(winios_windows_wanted()); deck_focus_cancel();
    winios_q_push_ev(WINIOS_EV_MOUSE,1259,719,click_flags,0);
    assert(winios_windows_wanted()); deck_focus_cancel();
    g_client_rects[@1]=[NSValue valueWithRect:NSMakeRect(20,40,1000,700)];
    unsigned saved_tail=g_input_q.tail;
    g_input_q.tail=g_input_q.head+1; winios_q_push_ev(WINIOS_EV_MOUSE,100,125,click_flags,0);
    g_input_q.tail=saved_tail; assert(!winios_windows_wanted());

    front=(HWND)1; click(); ios_window_menu_poll(); assert(!enumerations && !brings);
    front=(HWND)2; helper_style=WINIOS_WS_VISIBLE; click(); ios_window_menu_poll(); assert(!enumerations);
    helper_style=WINIOS_WS_MINIMIZE; helper_image="c:\\tools\\other_socialclubhelper.exe";
    click(); ios_window_menu_poll(); assert(!enumerations && !brings);
    helper_image="c:\\tools\\socialclubhelper.exe";
    game_style=WINIOS_WS_VISIBLE|0x08000000u; click(); ios_window_menu_poll(); assert(!enumerations);
    game_style=WINIOS_WS_VISIBLE;
    game_image="c:\\other-rdr2.exe"; click(); ios_window_menu_poll(); assert(!enumerations);
    game_image="c:\\games\\rdr2.exe";
    click(); test_ns+=250000001; ios_window_menu_poll(); assert(!enumerations && !brings);
    for(int i=0;i<5;i++){
        setup(); nw=3;
        windows[2]=windows[1]; windows[2].hwnd=3;
        if (i==1) strcpy(windows[2].image,"c:\\other.exe");
        if (i==2) { nw=2; windows[0].foreground=0; }
        if (i==3) { nw=WINIOS_WINLIST_MAX; windows[2].visible=0; }
        if (i==4) { windows[2].x=1024; strcpy(windows[2].image,"c:\\socialclubhelper.exe"); }
        click(); ios_window_menu_poll(); assert(!winios_windows_wanted() && !brings);
    }
    setup();
    last_error=91; ready(); assert(last_error==91);
    unsigned long long hwnd; int kind;
    assert(winios_windows_peek_command(&hwnd,&kind) && hwnd==1 && kind==WINIOS_WINCMD_FRONT);
    helper_style=WINIOS_WS_VISIBLE;
    assert(!winios_windows_consume_command(1)); helper_style=WINIOS_WS_MINIMIZE;
    ready(); ++slot_gen; ios_window_menu_poll(); assert(!brings);
    ready(); ++helperpid; ios_window_menu_poll(); --helperpid; assert(!brings);
    ready(); test_ns+=250000001; ios_window_menu_poll(); assert(!brings);
    ready(); deck_focus_reset(); ios_window_menu_poll(); assert(!brings && !winios_windows_wanted());

    // An older offer can never consume either a replacement click or a same-HWND explicit menu action.
    ready(); assert(winios_windows_peek_command(&hwnd,&kind));
    click(); assert(!winios_windows_consume_command(1)); ios_window_menu_poll();
    assert(winios_windows_peek_command(&hwnd,&kind));
    winios_windows_set_wanted(1); winios_windows_command(1,WINIOS_WINCMD_MINIMIZE);
    assert(!winios_windows_consume_command(1));
    ios_window_menu_poll(); assert(posted==1 && !brings);
    winios_windows_set_wanted(0);
    // A late auto-list cannot overwrite the menu's pending refresh or result.
    click(); assert(winios_windows_take_refresh());
    winios_windows_set_wanted(1); winios_windows_refresh(); winios_windows_publish(windows,nw);
    struct winios_listed_window copy[2];
    assert(!winios_windows_copy(copy,2)); ios_window_menu_poll(); assert(winios_windows_copy(copy,2)==2);
    winios_windows_set_wanted(0);
    ready(); assert(!winios_windows_copy(copy,2));
    for(int i=0;i<8;i++) assert(!pthread_create(&th[i],NULL,poll_thread,NULL));
    for(int i=0;i<8;i++) assert(!pthread_join(th[i],NULL));
    assert(brings==1 && top==1 && posted==1 && !winios_windows_wanted());
    printf("PASS opt-in, client hit, unchanged input, live validation, stale survey, menu priority and 8 concurrent polls\n");
}
int main(void) { @autoreleasepool { run(); } }
