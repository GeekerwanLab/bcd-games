/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission: Madeira Converter Exception v1, see LICENSE-EXCEPTION.md.
 * Exercise the actual Darwin register context and Wine ARM64 instruction
 * helpers on both inaccessible and unmapped pages in this test process. */
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <signal.h>
#include <sys/ucontext.h>
#include <unistd.h>
#include <arm_neon.h>

#define main high_va_registry_main
#include "HighVA.c"
#undef main
#define REGn_sig(n, c) ((c)->uc_mcontext->__ss.__x[n])
#define ERR(...) ((void)0)
static int ios_neon_valid = 1;
#include "high_va_arm.h"
static int gets_neon, sets_neon, read_error, write_error;
static arm_neon_state64_t regs;
static kern_return_t capture(thread_t thread, int flavor, thread_state_t state, mach_msg_type_number_t *count)
{
    assert(thread == 17 && flavor == ARM_NEON_STATE64 && *count == ARM_NEON_STATE64_COUNT);
    gets_neon++;
    if (read_error == 1) return KERN_FAILURE;
    if (read_error == 2) (*count)--;
    memcpy(state, &regs, *count * sizeof(natural_t));
    return KERN_SUCCESS;
}
static kern_return_t publish(thread_t thread, int flavor, thread_state_t state, mach_msg_type_number_t count)
{
    assert(thread == 17 && flavor == ARM_NEON_STATE64 && count == ARM_NEON_STATE64_COUNT);
    sets_neon++;
    if (write_error) return KERN_FAILURE;
    memcpy(&regs, state, sizeof(regs));
    return KERN_SUCCESS;
}

#define thread_get_state capture
#define thread_set_state publish
#include "DeckHighVAFault.h"

static volatile sig_atomic_t hits;

static void access_fault(int signum, siginfo_t *info, void *context)
{
    ucontext_t *ctx = context;
    uintptr_t addr = (uintptr_t)info->si_addr;
    uint32_t instruction = *(const uint32_t *)ctx->uc_mcontext->__ss.__pc;
    int write = 0;
    unsigned bytes = 0;
    if (!deck_va_registered(&first, addr) ||
        !ios_subfloor_classify(instruction, &bytes, &write) ||
        !deck_va_fault(ctx, &first, addr, instruction, bytes, write)) _exit(128+signum);
    hits++;
    ctx->uc_mcontext->__ss.__pc += 4;
}

static void round_trip(uintptr_t addr)
{
    volatile uint64_t *wide = (volatile uint64_t *)addr;
    volatile unsigned char *last = (volatile unsigned char *)(addr+4095);
    volatile uint32x4_t *vec = (volatile uint32x4_t *)(addr+128);
    uint64_t sent = addr ^ 0x0102030405060708ull;
    *wide = sent;
    *last = 93;
    *vec = (uint32x4_t){ 15, 91, 37, 48 };
    assert(*wide == sent && *last == 93);
    uint32x4_t reply = *vec;
    assert(reply[0] == 15 && reply[1] == 91 && reply[2] == 37 && reply[3] == 48);
    uint64_t left, right, out;
    uintptr_t ptr = addr + 256;
    __asm__ volatile("stp %x[a], %x[b], [%x[p]], #16\n"
                     "ldp %x[c], %x[d], [%x[p], #-16]!\n"
                     "stlr %x[a], [%x[p]]\n"
                     "ldar %x[o], [%x[p]]"
                     : [p] "+&r"(ptr), [c] "=&r"(left), [d] "=&r"(right), [o] "=&r"(out)
                     : [a] "r"(sent), [b] "r"(addr) : "memory");
    assert(left == sent && right == addr && ptr == addr+256 && out == sent);
}

