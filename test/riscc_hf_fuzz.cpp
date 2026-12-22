// Verilator fixture for riscc_fuzz.compare_final_state (RC32, no retire trace).
#include "Vriscc.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>

static constexpr uint32_t irq_addr = 0xfffffff4u, result_addr = 0xfffffffcu;
static uint8_t ram[65536];
static bool written[sizeof ram / 2];

static unsigned half(uint32_t addr)
{
    return ram[addr] | (ram[addr + 1] << 8);
}

int main(int argc, char **argv)
{
    if (argc < 2) return 1;
    unsigned limit = 400000, seed = 1, irq_at = ~0u, marker = ~0u;
    bool application = false;
    for (int i = 2; i < argc; ++i) {
        if (!strcmp(argv[i], "--dump-written")) continue;
        if (!strcmp(argv[i], "--application")) { application = true; continue; }
        if (i + 1 == argc) return 1;
        unsigned value = strtoul(argv[i + 1], nullptr, 0);
        if (!strcmp(argv[i], "--max-cycles")) limit = value;
        else if (!strcmp(argv[i], "--mem-stall-seed")) seed = value;
        else if (!strcmp(argv[i], "--irq-at")) irq_at = value;
        else if (!strcmp(argv[i], "--report-write")) marker = value;
        else return 1;
        ++i;
    }
    FILE *image = fopen(argv[1], "rb");
    if (!image || !fread(ram, 1, sizeof ram, image) || !feof(image)) {
        printf("Cannot load image: %s\n", argv[1]);
        return 1;
    }
    fclose(image);

    Verilated::threadContextp()->threads(1);
    Vriscc top;
    top.iflush_ack = 1;
    top.imem_rdata = 0;
    std::mt19937 rng(seed);
    unsigned wait = 0, result = 0;
    uint32_t response = 0;
    uint64_t snapshot = 0;
    bool irq = false, irq_acked = false, flushed = false, done = false;
    unsigned cycle = 0;
    for (; cycle < limit; ++cycle) {
        if (cycle == irq_at) irq = true;
        top.clk = 0;
        top.rst = cycle < 4;
        top.irq = irq;
        top.dmem_ack = wait == 1;
        top.dmem_rdata = top.dmem_ack ? response : 0;
        // A new command can replace the outstanding one on its ACK edge.
        top.dmem_stall = wait > 1 || (!application && (rng() & 3) == 0);
        top.eval();

        unsigned insn = top.imem_rdata;
        if (top.imem_en) {
            uint32_t addr = top.imem_addr << 1;
            insn = addr < sizeof ram ? half(addr) : 0;
        }
        if (!top.rst && top.iflush_req) flushed = true;
        if (wait && !top.dmem_cyc) {
            printf("Dropped CYC before ACK at cycle %u\n", cycle);
            return 1;
        }
        if (wait) --wait;
        if (!top.rst && top.dmem_cyc && top.dmem_stb && !top.dmem_stall) {
            uint32_t addr = top.dmem_addr << 2;
            wait = application ? 1 : 1 + (rng() & 3);
            response = 0;
            if (addr == irq_addr && !top.dmem_we && irq) {
                response = 1;
                irq = false;
                irq_acked = true;
            } else if (addr == result_addr && top.dmem_we &&
                       (top.dmem_wmask == 15 || (application && top.dmem_wmask == 3))) {
                result = application ? top.dmem_wdata & 0xffff : top.dmem_wdata;
                done = true;
            } else if (application && !top.dmem_we && addr == 0xffffffd0u) {
                snapshot = cycle;
                response = uint32_t(snapshot);
            } else if (application && !top.dmem_we && addr == 0xffffffd4u) {
                response = snapshot >> 32;
            } else if (application && addr == 0xffffffe4u) {
                response = 1; // UART transmitter ready
            } else if (application && addr == 0xffffffe0u && top.dmem_we) {
                putchar(top.dmem_wdata & 0xff);
            } else if (application && addr == 0xfffffff8u && top.dmem_we) {
                printf("MARKER cycle=%u value=%u\n", cycle, top.dmem_wdata);
            } else if (addr >= sizeof ram) {
                printf("Unexpected data access 0x%08X at cycle %u\n", addr, cycle);
                return 1;
            } else if (top.dmem_we) {
                for (unsigned lane = 0; lane < 4; ++lane) {
                    if (top.dmem_wmask & (1u << lane)) {
                        ram[addr + lane] = top.dmem_wdata >> (8 * lane);
                        written[(addr + lane) / 2] = true;
                    }
                }
                if (addr == marker) printf("MARKER cycle=%u\n", cycle);
            } else {
                response = half(addr) | (half(addr + 2) << 16);
            }
        }
        top.clk = 1;
        top.eval();
        // The core samples the previous instruction on this edge.
        top.imem_rdata = insn;
        if (done && !wait) break;
    }
    top.final();
    if (!done || wait || (!application && !flushed) || (irq_at != ~0u && !irq_acked)) {
        printf("FAIL done=%d wait=%u iflush=%d irq_acked=%d\n", done, wait, flushed, irq_acked);
        return 1;
    }
    if (application) {
        printf("result=0x%08X cycles=%u\n", result, cycle);
        return result != 0x600d;
    }
    // The ISS records RAM and the result port in halfword address order.
    for (unsigned i = 0; i < sizeof ram / 2; ++i)
        if (written[i]) printf("MEM 0x%04X 0x%04X\n", i, half(2 * i));
    printf("MEM 0x%04X 0x%04X\n", result_addr >> 1, result & 0xffff);
    printf("result=0x%08X: %s\n", result, result == 0x600d ? "PASS" : "FAIL");
    return result != 0x600d;
}
