/* test-mtrrbreak.efi: QEMU TEST ONLY, never on the box. Puts the (virtual) CPU's MTRRs into
 * the exact state the DS1812+ firmware leaves (as read by mtrrfix-report.efi on the box), so
 * that mtrrfix.efi can be rehearsed. Needs a 36-bit guest (qemu -cpu host,phys-bits=36).
 */
#include <efi.h>
#include <efilib.h>
#include "mtrrwrite.h"

EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *systab)
{
    static const UINT32 msr[] = {
        MSR_PHYSBASE(0), MSR_PHYSMASK(0), MSR_PHYSBASE(1), MSR_PHYSMASK(1),
        MSR_PHYSBASE(2), MSR_PHYSMASK(2), MSR_PHYSBASE(3), MSR_PHYSMASK(3),
        MSR_PHYSBASE(4), MSR_PHYSMASK(4), MSR_PHYSBASE(5), MSR_PHYSMASK(5),
        MSR_PHYSBASE(6), MSR_PHYSMASK(6), MSR_PHYSBASE(7), MSR_PHYSMASK(7) };
    static const UINT64 val[] = {
        0x00000000ffe00005ULL, 0x0000000fffe00800ULL, 0x0000000000000006ULL, 0x0000000f40000800ULL,
        0x00000000bf6f0000ULL, 0x0000000fffff0800ULL, 0x00000000bf800000ULL, 0x0000000fff800800ULL,
        0x00000000bf700000ULL, 0x0000000ffff00800ULL, 0x0000000100000006ULL, 0x0000000fc0000800ULL,
        0, 0, 0, 0 };

    InitializeLib(image, systab);
    if (max_phys_addr_bits() != 36) {
        Print(L"mtrrbreak: guest is not 36-bit, nothing done\n");
        return EFI_SUCCESS;
    }
    mtrr_update(msr, val, 16, 0xc00);
    const char *why = faulty_state_reason();
    Print(L"mtrrbreak: DS1812+ firmware MTRR state loaded; check says: %a\n", why ? why : "faulty state found");
    return EFI_SUCCESS;
}
