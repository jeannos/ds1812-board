/* mtrrfix.efi: DS1812+ BIOS MTRR fix (option B), run by Synology's GRUB before Debian.
 *
 * Chain:  firmware -> SynoBootLoader.efi (GRUB 0.97) entry "chainloader /EFI/ds1812/mtrrfix.efi"
 *         -> this program -> a copy of the same GRUB, which reads the .conf of its own name:
 *            \EFI\boot\DebianBoot.efi  (Debian WITHOUT memmap) when the fix is in place,
 *            \EFI\boot\DebianSafe.efi  (Debian WITH memmap, 1-2 GB reserved) in every other case
 *         -> Linux. Choosing needs no write: it works when the flash cannot be written.
 *
 * GRUB 0.97 EFI never continues after a chainloaded image returns (efichainloader.c:
 * chain_stage1() = grub_chainloader_boot(); for (;;);), so this program NEVER returns: it
 * starts the next loader itself, or resets the machine if it cannot.
 *
 * Permanent mode: SynoBootLoader.conf says "default 2" (the chain); nothing is written to the
 * flash at boot, except this program's report when the fix could not be applied.
 * Test mode (a new version, once): SynoBootLoader.conf says "default saved", GRUB reads the
 * entry number from \EFI\boot\SynoBootLoader.default, and ds1812-mtrrfix arm writes the chain's
 * entry number there.
 * When that file exists, the very first thing this program does is write "0" back (disarm):
 * a hang after that point, power cycle = plain boot. It also writes its report every time.
 *
 * The registers are written only on the exact faulty BIOS state (mtrr.h), with the SDM
 * 11.11.8 procedure, and in test mode only once the disarm worked (else a hang would repeat).
 * APPLY=0 builds mtrrfix-report.efi: report only, always DebianSafe.
 */
#include <efi.h>
#include <efilib.h>
#include "report.h"

#ifndef APPLY
#define APPLY 1
#endif

#define LOADER_FIXED  L"\\EFI\\boot\\DebianBoot.efi"
#define LOADER_SAFE   L"\\EFI\\boot\\DebianSafe.efi"
#define DEFAULT_FILE  L"\\EFI\\boot\\SynoBootLoader.default"
#define REPORT_FILE   L"\\EFI\\ds1812\\mtrrfix.txt"

#if APPLY
#include "mtrrwrite.h"

/* option B; mask 1 is cleared first so the pair is never half-written */
static void write_option_b(void)
{
    static const UINT32 msr[] = { MSR_PHYSMASK(1), MSR_PHYSBASE(1), MSR_PHYSMASK(1), MSR_PHYSBASE(6), MSR_PHYSMASK(6) };
    static const UINT64 val[] = { 0, FIX_BASE1, FIX_MASK1, FIX_BASE6, FIX_MASK6 };
    mtrr_update(msr, val, 5, rdmsr(MSR_MTRR_DEF_TYPE));
}
#endif

/* Start LOADER; return only if it could not be started. */
static EFI_STATUS chain(EFI_HANDLE image, const CHAR16 *loader)
{
    EFI_LOADED_IMAGE *li;
    EFI_HANDLE next;
    EFI_STATUS st;

    st = uefi_call_wrapper(BS->HandleProtocol, 3, image, &LoadedImageProtocol, (void **)&li);
    if (EFI_ERROR(st))
        return st;
    EFI_DEVICE_PATH *dp = FileDevicePath(li->DeviceHandle, (CHAR16 *)loader);
    if (!dp)
        return EFI_OUT_OF_RESOURCES;
    st = uefi_call_wrapper(BS->LoadImage, 6, FALSE, image, dp, NULL, 0, &next);
    Print(L"mtrrfix: load %s: %r\n", loader, st);
    if (EFI_ERROR(st))
        return st;
    st = uefi_call_wrapper(BS->StartImage, 3, next, NULL, NULL);
    Print(L"mtrrfix: %s returned %r\n", loader, st);
    return st;
}

EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *systab)
{
    InitializeLib(image, systab);

    /* 1. test mode: disarm first, the next boot is a plain one whatever happens below. Only a
     *    clear "not found" means permanent mode; if it cannot be told, it is test mode with a
     *    failed disarm (then no MTRR write, DebianSafe). */
    EFI_STATUS probe = file_status(image, DEFAULT_FILE);
    BOOLEAN test_mode = probe != EFI_NOT_FOUND;
    EFI_STATUS disarm = EFI_SUCCESS;
    if (test_mode) {
        disarm = EFI_ERROR(probe) ? probe : write_bytes(image, DEFAULT_FILE, "0", 1);
        Print(L"mtrrfix: test mode, disarm (%s = 0): %r\n", DEFAULT_FILE, disarm);
    }
#ifdef TEST_HANG
    Print(L"mtrrfix: TEST_HANG build: hanging after the disarm\n");
    for (;;)
        ;
#endif

    /* 2. report, and the fix: only once disarmed, only on the exact faulty state */
    const char *why = report_mtrrs(systab, APPLY ? "mtrrfix 2 (ds1812-debian phase 4)"
                                                  : "mtrrfix 2 REPORT ONLY (ds1812-debian phase 4)");
    int fixed = 0;
    put(test_mode ? "test mode, disarm " : "permanent mode\n");
    if (test_mode)
        put(EFI_ERROR(disarm) ? "FAILED: MTRRs left alone\n" : "ok\n");
#if APPLY
    if (EFI_ERROR(disarm)) {
        put("not applied: disarm failed\n");
    } else if (why) {
        put("not applied: state not the known bug\n");
    } else {
        write_option_b();
        fixed = rdmsr(MSR_PHYSBASE(1)) == FIX_BASE1 && rdmsr(MSR_PHYSMASK(1)) == FIX_MASK1
             && rdmsr(MSR_PHYSBASE(6)) == FIX_BASE6 && rdmsr(MSR_PHYSMASK(6)) == FIX_MASK6;
        put(fixed ? "applied: registers 1 and 6 read back as option B\n"
                  : "applied BUT read-back differs: treated as not fixed\n");
        report_mtrrs(systab, "--- MTRRs after the fix");
    }
#else
    (void)why;
    put("report only: nothing written to the CPU\n");
#endif
    const CHAR16 *first = fixed ? LOADER_FIXED : LOADER_SAFE;
    const CHAR16 *second = fixed ? LOADER_SAFE : LOADER_FIXED;
    put(fixed ? "next: DebianBoot (no memmap)\n" : "next: DebianSafe (memmap)\n");
    if (test_mode || !fixed) {          /* permanent mode: no flash write on a normal boot */
        EFI_STATUS rep = write_file(image, REPORT_FILE);
        Print(L"mtrrfix: report %s: %r\n", REPORT_FILE, rep);
    }

    /* 3. never return to GRUB (it would loop forever): start the chosen loader, else the
     *    other one (DebianSafe after a fix only wastes 1 GB; DebianBoot without the fix is
     *    slow but runs, and the monitoring says so), else reset */
    EFI_STATUS st = chain(image, first);
    st = chain(image, second);
    Print(L"mtrrfix: cannot start any loader (%r): reset in 5 s\n", st);
    uefi_call_wrapper(BS->Stall, 1, 5000000);
    uefi_call_wrapper(RT->ResetSystem, 4, EfiResetCold, st, 0, NULL);
    for (;;)
        ;
}
