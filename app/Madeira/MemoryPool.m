/* Copyright 2026 Will Faust. This file was taken from https://github.com/willfaust/Madeira (commit a15332c)
 * under GPL-3.0-or-later and modified for BCD in September to November 2026. See THIRD-PARTY-NOTICES.md. */
// ml1150: fills the swap tier's memory pool (virtual_ios.c) before Wine starts.
//
// The MadeiraMemoryHost extension creates owned memory regions without touching
// them, hands their memory entries over and exits. Memory owned by an exited
// task is billed to no process's footprint (runs 2-6 of MemoryHostTest.m), so
// the tier can map guest data from it at RAM speed. A dispatch memory-pressure
// source feeds the tier's guard, which stops taking pool memory at the system's
// critical level.

#import <Foundation/Foundation.h>
#import <malloc/malloc.h>
#import <pthread.h>
#import "MemoryHostProtocol.h"

int madeira_pool_add(unsigned int entry, unsigned long long size);
void madeira_pool_set_pressure(int level);
void madeira_pool_set_lazy_windows(int on);

@protocol MPExtensionClass
+ (id)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
@end
@protocol MPExtension
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *identifier))completion;
- (void)cancelExtensionRequestWithIdentifier:(NSUUID *)identifier;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID *identifier))block;
@end

@interface MPListener : NSObject <NSXPCListenerDelegate, MHMemoryClient>
@property (strong) NSXPCConnection *connection;
@property (strong) dispatch_semaphore_t connected;
@end
@implementation MPListener
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    connection.remoteObjectInterface = MHMemoryServerInterface();
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(MHMemoryClient)];
    connection.exportedObject = self;
    [connection resume];
    self.connection = connection;
    dispatch_semaphore_signal(self.connected);
    return YES;
}
- (void)extensionReady:(int)pid available:(uint64_t)available {}
@end

// <dispatch/private.h> (WebKit asks for them too): BCD's own limit, at its warning mark and past it.
#define MP_MEMORYPRESSURE_PROC_LIMIT_WARN     0x10
#define MP_MEMORYPRESSURE_PROC_LIMIT_CRITICAL 0x20

// madeira-bcd (round 625, the owner's decision 38 b): env.MADEIRA_POOL_MORE (bcd.cfg or the game's config;
// WineProcessBridge.m sets this before MadeiraMemoryPoolStart) takes the changes below. Round 630 (the owner's
// go, 2026-11-03): on unless a config sets it otherwise; env.MADEIRA_POOL_MORE = 0 gives the source of build
// 624 and before.
int MadeiraMemoryPoolMore;
/// Round 630 (agent T2 S1): env.MADEIRA_POOL_LAZY_WINDOWS (WineProcessBridge.m sets it before MadeiraMemoryPoolStart): the regions keep no
/// window in BCD's address space (virtual_ios.c madeira_pool_set_lazy_windows). Off unless set.
int MadeiraMemoryPoolLazy;

// madeira-bcd: a source that asks for the system's levels only is sent BCD's own
// limit warning as DISPATCH_MEMORYPRESSURE_CRITICAL (xnu memorystatus_warn_process),
// and no "normal" after it. Persona 3 Reload, build 622: "CRITICAL" at 5.3 GB, 80%
// of BCD's 6.7 GB, and the pool took nothing more until iOS closed BCD. Asking for
// the process-limit events too makes the kernel send those under their own bits;
// they are logged and never close the guard, which is there for the SYSTEM's RAM.
/* Wave 8 cross-package memory pressure contract (no new Madeira exports):
 *   Notification: @"MadeiraMemoryPressureDidChange" (NSNotificationCenter.defaultCenter)
 *   userInfo:     @{@"level": @(int)} (0=normal, 1=warn, 2=critical, 3=proc_limit_critical) */
static NSString *const kMadeiraMemoryPressureDidChange = @"MadeiraMemoryPressureDidChange";

static pthread_mutex_t g_relief_mu = PTHREAD_MUTEX_INITIALIZER;
static uint64_t g_last_relief_ns;
static int g_last_level;

