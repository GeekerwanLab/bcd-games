/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (c) 2026 GeekerwanLab
 * The Mach handler runs on a different thread. Use the faulting TEB's owner,
 * never the handler's. Leave unknown operations and denied accesses unhandled.
 */
#ifndef GLADIOS_DECK_HIGH_VA_FAULT_H
#define GLADIOS_DECK_HIGH_VA_FAULT_H

static int deck_va_registered(void *owner, uintptr_t addr)
{
    struct deck_va_ref ref;
    if (deck_va_pin(owner, addr, 1, DECK_VA_DESCRIBE, &ref) != DECK_VA_OK) return 0;
    deck_va_unpin(&ref);
    return 1;
}

static int deck_va_emulate(ucontext_t *ctx, void *owner, uintptr_t addr,
                           uint32_t insn, unsigned bytes, int store)
{
    struct deck_va_ref ref;
    enum deck_va_result result;
    int done;
    static unsigned reads, writes, misses;
    unsigned *counter;

    /* Reject exclusive pairs, RMW and unclassified widths. Splitting them
     * into independent accesses would not preserve atomicity. */
    if (!bytes ||
        (insn & 0x3f20cc00) == 0x38200000 || (insn & 0x3f20fc00) == 0x38208000 ||
        ((insn & 0x3f000000) == 0x08000000 &&
         (insn & 0x3ffffc00) != 0x08dffc00 && (insn & 0x3ffffc00) != 0x089ffc00 &&
         (insn & 0x3ffffc00) != 0x089f7c00))
    {
        if (__atomic_fetch_add(&misses, 1, __ATOMIC_RELAXED) < 8)
            dprintf(2, "[gva64] op=unsupported insn=%08x\n", insn);
        return 0;
    }
    result = deck_va_pin(owner, addr, bytes, store ? DECK_VA_STORE : DECK_VA_LOAD, &ref);
    if (result != DECK_VA_OK) return 0;
    if (store) __atomic_thread_fence(__ATOMIC_RELEASE);
    if ((insn & 0x3e000000) == 0x2c000000)
        done = ios_emulate_store_rel(ctx, insn, (uintptr_t)ref.data); /* SIMD pair, either direction */
    else if (store)
        done = ios_emulate_store_rel(ctx, insn, (uintptr_t)ref.data) ||
               ios_emulate_store(ctx, insn, (uintptr_t)ref.data);
    else
        done = ios_emulate_load(ctx, insn, (uintptr_t)ref.data);
    if (!store) __atomic_thread_fence(__ATOMIC_ACQUIRE);
    deck_va_unpin(&ref);
    counter = done ? (store ? &writes : &reads) : &misses;
    if (__atomic_fetch_add(counter, 1, __ATOMIC_RELAXED) < 3)
        dprintf(2, "[gva64] op=%s bytes=%u handled=%d insn=%08x\n",
                store ? "store" : "load", bytes, done, insn);
    return done;
}

static int deck_va_fault(ucontext_t *ctx, void *owner, uintptr_t addr,
                         uint32_t insn, unsigned bytes, int store)
{
    if (!deck_va_emulate(ctx, owner, addr, insn, bytes, store)) return 0;
    ios_subfloor_writeback(ctx, insn, addr);
    return 1;
}

/* The exception server runs on another thread. Copy back the integer
 * registers and advance PC only after any vector load has been published.
 * Do not depend on the low-address handler fetching NEON state eagerly. */
static int deck_va_mach(thread_t thread, arm_thread_state64_t *state, void *owner, uintptr_t addr)
{
    __typeof__(*(((ucontext_t *)0)->uc_mcontext)) mc = {0};
    ucontext_t ctx = {0};
    uintptr_t pc;
    mach_vm_size_t got = 0;
    mach_msg_type_number_t count = ARM_NEON_STATE64_COUNT;
    uint32_t insn;
    unsigned bytes;
    int store, vector, prior, ok;

    if (!deck_va_registered(owner, addr)) return 0;
    pc = (uintptr_t)__darwin_arm_thread_state64_get_pc(*state);
    if (mach_vm_read_overwrite(mach_task_self(), pc, sizeof(insn), (mach_vm_address_t)&insn, &got)
        != KERN_SUCCESS || got != sizeof(insn) || !ios_subfloor_classify(insn, &bytes, &store))
        return 0;
    vector = (insn & (1u << 26)) != 0;
    if (vector && (thread_get_state(thread, ARM_NEON_STATE64, (thread_state_t)&mc.__ns, &count)
                   != KERN_SUCCESS || count != ARM_NEON_STATE64_COUNT))
        return 0;
    ctx.uc_mcontext = &mc;
    mc.__ss = *state;
    prior = ios_neon_valid;
    ios_neon_valid = vector;
    ok = deck_va_fault(&ctx, owner, addr, insn, bytes, store);
    ios_neon_valid = prior;
    if (!ok) return 0;
    if (vector && !store &&
        thread_set_state(thread, ARM_NEON_STATE64, (thread_state_t)&mc.__ns, count) != KERN_SUCCESS)
        return 0;
    *state = mc.__ss;
    __darwin_arm_thread_state64_set_pc_fptr(*state, (void *)(pc + 4));
    return 1;
}
#endif
