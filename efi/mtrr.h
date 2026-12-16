/* mtrr.h: MSR access and the DS1812+ BIOS MTRR check, shared by mtrrdump and mtrrfix.
 *
 * The bug (DS1812+ BIOS, 4 GB RAM; very likely also 1+2 GB): 3 GB of RAM lie below 4 GB and
 * the BIOS covers them with ONE variable MTRR, its mask computed as NOT(3 GB - 1) =
 * 0xF40000000. That mask has a hole (bit 31 ignored, bit 30 compared), so register 1 covers
 * 0-1 GB and 2-3 GB only; 1-2 GB falls to the default type, uncachable.
 * Textbook layout ("option B"): register 1 = 0-2 GB WB (mask 0xF80000000), register 6 =
 * 2-3 GB WB (base 0x80000000, mask 0xFC0000000).
 */
#ifndef DS1812_MTRR_H
#define DS1812_MTRR_H

#define MSR_MTRRCAP        0x0FE
#define MSR_MTRR_DEF_TYPE  0x2FF
#define MSR_PAT            0x277
#define MSR_PHYSBASE(n)    (0x200 + 2 * (n))
#define MSR_PHYSMASK(n)    (0x201 + 2 * (n))

#define MTRR_TYPE_UC       0x0
#define MTRR_TYPE_WB       0x6
#define MTRR_VALID         (1ULL << 11)
#define DEF_TYPE_E         (1ULL << 11)

/* the faulty state, as read on a DS1812+ (4 GB) before any boot loader */
#define BAD_BASE1          (0x000000000ULL | MTRR_TYPE_WB)
#define BAD_MASK1          (0xF40000000ULL | MTRR_VALID)
/* option B */
#define FIX_BASE1          (0x000000000ULL | MTRR_TYPE_WB)
#define FIX_MASK1          (0xF80000000ULL | MTRR_VALID)          /* 0-2 GB */
#define FIX_BASE6          (0x080000000ULL | MTRR_TYPE_WB)
#define FIX_MASK6          (0xFC0000000ULL | MTRR_VALID)          /* 2-3 GB */

static inline UINT64 rdmsr(UINT32 msr)
{
    UINT32 lo, hi;
    __asm__ volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
    return ((UINT64)hi << 32) | lo;
}

static inline void cpuid(UINT32 leaf, UINT32 *a, UINT32 *b, UINT32 *c, UINT32 *d)
{
    __asm__ volatile ("cpuid" : "=a"(*a), "=b"(*b), "=c"(*c), "=d"(*d) : "a"(leaf), "c"(0));
}

static inline UINT32 max_phys_addr_bits(void)
{
    UINT32 a, b, c, d;
    cpuid(0x80000000, &a, &b, &c, &d);
    if (a < 0x80000008)
        return 36;                       /* SDM default when the leaf is missing */
    cpuid(0x80000008, &a, &b, &c, &d);
    return a & 0xff;
}

/* Is this exactly the faulty BIOS state that option B fixes? Returns NULL when it is,
 * else the reason it is not (then nothing may be written). */
static inline const char *faulty_state_reason(void)
{
    UINT32 a, b, c, d;
    cpuid(1, &a, &b, &c, &d);
    if (!(d & (1u << 12)))
        return "CPU has no MTRRs";
    if (max_phys_addr_bits() != 36)
        return "physical address width is not 36 bits";
    UINT64 cap = rdmsr(MSR_MTRRCAP);
    if ((cap & 0xff) < 7)
        return "fewer than 7 variable MTRRs";
    UINT64 def = rdmsr(MSR_MTRR_DEF_TYPE);
    if (!(def & DEF_TYPE_E) || (def & 0xff) != MTRR_TYPE_UC)
        return "MTRRs disabled or default type not UC";
    if (rdmsr(MSR_PHYSBASE(1)) != BAD_BASE1 || rdmsr(MSR_PHYSMASK(1)) != BAD_MASK1)
        return "register 1 is not base 0 / mask 0xF40000000 / WB";
    if (rdmsr(MSR_PHYSMASK(6)) & MTRR_VALID)
        return "register 6 is in use";
    for (int n = 0; n < (int)(cap & 0xff); n++) {
        /* another WB range must not already cover 1-2 or 2-3 GB (then it is not our BIOS) */
        if (n == 1 || !(rdmsr(MSR_PHYSMASK(n)) & MTRR_VALID))
            continue;
        UINT64 base = rdmsr(MSR_PHYSBASE(n)) & ~0xfffULL, mask = rdmsr(MSR_PHYSMASK(n)) & ~0xfffULL;
        if ((rdmsr(MSR_PHYSBASE(n)) & 0xff) == MTRR_TYPE_WB
            && (((0x40000000ULL & mask) == (base & mask)) || ((0x80000000ULL & mask) == (base & mask))))
            return "another WB register already covers 1-3 GB";
    }
    return NULL;
}

#endif
