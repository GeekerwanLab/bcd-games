// SPDX-License-Identifier: GPL-3.0-only
#ifndef IDECK_PAD_CHANGE_H
#define IDECK_PAD_CHANGE_H

#include <stdint.h>
#include <stdatomic.h>

// Controller callbacks do not have a Wine TEB. They only publish a flag.
// The Wine event pump drains it *after* the snapshot is readable. Coalesce
// changes to multiple slots: DBT_DEVNODES_CHANGED requests a full rescan.
extern _Atomic(unsigned) ideck_pad_changed;
extern int32_t NtUserPostMessage(void *, uint32_t, uintptr_t, intptr_t);
extern uint32_t RtlGetLastWin32Error(void);
extern void RtlSetLastWin32Error(uint32_t);

static inline int ideck_post_pad_change(void)
{
    if (!atomic_load_explicit(&ideck_pad_changed, memory_order_relaxed) ||
        !atomic_exchange_explicit(&ideck_pad_changed, 0, memory_order_acquire)) return 0;
    // An asynchronous, pointer-free WM_DEVICECHANGE. No game code is called
    // under pad_lock. A reentrant pump cannot repeat an already claimed edge.
    uint32_t previous = RtlGetLastWin32Error();
    int32_t sent = NtUserPostMessage((void *)(uintptr_t)0xffff, 0x0219, 0x0007, 0);
    RtlSetLastWin32Error(previous);
    return sent != 0;
}
#endif
