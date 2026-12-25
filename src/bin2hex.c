#include "memory.h"

#include <stdio.h>

/* Print a program binary as one 32-bit hex word per line, covering all of
 * memory, so Verilog $readmemh starts from the same zeroed RAM as mem_init. */
int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s program.bin\n", argv[0]);
        return 2;
    }
    FILE *f = fopen(argv[1], "rb");
    if (!f) {
        fprintf(stderr, "cannot open %s\n", argv[1]);
        return 1;
    }
    static Memory m;
    size_t n = fread(m.bytes, 1, MEM_SIZE, f);
    fclose(f);
    if (n == 0) {
        fprintf(stderr, "%s is empty\n", argv[1]);
        return 1;
    }
    for (uint32_t addr = 0; addr < MEM_SIZE; addr += 4) {
        printf("%08x\n", mem_read32(&m, addr));
    }
    return 0;
}
