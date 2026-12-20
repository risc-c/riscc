// Shared black-box Verilator testbench for the whole RISC-C core family
// (rc16-1/2/4/8/16, nano): build any core against it with the corresponding
// top module (riscc_serial, riscc_wide, riscc_nano, or another renamed RTL top).
// so every top compiles into the same Vriscc class.  Drives only the
// architectural memory/irq interface -- no internal signals.
//
// Memory model: 32K x 16 synchronous single-port RAM (1-cycle read latency,
// like a synchronous FPGA RAM). Loads a little-endian binary image at word 0.
//
// The final eight native words are MMIO. Decode before mirroring RAM so
// RC32 MMIO never touches the top of the low 64 KiB window.
// Usage: tb <image.bin> [max_cycles] [--max-cycles N] [--irq-at N]
//           [--trace] [--dump-written] [--uart-expect-line TEXT]
//           [--mem-stall-seed N] [--stop-at-write BYTE_ADDR]
//           [--report-write BYTE_ADDR] [--report-stalls]
// --irq-at raises one IRQ at cycle N. Reading the test IRQ port acknowledges
// it. Exit status follows the result word (0x600D means pass).
// --uart-expect-line supplies an always-ready TX UART and succeeds when the
// emitted line matches TEXT. RC32 uses the SDK's 32-bit UART registers at
// 0xFFFFFFE0 (data) and 0xFFFFFFE4 (status) instead of the RC16 pair.
// --trace requires a RISCC_TRACE/RISCC_TB_TRACE build and prints one
// architectural TRACE line per committed instruction.

#ifndef RISCC_TB_HEADER
#define RISCC_TB_HEADER "Vriscc.h"
#endif
#ifndef RISCC_TB_TOP
#define RISCC_TB_TOP Vriscc
#endif
#ifndef RISCC_TB_TRACE_DRAIN
#define RISCC_TB_TRACE_DRAIN 2
#endif

#include RISCC_TB_HEADER
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

static uint16_t mem[32768];
static uint8_t mem_written[32768];

// The memory array and MMIO map count halfwords, even for RC32 Fast.
#ifdef RISCC_TB_WORD_PORT
using bus_data_t = uint32_t;
static constexpr unsigned bus_halfwords = 2;
#else
using bus_data_t = uint16_t;
static constexpr unsigned bus_halfwords = 1;
#endif
#ifdef RISCC_TB_RC32
static constexpr uint32_t io_base = 0xffffffe0u >> 1;
static constexpr uint32_t stride = 2;
#else
static constexpr uint32_t io_base = 0xfff0u >> 1;
static constexpr uint32_t stride = 1;
#endif
static constexpr uint32_t uart_data_addr = io_base;
static constexpr uint32_t uart_state_addr = io_base + stride;
static constexpr uint32_t timer_addr = io_base + 2 * stride;
static constexpr uint32_t irq_state_addr = io_base + 3 * stride;
static constexpr uint32_t test_irq_addr = io_base + 5 * stride;
static constexpr uint32_t result_addr = io_base + 7 * stride;

// The generic fixture models a 50 MHz clock and a 1 kHz one-shot timer.
static uint16_t ticks, countdown;
static bool timer_pending, timer_enabled;
static uint16_t result, irq_write;
static bool irq_written;

static uint16_t read_fixture(uint32_t addr, bool uart_enabled)
{
    if (addr == uart_state_addr && (uart_enabled || stride == 2))
        return 1;
    if (addr == timer_addr)
        return ticks;
    if (addr == irq_state_addr)
        return timer_pending ? 2 : 0;
    if (addr == result_addr)
        return result;
    return stride == 2 && addr >= io_base ? 0 : mem[addr & 0x7FFF];
}

#ifdef RISCC_TB_MEM_PIPELINED
static bus_data_t masked_response(uint32_t addr, uint16_t low, unsigned mask)
{
    bus_data_t result = ((mask & 1) ? (low & 0x00FF) : 0) |
                        ((mask & 2) ? (low & 0xFF00) : 0);
#ifdef RISCC_TB_WORD_PORT
    const uint32_t high = uint32_t(read_fixture(addr + 1, false)) << 16;
    if (mask & 4) result |= high & 0x00FF0000;
    if (mask & 8) result |= high & 0xFF000000;
#else
    (void)addr;
#endif
    return result;
}
#endif