static void MPBroadcastAndRelieve(int lvl) {
    struct timespec ts;
    uint64_t now_ns;
    BOOL do_relief = NO;

    clock_gettime(CLOCK_MONOTONIC, &ts);
    now_ns = (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
    pthread_mutex_lock(&g_relief_mu);
    if (lvl >= 1 && (lvl > g_last_level || now_ns - g_last_relief_ns >= 1000000000ull)) {
        g_last_relief_ns = now_ns;
        do_relief = YES;
    }
    g_last_level = lvl;
    pthread_mutex_unlock(&g_relief_mu);
    if (do_relief) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [[NSURLCache sharedURLCache] removeAllCachedResponses];
            malloc_zone_pressure_relief(NULL, 0);
        });
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:kMadeiraMemoryPressureDidChange
                                                        object:nil
                                                      userInfo:@{@"level": @(lvl)}];
}

static void MPStartPressureSource(void) {
    static dispatch_once_t once;
    static dispatch_source_t source;
    static BOOL split;
    static id warningObserver;
    dispatch_once(&once, ^{
        const unsigned long system = DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL;
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        warningObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:@"UIApplicationDidReceiveMemoryWarningNotification"
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
                        (void)note;
                        /* Do not latch pool guard off on app warning; relieve caches and notify DXMT. */
                        MPBroadcastAndRelieve(2);
                    }];
        if (!MadeiraMemoryPoolMore) {   /* as before round 625: the system's levels, and any of them closes the guard */
            source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, system, queue);
            if (source) {
                dispatch_source_set_event_handler(source, ^{
                    unsigned long level = dispatch_source_get_data(source);
                    int lvl = level & DISPATCH_MEMORYPRESSURE_CRITICAL ? 2 : level & DISPATCH_MEMORYPRESSURE_WARN ? 1 : 0;
                    madeira_pool_set_pressure(lvl);
                    MPBroadcastAndRelieve(lvl);
                });
                dispatch_resume(source);
            }
            return;
        }
        source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
                                        system | MP_MEMORYPRESSURE_PROC_LIMIT_WARN | MP_MEMORYPRESSURE_PROC_LIMIT_CRITICAL, queue);
        split = source != nil;
        if (!source) source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, system, queue);
        if (!source) { fprintf(stderr, "[swap] ml1150 pool: no memory-pressure source; the guard measures free memory only\n"); return; }
        fprintf(stderr, "[swap] ml1150 pool: memory-pressure source %s\n",
                split ? "with BCD's own limit events apart" : "for the system's levels only (a CRITICAL may be BCD's own limit: logged as a warning)");
        dispatch_source_set_event_handler(source, ^{
            unsigned long level = dispatch_source_get_data(source);
            unsigned long sys_bits = level & system;
            unsigned long proc_bits = level & (MP_MEMORYPRESSURE_PROC_LIMIT_WARN | MP_MEMORYPRESSURE_PROC_LIMIT_CRITICAL);
            int broadcast_lvl = 0;
            BOOL has_broadcast = NO;

            if (sys_bits) {
                int system_level = (sys_bits & DISPATCH_MEMORYPRESSURE_CRITICAL) ? 2
                                 : (sys_bits & DISPATCH_MEMORYPRESSURE_WARN) ? 1 : 0;
                madeira_pool_set_pressure(!split && system_level == 2 ? 1 : system_level);
                broadcast_lvl = system_level;
                has_broadcast = YES;
            }
            if (proc_bits) {
                BOOL is_crit = (proc_bits & MP_MEMORYPRESSURE_PROC_LIMIT_CRITICAL) != 0;
                fprintf(stderr, "[swap] ml1150 pool: BCD is at its own limit's %s mark; the pool goes on taking\n",
                        is_crit ? "critical" : "warning");
                /* Keep pool guard open for PROC_LIMIT_* alone, but never swallow system CRITICAL. */
                int proc_lvl = is_crit ? 3 : 1;
                if (!has_broadcast || proc_lvl > broadcast_lvl)
                    broadcast_lvl = proc_lvl;
                has_broadcast = YES;
            }
            if (has_broadcast)
                MPBroadcastAndRelieve(broadcast_lvl);
        });
        dispatch_resume(source);
    });
}

/* Follow-up of the night round 2026-11-11 (owner's go): the memory host's bundle id. Outside LiveContainer as always,
 * <main bundle id>.MemoryHost. Inside LiveContainer the appex's own id from PlugIns/MadeiraMemoryHost.appex, because
 * LiveContainer's Helper Process Support finds a guest's appex by that id (and one archived log had LiveContainer's own bundle id
 * as the main id); the old name when the appex has none. Also used by MemoryHostTest.m. */
