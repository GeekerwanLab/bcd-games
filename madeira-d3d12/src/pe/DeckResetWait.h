/* SPDX-License-Identifier: GPL-3.0-only
 * Command-list Reset parking via WaitOnAddress / WakeByAddressAll.
 * Shared by daily builds (reset-wait = 1 by default) and --frame-probe builds.
 * A command list stays owned by each submission through completion. Only CPU
 * replay completion allows reusing the recorded commands; GPU retirement is a
 * separate operation. Dynamically resolved from kernelbase.dll so the PE
 * import table stays identical to iv.
 */
#ifndef DECK_RESET_WAIT_H
#define DECK_RESET_WAIT_H

#ifdef _WIN32
#ifndef DECK_PARK_ENABLED_DEFINED
#define DECK_PARK_ENABLED_DEFINED
static volatile LONG deck_park_enabled;
#endif
typedef BOOL (WINAPI *deck_wait_fn)(volatile void *, void *, SIZE_T, DWORD);
typedef void (WINAPI *deck_wake_fn)(void *);
static deck_wait_fn deck_wait_address;
static deck_wake_fn deck_wake_address;

static void deck_prepare_reset(void) {
    static SRWLOCK lock = SRWLOCK_INIT;
    static int configured;
    AcquireSRWLockExclusive(&lock);
    if (!configured) {
        int want = mad_cfg_int_pe("reset-wait", 1) != 0;
        if (want) want = mad_cfg_int_pe("probe-reset-wait", 1) != 0;
        if (want) {
            HMODULE api = GetModuleHandleW(L"kernelbase.dll");
            if (api) {
                deck_wait_address = (deck_wait_fn)(void *)GetProcAddress(api, "WaitOnAddress");
                deck_wake_address = (deck_wake_fn)(void *)GetProcAddress(api, "WakeByAddressAll");
            }
            if (deck_wait_address && deck_wake_address)
                __atomic_store_n(&deck_park_enabled, 1, __ATOMIC_RELEASE);
            else
                d3d12_log("[madeira-d3d12] reset-wait unavailable, retaining normal Reset loop\n");
        } else {
            d3d12_log("[madeira-d3d12] reset-wait = 0: using legacy spin/sleep Reset loop\n");
        }
        configured = 1;
    }
    ReleaseSRWLockExclusive(&lock);
}
static int deck_wait_addr(volatile LONG *jobs, LONG seen) {
    if (!deck_wait_address) return -1;
    if (deck_wait_address(jobs, &seen, sizeof seen, 4)) return 0;
    return GetLastError() == ERROR_TIMEOUT ? 1 : -1;
}
static void deck_wake_all(volatile LONG *jobs) {
    if (deck_wake_address) deck_wake_address((void *)jobs);
}
#endif

/* Publish a waiter before rechecking the predicate. The last worker either
 * sees the registration, or the caller sees its decrement. The address wait
 * itself compares once more under Wine's wait queue lock. An early return or
 * a timeout never grants access to the list. On error resume the old loop. */
static unsigned deck_wait_reset(volatile LONG *jobs, volatile LONG *waiters) {
    unsigned status = 0;
    LONG seen;
    __atomic_add_fetch(waiters, 1, __ATOMIC_SEQ_CST);
    while ((seen = __atomic_load_n(jobs, __ATOMIC_SEQ_CST)) != 0) {
        int result = deck_wait_addr(jobs, seen);
        if (result < 0) {
            status |= 2;
            break;
        }
        if (result > 0) status |= 1;
    }
    __atomic_sub_fetch(waiters, 1, __ATOMIC_SEQ_CST);
    return status;
}
static void deck_complete_reset(volatile LONG *jobs, volatile LONG *waiters) {
    if (!__atomic_sub_fetch(jobs, 1, __ATOMIC_SEQ_CST) &&
        __atomic_load_n(waiters, __ATOMIC_SEQ_CST))
        deck_wake_all(jobs);
}

#ifdef _WIN32
#ifndef DECK_RESET_PARK_RECORD
#define DECK_RESET_PARK_RECORD(start, end, status) ((void)(start), (void)(end), (void)(status))
#endif
static int deck_try_park(volatile LONG *jobs, volatile LONG *waiters) {
    if (!__atomic_load_n(&deck_park_enabled, __ATOMIC_ACQUIRE)) return 0;
    DWORD saved = GetLastError();
    LONG64 start = mad_qpc();
    unsigned status = deck_wait_reset(jobs, waiters);
    LONG64 end = mad_qpc();
    if (end > start) DECK_RESET_PARK_RECORD(start, end, status);
    SetLastError(saved);
    return !(status & 2);
}
#endif

#endif /* DECK_RESET_WAIT_H */