#ifdef RISCC_TB_NANO_RAM
// Load the local portion of the same flat image and include EBR stores in
// --dump-written without exposing the private register rows on the bus.
extern "C" int nano_init(int index) { return mem[index]; }
extern "C" void nano_store(int index, int value)
{
    mem[index] = value;
    mem_written[index] = 1;
}
#endif

#ifdef RISCC_TB_TRACE
static void print_trace(RISCC_TB_TOP *top, uint64_t step)
{
    if (!top->trace_valid)
        return;

#ifdef RISCC_TB_RC32
    printf("TRACE step=%llu pc=%08X ir=%04X ie=%u "
        "r=%08X,%08X,%08X,%08X,%08X,%08X,%08X,%08X "
        "s=%08X,%08X,%08X,%08X,%08X,%08X,%08X,%08X\n",
        (unsigned long long)step,
        (unsigned)top->trace_pc,
        (unsigned)top->trace_ir,
        (unsigned)top->trace_ie,
        (unsigned)top->trace_r0, (unsigned)top->trace_r1,
        (unsigned)top->trace_r2, (unsigned)top->trace_r3,
        (unsigned)top->trace_r4, (unsigned)top->trace_r5,
        (unsigned)top->trace_r6, (unsigned)top->trace_r7,
        (unsigned)top->trace_s0, (unsigned)top->trace_s1,
        (unsigned)top->trace_s2, (unsigned)top->trace_s3,
        (unsigned)top->trace_s4, (unsigned)top->trace_s5,
        (unsigned)top->trace_s6, (unsigned)top->trace_s7);
#else
    printf("TRACE step=%llu pc=%04X ir=%04X ie=%u "
        "r=%04X,%04X,%04X,%04X,%04X,%04X,%04X,%04X "
        "s=%04X,%04X,%04X,%04X,%04X,%04X,%04X,%04X\n",
        (unsigned long long)step,
        (unsigned)top->trace_pc,
        (unsigned)top->trace_ir,
        (unsigned)top->trace_ie,
        (unsigned)top->trace_r0, (unsigned)top->trace_r1,
        (unsigned)top->trace_r2, (unsigned)top->trace_r3,
        (unsigned)top->trace_r4, (unsigned)top->trace_r5,
        (unsigned)top->trace_r6, (unsigned)top->trace_r7,
        (unsigned)top->trace_s0, (unsigned)top->trace_s1,
        (unsigned)top->trace_s2, (unsigned)top->trace_s3,
        (unsigned)top->trace_s4, (unsigned)top->trace_s5,
        (unsigned)top->trace_s6, (unsigned)top->trace_s7);
#endif
}
#endif

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    if (argc < 2)
    {
        fprintf(stderr, "usage: %s <image.bin> [max_cycles]\n", argv[0]);
        return 2;
    }

    FILE *f = fopen(argv[1], "rb");
    if (!f)
    {
        perror(argv[1]);
        return 2;
    }
    uint8_t bytes[sizeof mem];
    memset(bytes, 0, sizeof bytes);
    size_t n = fread(bytes, 1, sizeof bytes, f);
    fclose(f);
    memset(mem_written, 0, sizeof mem_written);
    for (size_t i = 0; i < sizeof mem / sizeof mem[0]; i++)
        mem[i] = (uint16_t)(bytes[2 * i] | (bytes[2 * i + 1] << 8));
    fprintf(stderr, "loaded %zu bytes\n", n);

    uint64_t max_cycles = 2000000;
    int64_t irq_at = -1;
    int irq_at_fired = 0;
    int trace = 0;
    int dump_written = 0;
    int64_t stop_at_write = -1;
    int64_t report_at_write = -1;
    int report_stalls = 0;
    uint32_t mem_stall_seed = 0;
    const char *uart_expect_line = nullptr;
    for (int i = 2; i < argc; i++)
    {
        if (!strcmp(argv[i], "--irq-at") && i + 1 < argc)
            irq_at = strtoll(argv[++i], nullptr, 0);
        else if (!strcmp(argv[i], "--max-cycles") && i + 1 < argc)
            max_cycles = strtoull(argv[++i], nullptr, 0);
        else if (!strcmp(argv[i], "--trace"))
            trace = 1;
        else if (!strcmp(argv[i], "--dump-written"))
            dump_written = 1;
        else if (!strcmp(argv[i], "--stop-at-write") && i + 1 < argc)
            stop_at_write = strtoll(argv[++i], nullptr, 0);
        else if (!strcmp(argv[i], "--report-write") && i + 1 < argc)
            report_at_write = strtoll(argv[++i], nullptr, 0);
        else if (!strcmp(argv[i], "--report-stalls"))
            report_stalls = 1;
        else if (!strcmp(argv[i], "--mem-stall-seed") && i + 1 < argc)
            mem_stall_seed = strtoul(argv[++i], nullptr, 0);
        else if (!strcmp(argv[i], "--uart-expect-line") && i + 1 < argc)
            uart_expect_line = argv[++i];
        else
            max_cycles = strtoull(argv[i], nullptr, 0);
    }