NSString *MadeiraMemoryHostIdentifier(void) {
    NSString *fallback = [NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@".MemoryHost"];
    if (!getenv("LC_HOME_PATH")) return fallback;
    NSURL *url = [NSBundle.mainBundle.builtInPlugInsURL URLByAppendingPathComponent:@"MadeiraMemoryHost.appex"];
    NSString *own = url ? [NSBundle bundleWithURL:url].bundleIdentifier : nil;
    return own.length ? own : fallback;
}

/// Blocks for at most ~15 s. Returns the MB registered with the tier.
long MadeiraMemoryPoolStart(long megabytes) {
    const uint64_t region = 512ull << 20;
    const int64_t timeout = 10 * NSEC_PER_SEC;
    long regions = megabytes / 512, added = 0;
    /* Wave 8: always arm the process-wide memory pressure observer regardless of pool state. */
    MPStartPressureSource();
    if (regions <= 0) return 0;
    NSString *identifier = MadeiraMemoryHostIdentifier();
    Class<MPExtensionClass> cls = (Class<MPExtensionClass>)NSClassFromString(@"NSExtension");
    id<MPExtension> extension = [cls extensionWithIdentifier:identifier error:nil];
    if (!extension) { fprintf(stderr, "[swap] ml1150 pool: no extension %s\n", identifier.UTF8String); return 0; }
    dispatch_semaphore_t exited = dispatch_semaphore_create(0);
    [extension setRequestInterruptionBlock:^(NSUUID *uuid) { dispatch_semaphore_signal(exited); }];

    static NSXPCListener *listener;
    static MPListener *delegate;
    delegate = [MPListener new];
    delegate.connected = dispatch_semaphore_create(0);
    listener = [NSXPCListener anonymousListener];
    listener.delegate = delegate;
    [listener resume];
    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = @{ @"endpoint": listener.endpoint };
    dispatch_semaphore_t started = dispatch_semaphore_create(0);
    __block NSUUID *request = nil;
    [extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *uuid) { request = uuid; dispatch_semaphore_signal(started); }];
    if (dispatch_semaphore_wait(started, dispatch_time(DISPATCH_TIME_NOW, timeout)) || !request ||
        dispatch_semaphore_wait(delegate.connected, dispatch_time(DISPATCH_TIME_NOW, timeout))) {
        fprintf(stderr, "[swap] ml1150 pool: the extension did not start or connect; no pool\n");
        if (request) [extension cancelExtensionRequestWithIdentifier:request];
        return 0;
    }
    NSXPCConnection *connection = delegate.connection;
    madeira_pool_set_lazy_windows(MadeiraMemoryPoolLazy);   /* round 630 (T2 S1): before the first region */
    for (long i = 0; i < regions; i++) {
        dispatch_semaphore_t reply = dispatch_semaphore_create(0);
        __block mach_port_t entry = MACH_PORT_NULL;
        id<MHMemoryServer> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *e) { dispatch_semaphore_signal(reply); }];
        [proxy createRegion:region kind:MHRegionLedgerTagged touch:NO reply:^(xpc_object_t handle, int kr, uint64_t fp, uint64_t av) {
            if (kr == KERN_SUCCESS && handle) entry = xpc_dictionary_copy_mach_send(handle, "entry");
            dispatch_semaphore_signal(reply);
        }];
        if (dispatch_semaphore_wait(reply, dispatch_time(DISPATCH_TIME_NOW, timeout)) || entry == MACH_PORT_NULL) break;
        if (madeira_pool_add(entry, region) != 0) { mach_port_deallocate(mach_task_self(), entry); break; }
        added++;
    }
    // The extension exits; from then on its regions are billed to nobody.
    [(id<MHMemoryServer>)[connection remoteObjectProxyWithErrorHandler:^(NSError *e) {}] exitWithReply:^{}];
    BOOL gone = dispatch_semaphore_wait(exited, dispatch_time(DISPATCH_TIME_NOW, timeout)) == 0;
    [connection invalidate];
    fprintf(stderr, "[swap] ml1150 pool: %ld x 512 MB registered, extension %s\n", added, gone ? "exited" : "did NOT report exiting");
    return added * 512;
}
