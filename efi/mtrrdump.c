/* mtrrdump.efi: read-only probe. Writes the MTRRs as the firmware left them (before any
 * boot loader or kernel) to \mtrrdump.txt on the volume it was started from, and whether
 * they are the faulty DS1812+ BIOS state that mtrrfix (option B) would correct.
 * Changes nothing in the CPU.
 */
#include <efi.h>
#include <efilib.h>
#include "report.h"

EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *systab)
{
    InitializeLib(image, systab);
    const char *why = report_mtrrs(systab, "mtrrdump 1 (ds1812-debian phase 4): MTRRs as the firmware left them");
    EFI_STATUS st = write_file(image, L"\\mtrrdump.txt");
    Print(L"mtrrdump: %a, file \\mtrrdump.txt %r\n", why ? "state not the known bug" : "known BIOS bug found", st);
    return EFI_SUCCESS;
}