#ifndef RISCC_TB_TRACE
    if (trace)
{
        fprintf(stderr, "--trace needs a testbench built with RISCC_TRACE and RISCC_TB_TRACE\n");
        return 2;
}
#endif

    RISCC_TB_TOP *top = new RISCC_TB_TOP;

    uint16_t rdata = 0;
    int irq = 0;
#ifdef RISCC_TB_MEM_PIPELINED
    // Fast uses a split request/response handshake.  Commands presented with
    // CYC and STB are accepted when STALL is low; their responses are returned
    // later with ACK. Keep one accepted request in flight, while allowing the
    // ACK edge and a new acceptance to coincide.
    uint32_t mem_ack_state = mem_stall_seed ? mem_stall_seed ^ 0x2468ace0u : 1u;
    uint32_t mem_stall_state = mem_stall_seed ? mem_stall_seed ^ 0x9e3779b9u : 1u;
    uint32_t mem_reply_state = mem_stall_seed ? mem_stall_seed ^ 0x7f4a7c15u : 1u;
    int mem_pending = 0;
    unsigned mem_ack_wait = 0;
    bus_data_t pending_rdata = 0;
#elif defined(RISCC_TB_MEM_HANDSHAKE)
    uint32_t mem_stall_state = mem_stall_seed ? mem_stall_seed : 1;
    unsigned mem_wait = 0;
    int mem_pending = 0;
    uint32_t pending_addr = 0;
    uint16_t pending_wdata = 0;
    int pending_we = 0;
    int pending_wmask = 0;
#endif

#ifdef RISCC_TB_MEM_PIPELINED
    auto next_mem_random = [](uint32_t &state) {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        return state;
    };
#endif

    top->clk = 0;
    top->rst = 1;
    top->irq = 0;
    top->mem_rdata = 0;
#ifdef RISCC_TB_MEM_PIPELINED
    top->mem_ack = 0;
    top->mem_stall = 0;
#elif defined(RISCC_TB_MEM_HANDSHAKE)
    top->mem_ready = 0;
