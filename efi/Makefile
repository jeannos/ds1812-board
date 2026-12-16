# EFI applications for the DS1812+ firmware (x86-64, EFI 2.3), built with gnu-efi.
EFIINC  := /usr/include/efi
EFILIB  := /usr/lib
CFLAGS  := -I$(EFIINC) -I$(EFIINC)/x86_64 -O2 -Wall -Wextra -Werror -std=gnu11 \
           -fpic -ffreestanding -fno-stack-protector -fno-stack-check -fshort-wchar \
           -mno-red-zone -maccumulate-outgoing-args -fno-strict-aliasing
LDFLAGS := -nostdlib -shared -Bsymbolic -znocombreloc -L$(EFILIB) -T$(EFILIB)/elf_x86_64_efi.lds
APPS    := mtrrdump.efi mtrrfix.efi mtrrfix-report.efi
TESTS   := test-mtrrbreak.efi mtrrfix-testhang.efi

all: $(APPS)

tests: $(TESTS)

%.so: %.o
	ld $(LDFLAGS) $(EFILIB)/crt0-efi-x86_64.o $< -o $@ -lefi -lgnuefi

%.efi: %.so
	objcopy -j .text -j .sdata -j .data -j .rodata -j .dynamic -j .dynsym -j .rel -j .rela \
	        -j '.rel.*' -j '.rela.*' -j .reloc -O pei-x86-64 --subsystem=10 $< $@

%.o: %.c mtrr.h report.h mtrrwrite.h
	gcc $(CFLAGS) -c $< -o $@

mtrrfix-testhang.o: mtrrfix.c mtrr.h report.h mtrrwrite.h
	gcc $(CFLAGS) -DTEST_HANG -c $< -o $@

mtrrfix-report.o: mtrrfix.c mtrr.h report.h mtrrwrite.h
	gcc $(CFLAGS) -DAPPLY=0 -c $< -o $@

clean:
	rm -f *.o *.so *.efi

.PHONY: all tests clean
.PRECIOUS: %.so %.o
