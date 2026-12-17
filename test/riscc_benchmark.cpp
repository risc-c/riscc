// Standalone RC32 Full /32 benchmark fixture. The CPU and benchmark programs
// are unchanged. A ready 16-bit SRAM port supplies the same memory timing as
// riscc_test.cpp; simulation-only MMIO supplies UART and a coherent clock.
#include "Vriscc.h"
#include "verilated.h"
#include <array>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <limits>
#include <string>
#include <vector>

static uint64_t number(const char *value)
{
    char *end = nullptr;
    errno = 0;
    const auto result = std::strtoull(value, &end, 0);
    if (errno || !value[0] || value[0] == '-' || !end || *end) {
        std::fprintf(stderr, "Invalid unsigned integer: %s\n", value);
        std::exit(2);
    }
    return result;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        std::fprintf(stderr, "Usage: %s IMAGE.bin [--max-cycles N] "
            "[--cycle-base N] [--report-write BYTE_ADDR] [--report-timer]\n", argv[0]);
        return 2;
    }
    uint64_t max_cycles = 20000000000ULL, cycle_base = 0;
    uint64_t report_write = std::numeric_limits<uint64_t>::max();
    bool report_timer = false;
    for (int i = 2; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--report-timer")) {
            report_timer = true;
            continue;
        }
        if (i + 1 >= argc) {
            std::fprintf(stderr, "Missing value for %s\n", argv[i]);
            return 2;
        }
        const std::string option = argv[i];
        const uint64_t value = number(argv[++i]);
        if (option == "--max-cycles") max_cycles = value;
        else if (option == "--cycle-base") cycle_base = value;
        else if (option == "--report-write") report_write = value;
        else {
            std::fprintf(stderr, "Unknown option: %s\n", option.c_str());
            return 2;
        }
    }
    if (!max_cycles) {
        std::fprintf(stderr, "--max-cycles must be positive\n");
        return 2;
    }

    std::ifstream input(argv[1], std::ios::binary);
    if (!input) {
        std::fprintf(stderr, "Cannot open image: %s\n", argv[1]);
        return 2;
    }
    const std::vector<unsigned char> bytes((std::istreambuf_iterator<char>(input)), {});
    std::array<uint16_t, 32768> memory{};
    if (bytes.size() > memory.size() * 2) {
        std::fprintf(stderr, "Image exceeds 64 KiB\n");
        return 2;
    }
    for (size_t i = 0; i < bytes.size(); ++i)
        memory[i / 2] |= static_cast<uint16_t>(bytes[i]) << ((i & 1) * 8);

    Verilated::commandArgs(argc, argv);
    Vriscc top;
    top.clk = 0;
    top.rst = 1;
    top.irq = 0;
    top.mem_rdata = 0;
    top.mem_ready = 0;
    top.eval();
    std::puts("BENCHMARK_CONFIG core=rc32-full32 xlen=32 profile=2 mdu=0 memory_bits=16 rf=sync");

    constexpr uint32_t clock_first = 0xffffffd0u >> 1;
    constexpr uint32_t uart_data = 0xffffffe0u >> 1;
    constexpr uint32_t uart_state = 0xffffffe4u >> 1;
    constexpr uint32_t marker = 0xfffffff8u >> 1;
    constexpr uint32_t result = 0xfffffffcu >> 1;
    uint64_t snapshot = 0;
    for (uint64_t cycle = 0; cycle < max_cycles && !Verilated::gotFinish(); ++cycle) {
        top.rst = cycle < 4;
        top.mem_ready = 0;
        top.mem_rdata = 0xdead;
        top.eval();

        const bool request = top.mem_valid;
        const uint32_t address = top.mem_addr;
        const uint64_t byte_address = static_cast<uint64_t>(address) * 2;
        const bool write = top.mem_we;
        const unsigned mask = top.mem_wmask;
        const uint16_t data = top.mem_wdata;
        const bool clock_read = !write && address >= clock_first && address < clock_first + 4;
        if (request) {
            const bool uart = address == uart_data || address == uart_data + 1 ||
                              address == uart_state || address == uart_state + 1;
            const bool test_write = write && address >= marker;
            if (address >= memory.size() && !clock_read && !uart && !test_write) {
                std::fprintf(stderr, "Address outside SRAM/MMIO: 0x%08llx\n",
                    static_cast<unsigned long long>(byte_address));
                return 1;
            }
            uint16_t response = 0;
            if (!write) {
                if (clock_read) {
                    if (address == clock_first) snapshot = cycle_base + cycle;
                    response = static_cast<uint16_t>(snapshot >> ((address - clock_first) * 16));
                    if (report_timer && !top.rst)
                        std::printf("CLOCK_READ cycle=%llu address=0x%08llx value=0x%04x\n",
                            static_cast<unsigned long long>(cycle),
                            static_cast<unsigned long long>(byte_address), response);
                } else if (address == uart_state) response = 1; // UART TX ready
                else if (address < memory.size()) response = memory[address];
            }
            top.mem_rdata = ((mask & 1) ? (response & 0x00ff) : 0) |
                            ((mask & 2) ? (response & 0xff00) : 0);
            top.mem_ready = 1;
            top.eval();
            if (!top.mem_valid || top.mem_addr != address || top.mem_we != write ||
                top.mem_wmask != mask || (write && top.mem_wdata != data)) {
                std::fprintf(stderr, "Memory request changed on ready\n");
                return 1;
            }
        }

        top.clk = 1;
        top.eval();
        if (request && write && !top.rst) {
            if (address < memory.size()) {
                uint16_t &word = memory[address];
                if (mask & 1) word = (word & 0xff00) | (data & 0x00ff);
                if (mask & 2) word = (word & 0x00ff) | (data & 0xff00);
                if (byte_address == report_write)
                    std::printf("MARKER cycle=%llu value=%u\n",
                        static_cast<unsigned long long>(cycle), static_cast<unsigned>(word));
            } else if (address == marker && byte_address == report_write) {
                std::printf("MARKER cycle=%llu value=%u\n",
                    static_cast<unsigned long long>(cycle), static_cast<unsigned>(data));
            } else if (address == uart_data && (mask & 1)) {
                std::putchar(data & 0xff);
            } else if (address == result && mask == 3) {
                std::printf("BENCHMARK_DONE core=rc32-full32 cycles=%llu result=0x%04x\n",
                    static_cast<unsigned long long>(cycle), data);
                top.final();
                return data == 0x600d ? 0 : 1;
            }
        }
        top.clk = 0;
        top.eval();
    }
    std::fprintf(stderr, "Benchmark timeout after %llu cycles\n",
        static_cast<unsigned long long>(max_cycles));
    top.final();
    return 1;
}