#endif
    top->eval();

    uint64_t cyc = 0;
    uint64_t trace_step = 0;
    int done = 0;
    int uart_done = 0;
    int done_trace_age = 0;
    int trace_printed = 0;
    int marker_done = 0;
    int external_irq_pending = 0;
    int external_irq_acked = 0;
    std::string uart_line;
    for (; cyc < max_cycles; cyc++)
    {
        trace_printed = 0;
        if (cyc == 4)
            top->rst = 0;

        if (!irq_at_fired && irq_at >= 0 && cyc >= (uint64_t)irq_at) {
            irq = 1;
            irq_at_fired = 1;
            external_irq_pending = 1;
        }
        if (cyc > 4 && (cyc - 4) % 50000 == 0) {
            ++ticks;
            if (countdown && --countdown == 0)
                timer_pending = true;
        }
        top->irq = irq || (timer_enabled && timer_pending);

        uint32_t addr = 0;
        int      we = 0;
        bus_data_t wdata = 0;
        int      wmask = 0;
        int      request_accepted = 0;
        int      request_complete = 0;

#ifdef RISCC_TB_MEM_PIPELINED
        // Fast has independent request acceptance and response completion.
        // The default target accepts immediately and returns reads one clock
        // later. A seeded run mixes same-edge and delayed replies and
        // independently inserts Wishbone pipeline acceptance stalls.
        const int ack_now = mem_pending && mem_ack_wait == 1;
        const int response_waiting = mem_pending && !ack_now;
        int mem_stall = 0;
        if (mem_stall_seed) {
            mem_stall_state = next_mem_random(mem_stall_state);
            mem_stall = (mem_stall_state & 3u) == 0;
        }
        top->mem_ack = ack_now;
        top->mem_stall = mem_stall;
        top->mem_rdata = ack_now ? pending_rdata : 0xDEAD;
        top->eval();

        addr = top->mem_addr * bus_halfwords;
        we = top->mem_we;
        wdata = top->mem_wdata;
        wmask = top->mem_wmask;
        const int request_offer = top->mem_cyc && top->mem_stb;
        const int request = request_offer && !top->mem_stall;

        // A seeded target sometimes answers a newly offered command on the
        // same edge. First settle the command, then drive its response/data
        // before the edge so the core observes a genuine immediate ACK.
        int immediate_accept = 0;
        if (mem_stall_seed && !mem_pending && request &&
            (next_mem_random(mem_reply_state) & 3u) == 0) {
            immediate_accept = 1;
            if (!we) {
                const int response_irq_read = !top->rst &&
                    addr == test_irq_addr;
                const uint16_t response = response_irq_read ? (irq ? 1 : 0) :
                    read_fixture(addr, uart_expect_line && !top->rst);
                pending_rdata = masked_response(addr, response, wmask);
            }
            top->mem_ack = 1;
            top->mem_rdata = we ? 0xDEAD : pending_rdata;
            top->eval();
            if (!top->mem_cyc || !top->mem_stb ||
                top->mem_addr * bus_halfwords != addr || top->mem_we != we ||
                top->mem_wdata != wdata || top->mem_wmask != wmask) {
                fprintf(stderr,
                    "Memory command changed with immediate ACK at cycle %llu\n",
                    (unsigned long long)cyc);
                delete top;
                return 1;
            }
        }

        if (mem_pending && !top->mem_cyc) {
            fprintf(stderr,
                "Memory cycle ended with response pending at cycle %llu\n",
                (unsigned long long)cyc);
            delete top;
            return 1;
        }

        if (request) {
            if (mem_pending && !ack_now) {
                fprintf(stderr,
                    "Memory request accepted with response pending at "
                    "cycle %llu\n", (unsigned long long)cyc);
                delete top;
                return 1;
            }
            request_accepted = 1;

            // Snapshot reads when the request is accepted.  MMIO reads use
            // the same fixture behavior as the legacy handshake model, but
            // their response is delayed until the ACK edge.
            if (!we && !immediate_accept) {
                const int response_irq_read = !top->rst &&
                    addr == test_irq_addr;
                const uint16_t response = response_irq_read ? (irq ? 1 : 0) :
                    read_fixture(addr, uart_expect_line && !top->rst);
                pending_rdata = masked_response(addr, response, wmask);
            }

            if (!immediate_accept) {
                mem_pending = 1;
                mem_ack_wait = mem_stall_seed ?
                    1u + (next_mem_random(mem_ack_state) & 3u) : 1u;
            }
        }

        if (report_stalls && response_waiting)
            printf("WAIT cycle=%llu\n", (unsigned long long)cyc);
        if (mem_pending && !ack_now && !request_accepted && mem_ack_wait > 1)
            mem_ack_wait--;
        if (ack_now && !request_accepted) {
            mem_pending = 0;
            mem_ack_wait = 0;
        }

        // ACK is the response completion event seen by the core.  The
        // accepted request event above drives architectural side effects.
        request_complete = ack_now || immediate_accept;

#elif defined(RISCC_TB_MEM_HANDSHAKE)
        // A native request remains asserted and stable until ready. Poison the
        // input afterward to verify that the core captured a completed read.
        top->mem_ready = 0;
        top->mem_rdata = 0xDEAD;
        top->eval();

        addr = top->mem_addr;
        we = top->mem_we;
        wdata = top->mem_wdata;
        wmask = top->mem_wmask;
        const int request = top->mem_valid;

        if (mem_pending &&
            (!request || addr != pending_addr || we != pending_we ||
             (we && wdata != pending_wdata) || wmask != pending_wmask)) {
            fprintf(stderr,
                "Memory request changed before ready at cycle %llu: "
                "addr %08x/%08x we %d/%d data %04x/%04x mask %x/%x\n",
                (unsigned long long)cyc, pending_addr, addr,
                pending_we, we, pending_wdata, wdata,
                pending_wmask, wmask);
            delete top;
            return 1;
        }

        if (request && !mem_pending) {
            mem_pending = 1;
            pending_addr = addr;
            pending_we = we;
            pending_wdata = wdata;
            pending_wmask = wmask;
            if (mem_stall_seed) {
                mem_stall_state ^= mem_stall_state << 13;
                mem_stall_state ^= mem_stall_state >> 17;
                mem_stall_state ^= mem_stall_state << 5;
                mem_wait = mem_stall_state & 3;
            } else {
                mem_wait = 0;
            }
        }

        if (mem_pending && mem_wait == 0) {
            const int response_irq_read = !we && !top->rst &&
                addr == test_irq_addr;
            const uint16_t response = response_irq_read ? (irq ? 1 : 0) :
                read_fixture(addr, uart_expect_line && !we && !top->rst);
            top->mem_rdata =
                ((wmask & 1) ? (response & 0x00FF) : 0) |
                ((wmask & 2) ? (response & 0xFF00) : 0);
            top->mem_ready = 1;
            top->eval();
            request_complete = 1;
            request_accepted = 1;
        } else if (mem_pending) {
            if (report_stalls)
                printf("STALL cycle=%llu\n", (unsigned long long)cyc);
            mem_wait--;
        }
#else
        // Present the prior synchronous response and settle response-driven
        // next-address logic before sampling the current request.
        top->mem_rdata = rdata;
        top->eval();

        // Sample the core's memory request during the current (pre-edge) cycle
        addr = top->mem_addr;

        we = top->mem_we;
        wdata = top->mem_wdata;
        wmask = top->mem_wmask;
#ifdef RISCC_TB_MEM_OE_N
        request_complete = top->mem_we || !top->mem_oe_n;
#else
        request_complete = 1;
#endif
        request_accepted = request_complete;
#endif

#ifdef RISCC_TB_WORD_PORT
        // The reply is already in bus lanes. Decode upper-only transfers at
        // their own halfword address for MMIO side effects and write markers.
        if ((wmask & 12) && !(wmask & 3)) {
            ++addr;
            wdata >>= 16;
            wmask >>= 2;
        }
#endif
        const uint16_t fixture_addr = addr & 0x7FFF;

        top->clk = 1;
        top->eval();

        // Synchronous memory commits at the posedge
        const int test_irq_read = request_accepted &&
            !we && !top->rst && addr == test_irq_addr;
        const uint16_t test_irq_cause = irq ? 1 : 0;
        if (test_irq_read) {
            if (external_irq_pending) {
                external_irq_pending = 0;
                external_irq_acked = 1;
            }
            irq = 0;
        }

        if (request_accepted && we && !top->rst)
        {
            const bool ram = stride == 1 || addr < io_base;
            uint16_t old = ram ? mem[fixture_addr] : 0;
            uint16_t nw  = old;
            if (wmask & 1) nw = (uint16_t)((nw & 0xFF00) | (wdata & 0x00FF));
            if (wmask & 2) nw = (uint16_t)((nw & 0x00FF) | (wdata & 0xFF00));
            if (addr == timer_addr) {
                countdown = nw;
                timer_pending = false;
            } else if (addr == irq_state_addr) {
                timer_enabled = (nw & 2) != 0;
            } else if (addr == test_irq_addr) {
                irq = 1;
                irq_written = true;
                irq_write = nw;
            } else if (addr == result_addr) {
                result = nw;
                done = 1;
            } else if (ram) {
                if (wmask & 3) {
                    mem[fixture_addr] = nw;
                    mem_written[fixture_addr] = 1;
                }
#ifdef RISCC_TB_WORD_PORT
                if (wmask & 12) {
                    uint16_t &high = mem[fixture_addr + 1];
                    if (wmask & 4) high = (high & 0xFF00) | ((wdata >> 16) & 0x00FF);
                    if (wmask & 8) high = (high & 0x00FF) | ((wdata >> 16) & 0xFF00);
                    mem_written[fixture_addr + 1] = 1;
                }
#endif
            }
            if (stop_at_write >= 0 && addr == (static_cast<uint64_t>(stop_at_write) >> 1))
                marker_done = 1;
            if (report_at_write >= 0 && addr == (static_cast<uint64_t>(report_at_write) >> 1))
                printf("MARKER cycle=%llu value=%u\n",
                    (unsigned long long)cyc, unsigned(nw));
            if (uart_expect_line && addr == uart_data_addr && (wmask & 1))
            {
                const char ch = char(wdata & 0xFF);
                putchar(ch);
                fflush(stdout);
                if (ch == '\n')
                {
                    if (uart_line == uart_expect_line)
                        uart_done = 1;
                    uart_line.clear();
                }
                else
                    uart_line.push_back(ch);
            }
        }
#ifdef RISCC_TB_TRACE
        if (trace && top->trace_valid)
{
            print_trace(top, trace_step);
            trace_step++;
            trace_printed = 1;
}
#endif
#ifdef RISCC_TB_MEM_HANDSHAKE
#ifndef RISCC_TB_MEM_PIPELINED
        if (request_complete)
            mem_pending = 0;
#endif
#else
        if (request_complete && !we) {
            rdata = test_irq_read ? test_irq_cause :
                read_fixture(addr, uart_expect_line && !top->rst);
        }
#endif

        top->clk = 0;
        top->eval();

        if (marker_done)
        {
            printf("MARKER cycle=%llu\n", (unsigned long long)cyc);
            delete top;
            return 0;
        }

        // A pipelined core can commit the result store before its trace
        // record reaches the trace output.  Allow two drain cycles; memory
        // serialization prevents a younger instruction from overtaking it.
        if ((done || uart_done) && (!trace ||
            (done_trace_age >= RISCC_TB_TRACE_DRAIN && trace_printed)))
            break;
        if ((done || uart_done) && trace)
            done_trace_age++;
    }

    if (uart_expect_line)
    {
        if (!uart_done)
        {
            printf("UART TIMEOUT after %llu cycles\n", (unsigned long long)cyc);
            delete top;
            return 1;
        }
        printf("UART PASS after %llu cycles\n", (unsigned long long)cyc);
        delete top;
        return 0;
    }
    if (!done)
    {
        printf("TIMEOUT after %llu cycles, result=0x%04X\n",
            (unsigned long long)cyc, result);
        delete top;
        return 1;
    }
    if (irq_at >= 0 && !external_irq_acked)
    {
        printf("IRQ NOT ACKNOWLEDGED: requested cycle=%lld fired=%d\n",
            (long long)irq_at, irq_at_fired);
        delete top;
        return 1;
    }
    if (dump_written)
    {
        for (size_t i = 0; i < sizeof mem / sizeof mem[0]; i++)
            if (mem_written[i])
                printf("MEM 0x%04X 0x%04X\n", (unsigned)i, (unsigned)mem[i]);
        if (irq_written)
            printf("MEM 0x%04X 0x%04X\n", test_irq_addr, unsigned(irq_write));
        printf("MEM 0x%04X 0x%04X\n", result_addr, unsigned(result));
    }
    printf("done after %llu cycles, result=0x%04X: %s\n",
        (unsigned long long)cyc, result,
        result == 0x600D ? "PASS" : "FAIL");
    delete top;
    return result == 0x600D ? 0 : 1;
}
