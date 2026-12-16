/* report.h: the MTRR report written to the flash by mtrrdump and mtrrfix. */
#ifndef DS1812_REPORT_H
#define DS1812_REPORT_H
#include "mtrr.h"

static CHAR8 buf[8192];
static UINTN len;

static void put(const char *s)
{
    while (*s && len < sizeof buf - 1)
        buf[len++] = *s++;
}

static void hex(UINT64 v, int digits)
{
    char t[19] = "0x";
    for (int i = 0; i < digits; i++)
        t[2 + i] = "0123456789abcdef"[(v >> (4 * (digits - 1 - i))) & 0xf];
    t[2 + digits] = 0;
    put(t);
}

static void dec(UINT64 v)
{
    char t[21]; int i = 20; t[i] = 0;
    do { t[--i] = '0' + v % 10; v /= 10; } while (v && i);
    put(t + i);
}

static void line_msr(const char *name, UINT32 msr)
{
    put(name); put(" "); hex(rdmsr(msr), 16); put("\n");
}

/* Look for file NAME on the volume IMAGE was loaded from (read-only open): EFI_SUCCESS when it
 * exists, EFI_NOT_FOUND when it surely does not, any other status when it could not be told. */
static inline EFI_STATUS file_status(EFI_HANDLE image, const CHAR16 *name)
{
    EFI_LOADED_IMAGE *li;
    EFI_FILE_HANDLE root, fh;
    EFI_STATUS st;

    st = uefi_call_wrapper(BS->HandleProtocol, 3, image, &LoadedImageProtocol, (void **)&li);
    if (EFI_ERROR(st))
        return st;
    root = LibOpenRoot(li->DeviceHandle);
    if (!root)
        return EFI_DEVICE_ERROR;
    st = uefi_call_wrapper(root->Open, 5, root, &fh, (CHAR16 *)name, EFI_FILE_MODE_READ, 0);
    if (!EFI_ERROR(st))
        uefi_call_wrapper(fh->Close, 1, fh);
    uefi_call_wrapper(root->Close, 1, root);
    return st;
}

/* Replace file NAME on the volume IMAGE was loaded from with N bytes of DATA. */
static EFI_STATUS write_bytes(EFI_HANDLE image, const CHAR16 *name, const void *data, UINTN n)
{
    EFI_LOADED_IMAGE *li;
    EFI_FILE_HANDLE root, fh;
    EFI_STATUS st;

    st = uefi_call_wrapper(BS->HandleProtocol, 3, image, &LoadedImageProtocol, (void **)&li);
    if (EFI_ERROR(st))
        return st;
    root = LibOpenRoot(li->DeviceHandle);
    if (!root)
        return EFI_NOT_FOUND;
    /* replace an old file: Open does not truncate */
    if (!EFI_ERROR(uefi_call_wrapper(root->Open, 5, root, &fh, (CHAR16 *)name,
                                     EFI_FILE_MODE_READ | EFI_FILE_MODE_WRITE, 0)))
        uefi_call_wrapper(fh->Delete, 1, fh);
    st = uefi_call_wrapper(root->Open, 5, root, &fh, (CHAR16 *)name,
                           EFI_FILE_MODE_READ | EFI_FILE_MODE_WRITE | EFI_FILE_MODE_CREATE, 0);
    if (!EFI_ERROR(st)) {
        st = uefi_call_wrapper(fh->Write, 3, fh, &n, (void *)data);
        if (!EFI_ERROR(st))
            st = uefi_call_wrapper(fh->Flush, 1, fh);
        uefi_call_wrapper(fh->Close, 1, fh);
    }
    uefi_call_wrapper(root->Close, 1, root);
    return st;
}

static EFI_STATUS write_file(EFI_HANDLE image, const CHAR16 *name)
{
    return write_bytes(image, name, buf, len);
}

/* Appends the firmware's MTRR state to the report; returns the faulty-state verdict. */
static const char *report_mtrrs(EFI_SYSTEM_TABLE *systab, const char *title)
{
    EFI_TIME t;
    UINT32 a, b, c, d;

    put(title); put("\n");
    if (!EFI_ERROR(uefi_call_wrapper(RT->GetTime, 2, &t, NULL))) {
        put("time "); dec(t.Year); put("-"); dec(t.Month); put("-"); dec(t.Day); put(" ");
        dec(t.Hour); put(":"); dec(t.Minute); put(":"); dec(t.Second); put(" (RTC)\n");
    }
    put("firmware "); hex(systab->Hdr.Revision, 8); put("\n");
    cpuid(1, &a, &b, &c, &d);
    put("cpuid1.eax "); hex(a, 8); put(" apic_id "); dec(b >> 24); put("\n");
    put("max_phys_addr_bits "); dec(max_phys_addr_bits()); put("\n");
    line_msr("MTRRCAP ", MSR_MTRRCAP);
    line_msr("DEF_TYPE", MSR_MTRR_DEF_TYPE);
    line_msr("PAT     ", MSR_PAT);
    UINT64 vcnt = rdmsr(MSR_MTRRCAP) & 0xff;
    for (UINT64 n = 0; n < vcnt && n < 16; n++) {
        put("var"); dec(n); put(" base "); hex(rdmsr(MSR_PHYSBASE(n)), 16);
        put(" mask "); hex(rdmsr(MSR_PHYSMASK(n)), 16); put("\n");
    }
    static const struct { const char *name; UINT32 msr; } fixed[] = {
        { "fix64K_00000", 0x250 }, { "fix16K_80000", 0x258 }, { "fix16K_A0000", 0x259 },
        { "fix4K_C0000 ", 0x268 }, { "fix4K_C8000 ", 0x269 }, { "fix4K_D0000 ", 0x26a },
        { "fix4K_D8000 ", 0x26b }, { "fix4K_E0000 ", 0x26c }, { "fix4K_E8000 ", 0x26d },
        { "fix4K_F0000 ", 0x26e }, { "fix4K_F8000 ", 0x26f },
    };
    for (UINTN i = 0; i < sizeof fixed / sizeof fixed[0]; i++)
        line_msr(fixed[i].name, fixed[i].msr);
    const char *why = faulty_state_reason();
    put("option B: ");
    put(why ? "would NOT fix: " : "would fix (faulty BIOS state found)");
    if (why) put(why);
    put("\n");

    return why;
}
#endif
