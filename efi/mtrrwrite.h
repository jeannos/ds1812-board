/* mtrrwrite.h: writing MTRRs before the OS (mtrrfix; tests/mtrrbreak for QEMU). */
#ifndef DS1812_MTRRWRITE_H
#define DS1812_MTRRWRITE_H
#include "mtrr.h"

static inline void wrmsr(UINT32 msr, UINT64 v)
{
    __asm__ volatile ("wrmsr" : : "c"(msr), "a"((UINT32)v), "d"((UINT32)(v >> 32)) : "memory");
}
static inline UINT64 read_cr0(void) { UINT64 v; __asm__ volatile ("mov %%cr0, %0" : "=r"(v)); return v; }
static inline void write_cr0(UINT64 v) { __asm__ volatile ("mov %0, %%cr0" : : "r"(v) : "memory"); }
static inline UINT64 read_cr3(void) { UINT64 v; __asm__ volatile ("mov %%cr3, %0" : "=r"(v)); return v; }
static inline void write_cr3(UINT64 v) { __asm__ volatile ("mov %0, %%cr3" : : "r"(v) : "memory"); }
static inline UINT64 read_cr4(void) { UINT64 v; __asm__ volatile ("mov %%cr4, %0" : "=r"(v)); return v; }
static inline void write_cr4(UINT64 v) { __asm__ volatile ("mov %0, %%cr4" : : "r"(v) : "memory"); }
static inline void wbinvd(void) { __asm__ volatile ("wbinvd" : : : "memory"); }
static inline UINT64 save_flags_cli(void)
{
    UINT64 f;
    __asm__ volatile ("pushfq; popq %0; cli" : "=r"(f) : : "memory");
    return f;
}
static inline void restore_flags(UINT64 f) { __asm__ volatile ("pushq %0; popfq" : : "r"(f) : "memory", "cc"); }

#define CR0_CD  (1ULL << 30)
#define CR0_NW  (1ULL << 29)
#define CR4_PGE (1ULL << 7)

/* Write N (MSR, value) pairs of variable MTRRs, then set DEF_TYPE to NEW_DEF, with the
 * procedure of Intel SDM vol. 3A 11.11.7/11.11.8, on this (the boot) CPU; the others are
 * parked in the firmware and get the boot CPU's MTRRs from Linux when it starts them. */
static void mtrr_update(const UINT32 *msr, const UINT64 *val, int n, UINT64 new_def)
{
    UINT64 flags = save_flags_cli();
    UINT64 cr0 = read_cr0(), cr4 = read_cr4();

    write_cr0((cr0 | CR0_CD) & ~CR0_NW);   /* no-fill cache mode */
    wbinvd();
    if (cr4 & CR4_PGE)
        write_cr4(cr4 & ~CR4_PGE);          /* flush all TLBs, global ones included */
    else
        write_cr3(read_cr3());
    UINT64 def = rdmsr(MSR_MTRR_DEF_TYPE);
    wrmsr(MSR_MTRR_DEF_TYPE, def & ~(DEF_TYPE_E | (1ULL << 10)));   /* all MTRRs off */

    for (int i = 0; i < n; i++)
        wrmsr(msr[i], val[i]);

    wbinvd();
    write_cr3(read_cr3());
    wrmsr(MSR_MTRR_DEF_TYPE, new_def);      /* MTRRs back on */
    write_cr0(cr0);
    if (cr4 & CR4_PGE)
        write_cr4(cr4);
    restore_flags(flags);
}
#endif