static void reject_invalid_access(uintptr_t addr)
{
    const uint32_t unsupported[] = {
        0xc85f7c01, 0xc8027c01, 0xc8a17c02, 0xf8210002, 0xf8218002, 0xd503201f
    }; /* LDXR, STXR, CAS, LDADD, SWP, NOP */
    ucontext_t ctx = {0};
    __typeof__(*ctx.uc_mcontext) mc = {0};
    unsigned old;
    ctx.uc_mcontext = &mc;
    mc.__ss.__x[1] = 0x73518642;
    for (unsigned i = 0; i < sizeof(unsupported)/sizeof(*unsupported); ++i)
    {
        uint32_t insn = unsupported[i];
        unsigned bytes;
        int store = 0;
        if (!ios_subfloor_classify(insn, &bytes, &store)) bytes = 0;
        assert(!deck_va_fault(&ctx, &first, addr, insn, bytes, store));
    }
    /* LDR and STR must also decline when ownership, span or protection fails. */
    assert(!deck_va_fault(&ctx, &second, addr, 0xf9400001, 8, 0));
    assert(!deck_va_fault(&ctx, &first, addr + 4090, 0xf9000001, 8, 1));
    assert(deck_va_protect(&first, addr, 4096, PAGE_READONLY, &old) == DECK_VA_OK);
    assert(!deck_va_fault(&ctx, &first, addr, 0xf9000001, 8, 1));
    assert(deck_va_protect(&first, addr, 4096, PAGE_NOACCESS, &old) == DECK_VA_OK);
    assert(!deck_va_fault(&ctx, &first, addr, 0xf9400001, 8, 0));
    assert(mc.__ss.__x[1] == 0x73518642);
    assert(deck_va_protect(&first, addr, 4096, PAGE_EXECUTE_READWRITE, &old) == DECK_VA_OK);
    struct deck_va_ref ref;
    assert(deck_va_pin(&first, addr, 4096, DECK_VA_LOAD, &ref) == DECK_VA_OK);
    for (unsigned i = 0; i < 4096; i++) assert(!ref.data[i]);
    deck_va_unpin(&ref);
}

static void copy_and_fill(uintptr_t addr)
{
    /* Keep both calls to libc even with optimization enabled. */
    void *(*volatile copy)(void *, const void *, size_t) = memcpy;
    void *(*volatile fill)(void *, int, size_t) = memset;
    unsigned char pattern[4096], result[4096];
    const size_t sizes[] = {1,4,8,11,16,31,32,65,96,192,256,257,513,1024,2048,4096};
    for (size_t j=0; j<sizeof(pattern); j++) pattern[j] = (unsigned char)(19*j+3);
    for (unsigned j=0; j<sizeof(sizes)/sizeof(*sizes); ++j)
    {
        size_t n = sizes[j];
        copy((void *)addr, pattern, n);
        copy(result, (void *)addr, n);
        assert(!memcmp(pattern, result, n));
        fill((void *)addr, 0xa5, n);
        copy(result, (void *)addr, n);
        for (size_t i=0; i<n; i++) assert(result[i] == 0xa5);
        fill((void *)addr, 0, n);
        copy(result, (void *)addr, n);
        for (size_t i=0; i<n; i++) assert(!result[i]);
    }
}

static void test_mach(void)
{
    arm_thread_state64_t state = {0};
    uint32_t op;
    arm_neon_state64_t before;
    struct deck_va_ref ref;
    uintptr_t pc = (uintptr_t)&op;
    assert(reserve(&first, HIGH, PAGE_READWRITE) == DECK_VA_OK);
    assert(deck_va_pin(&first, HIGH, 32, DECK_VA_LOAD, &ref) == DECK_VA_OK);
    memset(&regs, 0xa5, sizeof(regs));
    for (unsigned i = 0; i < 32; ++i) regs.__v[i] += i;
    __darwin_arm_thread_state64_set_pc_fptr(state, (void *)pc);
    state.__x[21] = 0x12345678;
    op = 0x889ffe75; /* STLR */
    assert(!deck_va_mach(17, &state, &second, HIGH));
    assert((uintptr_t)__darwin_arm_thread_state64_get_pc(state) == pc);
    assert(deck_va_mach(17, &state, &first, HIGH));
    assert((uintptr_t)__darwin_arm_thread_state64_get_pc(state) == pc + 4);
    __darwin_arm_thread_state64_set_pc_fptr(state, (void *)pc);
    op = 0xb8bfc107; /* LDAPR */
    assert(deck_va_mach(17, &state, &first, HIGH));
    assert(state.__x[7] == 0x12345678 && !gets_neon && !sets_neon);
    __darwin_arm_thread_state64_set_pc_fptr(state, (void *)pc);
    op = 0xac814570; /* STP Q16,Q17 */
    assert(deck_va_mach(17, &state, &first, HIGH));
    assert(gets_neon == 1 && !sets_neon && !memcmp(&regs.__v[16], ref.data, 32));
    assert(state.__x[11] == HIGH + 32);
    __darwin_arm_thread_state64_set_pc_fptr(state, (void *)pc);
    op = 0xacc10c22; /* LDP Q2,Q3 */
    before = regs;
    for (read_error = 1; read_error <= 2; ++read_error)
    {
        assert(!deck_va_mach(17, &state, &first, HIGH));
        assert(!state.__x[1] && !sets_neon && ios_neon_valid);
        assert((uintptr_t)__darwin_arm_thread_state64_get_pc(state) == pc);
    }
    read_error = 0;
    write_error = 1;
    assert(!deck_va_mach(17, &state, &first, HIGH));
    assert(!state.__x[1] && !memcmp(&regs, &before, sizeof(regs)) && ios_neon_valid);
    assert((uintptr_t)__darwin_arm_thread_state64_get_pc(state) == pc);
    write_error = 0;
    assert(deck_va_mach(17, &state, &first, HIGH));
    assert(state.__x[1] == HIGH + 32 && !memcmp(&regs.__v[2], ref.data, 32));
    assert(gets_neon == 5 && sets_neon == 2);
    deck_va_unpin(&ref);
    assert(deck_va_free(&first, HIGH, 0, 1) == DECK_VA_OK);
    assert(!deck_va_mach(17, &state, &first, HIGH));
    puts("PASS high VA Mach owner, scalar, vector snapshots, PC and rejected writeback");
}

int main(void)
{
    test_mach();
    struct sigaction action = {0};
    action.sa_flags = SA_SIGINFO;
    action.sa_sigaction = access_fault;
    assert(!sigemptyset(&action.sa_mask));
    assert(!sigaction(SIGBUS, &action, NULL) && !sigaction(SIGSEGV, &action, NULL));
    for (unsigned i=0; i<10; ++i)
    {
        const uintptr_t addr = HIGH + ((uintptr_t)i << 32);
        mach_vm_address_t host = addr;
        assert(mach_vm_allocate(mach_task_self(), &host, vm_page_size, VM_FLAGS_FIXED) == KERN_SUCCESS);
        assert(host == addr);
        assert(mach_vm_protect(mach_task_self(), host, vm_page_size, FALSE, VM_PROT_NONE) == KERN_SUCCESS);
        assert(reserve(&first, addr, PAGE_EXECUTE_READWRITE) == DECK_VA_OK);
        reject_invalid_access(addr);
        sig_atomic_t prev = hits;
        round_trip(addr);
        assert(hits - prev == 10);
        struct deck_va_ref ref;
        assert(deck_va_pin(&first, addr+4095, 1, DECK_VA_LOAD, &ref) == DECK_VA_OK);
        assert(*ref.data == 93);
        deck_va_unpin(&ref);
        copy_and_fill(addr);
        /* Test the same instructions with no host mapping, as on the phone. */
        assert(mach_vm_deallocate(mach_task_self(), host, vm_page_size) == KERN_SUCCESS);
        prev = hits;
        round_trip(addr);
        assert(hits - prev == 10);
        copy_and_fill(addr);
        assert(deck_va_free(&first, addr, 0, 1) == DECK_VA_OK);
        assert(!deck_va_registered(&first, addr));
    }
    printf("ARM64 guest access: 200 direct instructions, 100 rejected accesses, 320 copy/fill cases, "
           "10/10 exact pages, %d faults handled.\n", hits);
    return 0;
}
