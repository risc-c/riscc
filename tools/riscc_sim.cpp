#include "riscc_cached_model.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <memory>
#include <map>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#if defined(__unix__) || defined(__APPLE__)
#include <sys/select.h>
#endif
#ifndef RISCC_HEADLESS
#include <SDL.h>
#include <stb/stb_image_write.h>
#endif

#ifndef RISCC_VERSION
#define RISCC_VERSION "unknown"
#endif

namespace
{

// The top eight native words are I/O slots. RC16 constants below are
// halfword indices; the RC32 decoder uses full byte addresses.
constexpr uint16_t TIMER_W = 0x7ffa;      // byte 0xfff4: read ticks, write delay
constexpr uint16_t IRQ_STATE_W = 0x7ffb;  // byte 0xfff6: read pending, write enables
constexpr uint16_t UART_DATA_W = 0x7ff8;  // byte 0xfff0: write TX, read RX
constexpr uint16_t UART_STATE_W = 0x7ff9; // byte 0xfff2: read status, write IRQ enables
constexpr uint16_t TEST_IRQ_W = 0x7ffd;   // byte 0xfffa: read ack, write raise
constexpr uint16_t RESULT_W = 0x7fff;     // byte 0xfffe: test result
constexpr uint32_t RC32_UART_DATA = 0xffffffe0u;
constexpr uint32_t RC32_UART_STATE = 0xffffffe4u;
constexpr uint32_t RC32_TIMER = 0xffffffe8u;
constexpr uint32_t RC32_IRQ_STATE = 0xffffffecu;
constexpr uint32_t RC32_LED = 0xfffffff0u;
constexpr uint32_t RC32_TEST_IRQ = 0xfffffff4u;
constexpr uint32_t RC32_TEST_RESULT = 0xfffffffcu;
constexpr uint32_t BOARD_PALETTE_BASE = 0xfffff800u;
constexpr uint32_t BOARD_PALETTE_END = BOARD_PALETTE_BASE + 256u * 4u;
constexpr uint16_t RESET_PC = 0x0000;
constexpr uint64_t TIMER_TICK_HZ = 1000;
constexpr double DEFAULT_TIMER_MHZ = 50.0;

struct CycleTable
{
    uint64_t direct;
    uint64_t reg_alu;
    uint64_t slt;
    uint64_t count1_shift;
    uint64_t funnel_left;
    uint64_t funnel_right;
    uint64_t ldw_imm;
    uint64_t stw_imm;
    uint64_t index_load;
    uint64_t direct_load;
    uint64_t direct_store;
    uint64_t ret;
    uint64_t reg_jump;
    uint64_t jump16;
    uint64_t mul;
    uint64_t irq_entry;
    uint64_t variable_shift_base;
    uint64_t variable_shift_step;
    uint64_t variable_shift_one;
    uint64_t result_store_adjust;
    unsigned shift_bits_per_step = 1;

    uint64_t variable_shift(int amount) const
    {
        if (amount == 1)
            return variable_shift_one;
        const auto steps = (amount + shift_bits_per_step - 1) / shift_bits_per_step;
        return variable_shift_base + variable_shift_step * steps;
    }
};

constexpr CycleTable RC16_CYCLES =
{
    3,  // immediate ALU, branch, S-reg move, IE control, count-1 shift
    4,  // register ALU
    5,  // SLT/SLTU
    3,  // count-1 SRLI/SRAI in min/sys builds
    5,  // FSL1 stages its result through MDR writeback
    4,  // FSR1 follows the normal two-source execute path
    6,  // LD rd, [ra+simm8]
    5,  // ST rd, [ra+simm8]
    7,  // LDX
    6,  // direct-register LDB/LDBS
    5,  // direct-register STB
    4,  // RET/RETI
    5,  // register jump/call
    6,  // two-word jump/call
    22, // MUL
    2,  // interrupt entry
    2,  // variable shift base: 2*n + 2
    2,  // variable shift step
    4,  // count-one variable shift
    0,  // result store is observed at the end of the /16 store cycle
};

CycleTable cycle_table_for_fast(bool dsp)
{
    return CycleTable{
        1,              // ordinary ALU/immediate/untaken branch issue
        1,              // register ALU
        1,              // SLT/SLTU
        1,              // count-one shift completes directly in execute
        1,              // FSL1
        1,              // FSR1
        2,              // one load-response stall; younger fetch is retained
        2,              // immediate store consumes one fetch slot
        2,              // indexed/program load response
        2,              // direct byte-load response
        2,              // register-indirect store consumes one fetch slot
        3,              // return redirect/refill
        3,              // register jump/call redirect/refill
        3,              // prefetched JALL target redirect/refill
        dsp ? 2u : 9u,  // ECP5 DSP or setup plus eight radix-4 steps
        3,              // approximate IRQ redirect/refill
        0,              // no setup cycle for immediate shifts
        1,
        1,              // count-one shift completes directly in execute
        0,
        2,              // bits per Execute step
    };
}

CycleTable cycle_table_for_rc16_width(int width)
{
    if (width == 16)
        return RC16_CYCLES;

    int pass = 0;
    if (width == 1 || width == 2 || width == 4 || width == 8)
    {
        pass = 16 / width;
    }
    else
    {
        throw std::runtime_error("--width must be one of 1, 2, 4, 8, 16");
    }

    CycleTable t{};
    t.direct = 3 + pass;
    t.reg_alu = 3 + 2 * pass;
    t.slt = 3 + 3 * pass;
    t.count1_shift = 3 + 2 * pass;
    t.funnel_left = 3 + 3 * pass;
    t.funnel_right = 3 + 3 * pass;
    t.ldw_imm = 4 + 3 * pass;
    t.stw_imm = 3 + 3 * pass;
    t.index_load = 4 + 4 * pass;
    t.direct_load = t.index_load - pass;
    t.direct_store = 3 + 3 * pass;
    t.ret = 3 + 2 * pass;
    t.reg_jump = 3 + 2 * pass;
    t.jump16 = 4 + 3 * pass;
    t.mul = 3 + 18 * pass;
    t.irq_entry = 3 + pass;
    t.variable_shift_base = 3 + pass;
    t.variable_shift_step = pass;
    t.variable_shift_one = t.variable_shift_base + t.variable_shift_step;
    t.result_store_adjust = pass - 1;
    return t;
}

struct Rgb
{
    uint8_t r;
    uint8_t g;
    uint8_t b;
};

#ifndef RISCC_HEADLESS
constexpr int FB_UPDATE_MS = 33;

struct FramebufferLayout
{
    uint32_t base_word;
    int width;
    int height;
    bool indexed8;
};

constexpr std::array<Rgb, 16> FB_PALETTE = {{
    {0x02, 0x04, 0x0a}, {0x06, 0x11, 0x2b}, {0x0a, 0x1f, 0x4d}, {0x0d, 0x32, 0x74},
    {0x10, 0x49, 0x9c}, {0x14, 0x64, 0xc4}, {0x1a, 0x82, 0xe6}, {0x25, 0xa4, 0xff},
    {0x45, 0xbd, 0xff}, {0x6d, 0xd3, 0xff}, {0x98, 0xe5, 0xff}, {0xbd, 0xf1, 0xff},
    {0xd8, 0xf8, 0xff}, {0xea, 0xfc, 0xff}, {0xf6, 0xfe, 0xff}, {0xff, 0xff, 0xff},
}};
#endif

int16_t sign_extend_8(uint8_t v)
{
    return (v & 0x80) ? static_cast<int16_t>(static_cast<int>(v) - 256) : static_cast<int16_t>(v);
}

int32_t sign_extend_16(uint16_t v)
{
    return (v & 0x8000) ? static_cast<int32_t>(v) - 0x10000 : static_cast<int32_t>(v);
}

int32_t sign_extend_7(uint8_t v)
{
    return (v & 0x40) ? static_cast<int32_t>(v) - 128 : static_cast<int32_t>(v);
}

uint64_t parse_u64(const std::string &s)
{
    char *end = nullptr;
    uint64_t v = std::strtoull(s.c_str(), &end, 0);
    if (end == s.c_str() || *end != '\0')
        throw std::runtime_error("invalid integer: " + s);
    return v;
}

double parse_double(const std::string &s)
{
    char *end = nullptr;
    double v = std::strtod(s.c_str(), &end);
    if (end == s.c_str() || *end != '\0' || !std::isfinite(v))
        throw std::runtime_error("invalid number: " + s);
    return v;
}

std::vector<uint8_t> read_file(const std::string &path)
{
    std::ifstream f(path, std::ios::binary);
    if (!f)
        throw std::runtime_error("cannot open " + path);
    return std::vector<uint8_t>(std::istreambuf_iterator<char>(f), {});
}

struct Opts
{
    std::string image;
    bool min = false;
    bool rc32 = false;
    bool rc32_sys = false;
    bool board_rc32 = false;
    bool full = false;
    bool mdu = false;
    bool mullhu = false;
    bool adds = false;
    bool vsh = false;
    bool iflush = false;
    bool nano = false;
    bool fast = false;
    bool fast_soft = false;
    int width = 16;
    uint64_t max_insns = 2000000;
    std::string profile_json;
    std::vector<std::string> cached_models;
    std::string cached_trace;
    uint64_t cached_trace_limit = 0;
    unsigned cached_btb = 32;
    uint32_t stack_top = 0;
    double mhz = 0.0;
    bool trace = false;
    bool state = false;
    bool require_result = false;
    bool dump_written = false;
    bool uart = false;
    bool have_dump = false;
    uint32_t dump_base = 0;
    uint32_t dump_len = 0;
    bool fb_window = false;
    bool fb_icepi = false;
    int fb_scale = 2;
    std::string fb_dump_png;

    bool uart_enabled() const
    {
        return uart;
    }

    bool has_sys() const
    {
        return fast || (!nano && !min);
    }

    bool has_shifts() const
    {
        return fast || nano || full;
    }

    bool has_long_jall() const
    {
        return fast || (!nano && !min);
    }

    bool has_full() const
    {
        return fast || (full && !nano);
    }

    bool has_mdu() const
    {
        return full && mdu && !nano;
    }

    bool has_mullhu() const
    {
        return full && (mdu || mullhu) && !nano;
    }

    bool has_vsh() const
    {
        return vsh && has_full();
    }

    bool has_adds() const
    {
        return adds && !nano;
    }

    bool has_iflush() const
    {
        return iflush && (has_sys() || rc32_sys);
    }
};

#ifndef RISCC_HEADLESS
FramebufferLayout framebuffer_layout(const Opts &opts)
{
    if (opts.board_rc32)
        return {0x08000000u, 640, 360, true};
    if (opts.fb_icepi)
        return {0x4000u, 320, 180, false};
    if (opts.fast)
        return {0x4000u, 320, 180, false};
    return {0x4000u, 160, 120, false};
}
#endif

bool host_stdin_ready()
{
    // iostream may already have buffered bytes from a pipe, in which case the
    // kernel descriptor need not be readable any more.
    if (std::cin.rdbuf()->in_avail() > 0)
        return true;

#if defined(__unix__) || defined(__APPLE__)
    fd_set read_fds;
    FD_ZERO(&read_fds);
    FD_SET(fileno(stdin), &read_fds);
    timeval timeout{};
    return select(fileno(stdin) + 1, &read_fds, nullptr, nullptr, &timeout) > 0;
#else
    return false;
#endif
}

struct Profile
{
    const uint32_t stack_top;
    std::map<uint32_t, uint64_t> pc_counts;
    uint64_t interrupts = 0;
    uint64_t irq_depth = 0;
    uint32_t peak_stack_bytes = 0;
    bool stack_initialized = false;

    explicit Profile(uint32_t top) : stack_top(top) {}

    void enter_irq()
    {
        ++interrupts;
        ++irq_depth;
    }

    void leave_irq()
    {
        if (irq_depth)
            --irq_depth;
    }

    void retire(uint32_t byte_pc, uint32_t sp)
    {
        ++pc_counts[byte_pc];
        if (irq_depth)
            return;
        // Require ABI startup to establish SP; reset and arbitrary register
        // values before that are not stack allocations.
        if (sp == stack_top)
            stack_initialized = true;
        else if (stack_initialized && sp < stack_top)
            peak_stack_bytes = std::max(peak_stack_bytes, stack_top - sp);
    }

    void write(const std::string &path, uint64_t insns, uint64_t cycles) const
    {
        std::ofstream out(path);
        if (!out)
            throw std::runtime_error("cannot open profile: " + path);
        out << "{\n  \"insns\": " << insns
            << ",\n  \"cycles\": " << cycles
            << ",\n  \"interrupts\": " << interrupts
            << ",\n  \"peak_stack_bytes\": " << (stack_initialized ? std::to_string(peak_stack_bytes) : "null")
            << ",\n  \"pc_counts\": {";
        const char *separator = "\n";
        for (const auto &[pc, count] : pc_counts)
        {
            out << separator << "    \"" << pc << "\": " << count;
            separator = ",\n";
        }
        out << "\n  }\n}\n";
        out.close();
        if (!out)
            throw std::runtime_error("cannot write profile: " + path);
    }
};

struct Sim
{
    Profile *profile = nullptr;
    Opts opts;
    CycleTable cycle;
    std::array<uint16_t, 32768> mem{};
    std::array<uint8_t, 32768> mem_written{};
    std::array<uint16_t, 8> r{};
    std::array<uint16_t, 8> s{};
    uint16_t pc = RESET_PC;
    bool ie = false;
    bool irq_line = false;
    uint8_t irq_enable = 0;
    uint16_t timer_count = 0;
    bool timer_pending = false;
    uint16_t ticks = 0;
    uint64_t timer_cycles_per_tick = 1;
    uint64_t timer_cycle_remainder = 0;
    bool done = false;
    uint64_t pending_cycle_adjust = 0;
    bool uart_rx_ready = false;
    bool uart_rx_overflow = false;
    bool uart_tx_ready = true;
    uint8_t uart_rx_data = 0;
    uint8_t uart_irq_en = 0;
    bool uart_stdin_eof = false;
    bool halted = false;
    uint64_t insns = 0;
    uint64_t cycles = 3; // Match the RTL testbench's reset/startup count.
    uint64_t trace_steps = 0;

    Sim(const std::vector<uint8_t> &image, const Opts &opts)
        : opts(opts), cycle(opts.fast ? cycle_table_for_fast(!opts.fast_soft) :
            cycle_table_for_rc16_width(opts.width))
    {
        // Some direct-store schedules trade one extra serial pass for less
        // logic. RC16 Sys similarly stages STB for one extra cycle.
        if (!opts.fast && !opts.nano)
        {
            if ((!opts.min && !opts.full && opts.width == 1) ||
                (opts.full && (opts.width == 4 || opts.width == 8)))
                cycle.direct_store += static_cast<uint64_t>(16 / opts.width);
            else if (!opts.min && !opts.full && opts.width == 16)
                cycle.direct_store = 6;
        }
        double timer_mhz = opts.mhz > 0.0 ? opts.mhz : DEFAULT_TIMER_MHZ;
        const double tick_hz = opts.board_rc32 ? 60.0 :
            static_cast<double>(TIMER_TICK_HZ);
        timer_cycles_per_tick = static_cast<uint64_t>(
            std::llround(timer_mhz * 1000000.0 / tick_hz));
        if (timer_cycles_per_tick == 0)
            timer_cycles_per_tick = 1;
        size_t limit = std::min<size_t>(image.size(), 65536);
        for (size_t i = 0; i < limit; i += 2)
        {
            uint16_t hi = (i + 1 < limit) ? image[i + 1] : 0;
            mem[i >> 1] = static_cast<uint16_t>(image[i] | (hi << 8));
        }
    }

    void service_uart()
    {
        if (!opts.uart_enabled() || uart_rx_ready || uart_stdin_eof)
            return;
        if (!host_stdin_ready())
            return;
        int value = std::cin.get();
        if (value == EOF)
        {
            uart_stdin_eof = true;
            return;
        }
        uart_rx_data = static_cast<uint8_t>(value);
        uart_rx_ready = true;
    }

    bool uart_irq() const
    {
        if (!opts.uart_enabled())
            return false;
        return ((uart_irq_en & 1) && uart_rx_ready) ||
               ((uart_irq_en & 2) && uart_tx_ready);
    }

    uint16_t peripheral_pending() const
    {
        return static_cast<uint16_t>((uart_irq() ? 1 : 0) |
                (timer_pending ? 2 : 0));
    }

    bool peripheral_irq() const
    {
        return (peripheral_pending() & irq_enable) != 0;
    }

    void advance_timer_ticks(uint64_t elapsed)
    {
        ticks = static_cast<uint16_t>(ticks + elapsed);
        if (timer_count == 0)
            return;
        if (elapsed >= timer_count)
        {
            timer_count = 0;
            timer_pending = true;
        }
        else
        {
            timer_count = static_cast<uint16_t>(timer_count - elapsed);
        }
    }

    void advance_cycles(uint64_t elapsed)
    {
        cycles += elapsed;

        uint64_t elapsed_ticks = elapsed / timer_cycles_per_tick;
        timer_cycle_remainder += elapsed % timer_cycles_per_tick;
        if (timer_cycle_remainder >= timer_cycles_per_tick)
        {
            ++elapsed_ticks;
            timer_cycle_remainder -= timer_cycles_per_tick;
        }
        if (elapsed_ticks)
            advance_timer_ticks(elapsed_ticks);
    }

    uint16_t load_word(uint16_t baddr)
    {
        uint16_t waddr = (baddr >> 1) & 0x7fff;
        if (waddr == TEST_IRQ_W)
        {
            const uint16_t cause = irq_line ? 1u : 0u;
            irq_line = false;
            return cause;
        }
        if (waddr == TIMER_W)
            return ticks;
        if (waddr == IRQ_STATE_W)
            return peripheral_pending();
        if (opts.uart_enabled())
        {
            if (waddr == UART_DATA_W)
            {
                uint16_t val = uart_rx_data;
                uart_rx_ready = false;
                uart_rx_overflow = false;
                return val;
            }
            if (waddr == UART_STATE_W)
            {
                return static_cast<uint16_t>((uart_rx_overflow ? 4 : 0) |
                        (uart_rx_ready ? 2 : 0) |
                        (uart_tx_ready ? 1 : 0));
            }
        }
        return mem[waddr];
    }

    void store_word(uint16_t baddr, uint16_t val, int mask = 3)
    {
        uint16_t w = (baddr >> 1) & 0x7fff;
        if (w == TIMER_W)
        {
            timer_count = val;
            timer_pending = false;
            return;
        }
        if (w == IRQ_STATE_W)
        {
            irq_enable = static_cast<uint8_t>(val & 3);
            return;
        }
        if (opts.uart_enabled() && (w == UART_DATA_W || w == UART_STATE_W))
        {
            mem_written[w] = 1;
            if (w == UART_DATA_W && (mask & 1))
            {
                uint8_t byte = static_cast<uint8_t>(val);
                std::putchar(byte);
                std::fflush(stdout);
                uart_tx_ready = true;
            }
            else if (w == UART_STATE_W && (mask & 1))
            {
                uart_irq_en = static_cast<uint8_t>(val & 3);
            }
            return;
        }
        uint16_t old = mem[w];
        if (mask & 1)
            old = static_cast<uint16_t>((old & 0xff00) | (val & 0x00ff));
        if (mask & 2)
            old = static_cast<uint16_t>((old & 0x00ff) | (val & 0xff00));
        mem[w] = old;
        mem_written[w] = 1;
        if (w == TEST_IRQ_W)
            irq_line = true;
        if (w == RESULT_W)
        {
            done = true;
            pending_cycle_adjust = cycle.result_store_adjust;
        }
    }

    uint16_t load_byte(uint16_t baddr, bool is_signed) const
    {
        uint16_t waddr = (baddr >> 1) & 0x7fff;
        uint16_t w = mem[waddr];
        uint16_t b = (baddr & 1) ? ((w >> 8) & 0xff) : (w & 0xff);
        if (is_signed && (b & 0x80))
            b |= 0xff00;
        return b;
    }

    void store_byte(uint16_t baddr, uint16_t val)
    {
        if (baddr & 1)
            store_word(baddr, static_cast<uint16_t>((val & 0xff) << 8), 2);
        else
            store_word(baddr, static_cast<uint16_t>(val & 0xff), 1);
    }

    void emit_trace(uint16_t, uint16_t ir)
    {
        if (!opts.trace)
            return;
        std::fprintf(stderr, "TRACE step=%llu pc=%04X ir=%04X ie=%u r=",
                static_cast<unsigned long long>(trace_steps),
                pc & 0x7fff, ir & 0xffff, ie ? 1 : 0);
        for (int i = 0; i < 8; i++)
        {
            if (i)
                std::fputc(',', stderr);
            std::fprintf(stderr, "%04X", r[i]);
        }
        std::fprintf(stderr, " s=");
        for (int i = 0; i < 8; i++)
        {
            if (i)
                std::fputc(',', stderr);
            std::fprintf(stderr, "%04X", s[i]);
        }
        std::fputc('\n', stderr);
        trace_steps++;
    }

    void step()
    {
        service_uart();
        uint16_t pc_before = pc;
        uint16_t ir = mem[pc & 0x7fff];
        if (opts.has_sys() && ie && (irq_line || peripheral_irq()))
        {
            if (profile)
                profile->enter_irq();
            s[0] = static_cast<uint16_t>(pc << 1);
            ie = false;
            pc = 2;
            advance_cycles(cycle.irq_entry);
            emit_trace(pc_before, ir);
            return;
        }

        insns++;
        uint64_t instr_cycles = 0;
        uint16_t pc_next = (pc + 1) & 0x7fff;
        uint16_t opcode = ir >> 14;
        uint16_t rd = (ir >> 11) & 7;
        uint16_t ra = (ir >> 8) & 7;
        uint16_t func = (ir >> 3) & 0x1f;
        uint16_t rb = ir & 7;
        uint8_t imm8 = static_cast<uint8_t>(ir);
        if ((ir & 0xc7ff) == 0x0034)
        {
            if (!opts.has_long_jall())
                throw std::runtime_error("long instruction outside a profile with JALL");
            uint16_t extension = mem[pc_next & 0x7fff];
            pc_next = static_cast<uint16_t>((pc_next + 1) & 0x7fff);
            if (rd != 0)
                s[rd] = static_cast<uint16_t>((pc + 2) << 1);
            pc_next = static_cast<uint16_t>((extension >> 1) & 0x7fff);
            instr_cycles = cycle.jump16;
        }
        else if (opcode == 1)
        {
            uint16_t addr = static_cast<uint16_t>(
                r[ra] + sign_extend_8(static_cast<uint8_t>(imm8 & 0xfe)));
            if (ir & 1)
            {
                store_word(addr, r[rd]);
                instr_cycles = cycle.stw_imm;
            }
            else
            {
                r[rd] = load_word(addr);
                instr_cycles = cycle.ldw_imm;
            }
        }
        else if (opcode == 2)
        {
            if (ra == 0)
            {
                r[rd] = imm8;
                instr_cycles = cycle.direct;
            }
            else if (ra == 1)
            {
                r[rd] = static_cast<uint16_t>(imm8 << 8);
                instr_cycles = cycle.direct;
            }
            else if (ra == 2)
            {
                r[rd] = static_cast<uint16_t>(r[rd] + sign_extend_8(imm8));
                instr_cycles = cycle.direct;
            }
            else if (ra == 3)
            {
                if (opts.nano)
                    throw std::runtime_error("CMPI in nano");
                r[0] = static_cast<uint16_t>(r[rd] - sign_extend_8(imm8));
                instr_cycles = cycle.direct;
            }
            else if (ra == 4)
            {
                r[rd] = static_cast<uint16_t>(r[rd] & imm8);
                instr_cycles = cycle.direct;
            }
            else if (ra == 5)
            {
                r[rd] = static_cast<uint16_t>(r[rd] | imm8);
                instr_cycles = cycle.direct;
            }
            else if (ra == 6)
            {
                r[rd] = static_cast<uint16_t>(r[rd] ^ imm8);
                instr_cycles = cycle.direct;
            }
            else
            {
                uint8_t rel8 = static_cast<uint8_t>((imm8 >> 1) |
                                                     ((imm8 & 1) << 7));
                int16_t rel = sign_extend_8(rel8);
                bool taken = false;
                if (rd < 4)
                {
                    bool take = false;
                    if (rd == 0)
                        take = r[0] == 0;
                    else if (rd == 1)
                        take = r[0] != 0;
                    else if (rd == 2)
                        take = r[0] & 0x8000;
                    else
                        take = !(r[0] & 0x8000);
                    if (take)
                    {
                        pc_next = static_cast<uint16_t>((pc_next + rel) & 0x7fff);
                        taken = true;
                    }
                }
                else if (rd == 4)
                {
                    pc_next = static_cast<uint16_t>((pc_next + rel) & 0x7fff);
                    taken = true;
                    // HALT is the canonical JMP8 -1 encoding.  Hardware
                    // parks at that address; the ISS can terminate instead.
                    if (rel == -1)
                        halted = true;
                }
                else if (rd == 7) // JALZ: unsigned absolute word index
                {
                    (opts.nano ? r[7] : s[7]) = static_cast<uint16_t>(pc_next << 1);
                    pc_next = rel8;
                    taken = true;
                }
                else
                {
                    throw std::runtime_error("reserved branch condition");
                }
                instr_cycles = (opts.fast && taken) ?
                    3 : cycle.direct;
            }
        }
        else
        {
            if (func < 0x08)
            {
                uint16_t a = r[ra];
                uint16_t b = r[rb];
                uint16_t res = 0;
                if (func == 0)
                {
                    res = static_cast<uint16_t>(a + b);
                }
                else if (func == 1)
                {
                    res = static_cast<uint16_t>(a - b);
                }
                else if (func == 2)
                {
                    if (opts.nano)
                    {
                        res = a < b ? 1 : 0;
                    }
                    else
                    {
                        res = sign_extend_16(a) < sign_extend_16(b) ? 1 : 0;
                    }
                }
                else if (func == 3)
                {
                    res = a < b ? 1 : 0;
                }
                else if (func == 4)
                {
                    res = a & b;
                }
                else if (func == 5)
                {
                    res = a | b;
                }
                else if (func == 6)
                {
                    res = a ^ b;
                }
                else if (func == 0x07)
                {
                    if (!opts.has_full())
                        throw std::runtime_error("MUL without the full profile");
                    res = static_cast<uint16_t>(static_cast<uint32_t>(a) * b);
                }
                r[rd] = res;
                instr_cycles = (func == 0x07) ? cycle.mul :
                        (func == 2 || func == 3) ? cycle.slt :
                        cycle.reg_alu;
            }
            else if (func == 0x08)
            {
                uint16_t addr = static_cast<uint16_t>(r[ra] + r[rb]);
                r[rd] = load_word(addr);
                instr_cycles = cycle.index_load;
            }
            else if (func == 0x0a)
            {
                if (rb > 1 || (opts.nano && rb != 0))
                    throw std::runtime_error("direct load sub-op reserved");
                r[rd] = load_byte(r[ra], rb == 1);
                instr_cycles = cycle.direct_load;
            }
            else if (func == 0x0c || func == 0x0d)
            {
                int n = opts.nano ? 1 : (opts.has_shifts() ? static_cast<int>(rb + 1) : 1);
                uint16_t v = r[ra];
                for (int i = 0; i < n; i++)
                {
                    uint16_t fill = (func == 0x0d && (v & 0x8000)) ? 0x8000 : 0;
                    v = static_cast<uint16_t>((v >> 1) | fill);
                }
                r[rd] = v;
                instr_cycles = (opts.has_shifts() && !opts.nano && n != 1) ?
                    cycle.variable_shift(n) : cycle.count1_shift;
            }
            else if (func == 0x0f)
            {
                if (opts.nano || !opts.has_shifts())
                    throw std::runtime_error("SLLI is only in the full profile");
                r[rd] = static_cast<uint16_t>(r[ra] << (rb + 1));
                instr_cycles = cycle.variable_shift(static_cast<int>(rb + 1));
            }
            else if (func == 0x10 || func == 0x14)
            {
                if (func == 0x14)
                {
                    if (!opts.has_mullhu())
                        throw std::runtime_error("MULLHU instruction without the mullhu extension");
                    if (rd == ra)
                        throw std::runtime_error("MULLHU requires distinct low/high registers");
                    uint32_t product = static_cast<uint32_t>(r[ra]) * r[rb];
                    r[rd] = static_cast<uint16_t>(product);
                    r[ra] = static_cast<uint16_t>(product >> 16);
                    instr_cycles = cycle.mul + 1;
                }
                else
                {
                    if (!opts.has_mdu())
                        throw std::runtime_error("DIVREMU instruction without the mdu extension");
                    if (rd == ra || rd == rb || ra == rb)
                        throw std::runtime_error("DIVREMU requires distinct registers");
                    uint16_t remainder = r[rd];
                    uint16_t quotient = r[ra];
                    uint16_t divisor = r[rb];
                    if (divisor == 0 || remainder >= divisor)
                        throw std::runtime_error("DIVREMU operand precondition failed");
                    uint32_t dividend = (static_cast<uint32_t>(remainder) << 16) | quotient;
                    r[ra] = static_cast<uint16_t>(dividend / divisor);
                    r[rd] = static_cast<uint16_t>(dividend % divisor);
                    // Decode/operand capture plus sixteen five-clock digits and
                    // the final quotient shift: 82 post-decode clocks.
                    instr_cycles = 85;
                }
            }
            else if (func == 0x18)
            {
                if (!opts.has_adds())
                    throw std::runtime_error("ADDS instruction without the adds extension");
                // ADDS encodes S[a] in aaa (ra here) and R[b] in bbb (rb).
                // Capture both values before writing rd, including aliases.
                const uint16_t s_value = s[ra];
                r[rd] = static_cast<uint16_t>(r[rb] + s_value);
                instr_cycles = cycle.reg_alu;
            }
            else if (func == 0x11 && (rb == 2 || rb == 3 || rb == 7))
            {
                if (!opts.has_vsh())
                    throw std::runtime_error("VSH instruction without the vsh extension");
                const unsigned amount = r[ra] & 15u;
                const uint16_t value = r[rd];
                if (rb == 2)
                    r[rd] = static_cast<uint16_t>(value << amount);
                else if (rb == 3)
                    r[rd] = static_cast<uint16_t>(value >> amount);
                else
                    r[rd] = static_cast<uint16_t>(static_cast<int16_t>(value) >> amount);
                instr_cycles = amount ? cycle.variable_shift(static_cast<int>(amount)) :
                    cycle.count1_shift;
            }
            else if (func == 0x11)
            {
                if (rb > 1)
                    throw std::runtime_error("compact funnel selector reserved");
                if (opts.nano)
                    throw std::runtime_error("funnel shift in nano");
                uint16_t shifted = r[rd];
                uint16_t endpoint = r[ra];
                if (rb == 0)
                {
                    r[rd] = static_cast<uint16_t>((shifted << 1) | (endpoint >> 15));
                    instr_cycles = cycle.funnel_left;
                }
                else
                {
                    r[rd] = static_cast<uint16_t>((shifted >> 1) | ((endpoint & 1) << 15));
                    instr_cycles = cycle.funnel_right;
                }
            }
            else if (func == 0x0b)
            {
                if (rb != 0)
                    throw std::runtime_error("STB sub-op reserved");
                store_byte(r[ra], r[rd]);
                instr_cycles = cycle.direct_store;
            }
            else if (func == 0x1f)
            {
                if (opts.nano)
                {
                    if (rb != 1)
                        throw std::runtime_error("non-JALR sys op in nano");
                    uint16_t target = static_cast<uint16_t>((r[ra] >> 1) & 0x7fff);
                    if (rd != 0)
                        r[rd] = static_cast<uint16_t>(pc_next << 1);
                    pc_next = target;
                    pc = pc_next;
                    advance_cycles(cycle.reg_jump);
                    if (profile)
                        profile->retire(pc_before << 1, r[6]);
                    emit_trace(pc_before, ir);
                    return;
                }
                if (rb == 0)
                {
                    if (rd == 0)
                    {// RET Sa
                        pc_next = static_cast<uint16_t>((s[ra] >> 1) & 0x7fff);
                        instr_cycles = cycle.ret;
                    }
                    else if (rd == 5 && opts.has_sys())
                    {// RETI Sa
                        if (profile)
                            profile->leave_irq();
                        ie = true;
                        pc_next = static_cast<uint16_t>((s[ra] >> 1) & 0x7fff);
                        instr_cycles = cycle.ret;
                    }
                    else if (rd == 3 && opts.has_iflush())
                    {// IFLUSH: cache maintenance is outside the ISS model.
                        if (ra != 0)
                            throw std::runtime_error("IFLUSH ra field reserved");
                        instr_cycles = cycle.direct;
                    }
                    else if ((rd == 2 || rd == 7) && opts.has_sys())
                    {// CLI / STI
                        if (ra != 0)
                            throw std::runtime_error("CLI/STI ra field reserved");
                        ie = rd == 7;
                        instr_cycles = cycle.direct;
                    }
                    else
                    {
                        throw std::runtime_error("control selector reserved");
                    }
                }
                else if (rb == 1)
                {
                    uint16_t target = static_cast<uint16_t>((r[ra] >> 1) & 0x7fff);
                    if (rd != 0)
                        s[rd] = static_cast<uint16_t>(pc_next << 1);
                    pc_next = target;
                    instr_cycles = cycle.reg_jump;
                }
                else if (rb == 2)
                {
                    r[rd] = s[ra];
                    instr_cycles = cycle.direct;
                }
                else if (rb == 3)
                {
                    s[rd] = r[ra];
                    instr_cycles = cycle.direct;
                }
                else
                {
                    throw std::runtime_error("system sub-op reserved");
                }
            }
            else
            {
                throw std::runtime_error("register-format reserved");
            }
        }

        if (pending_cycle_adjust)
        {
            instr_cycles -= std::min(instr_cycles, pending_cycle_adjust);
            pending_cycle_adjust = 0;
        }
        advance_cycles(instr_cycles);
        pc = pc_next;
        if (profile)
            profile->retire(pc_before << 1, r[opts.nano ? 6 : 7]);
        emit_trace(pc_before, ir);
    }
};

// RC32 has a 32-bit architectural address space and 32-bit scalar
// registers. Keep it separate from the cycle-tuned RC16 simulator above: the
// sparse halfword map makes its full address space usable without allocating
// four GiB of host memory.
struct RC32Sim
{
    Profile *profile = nullptr;
    Opts opts;
    std::map<uint32_t, uint16_t> mem;
    std::map<uint32_t, bool> mem_written;
    std::array<uint32_t, 8> r{};
    std::array<uint32_t, 8> s{};
    std::array<Rgb, 256> palette{};
    uint32_t pc = 0;
    bool ie = false;
    bool irq_line = false;
    bool done = false;
    bool halted = false;
    uint64_t insns = 0;
    uint64_t cycles = 3;
    uint64_t trace_steps = 0;

    uint16_t result = 0;
    Sim peripherals;
    uint64_t peripheral_cycles = 3;
    std::vector<cached::Model> models;
    bool timing_marker = false;

    RC32Sim(const std::vector<uint8_t> &image, const Opts &opts)
        : opts(opts), peripherals({}, opts)
    {
        for (const auto &name : opts.cached_models)
            models.emplace_back(name, opts.cached_btb, opts.cached_trace, opts.cached_trace_limit);
        if (opts.board_rc32 && image.size() > 16384)
            throw std::runtime_error("RC32 board image exceeds 16 KiB SRAM");
        for (size_t i = 0; i < image.size(); i += 2)
        {
            uint16_t hi = (i + 1 < image.size()) ? image[i + 1] : 0;
            mem[static_cast<uint32_t>(i >> 1)] =
                static_cast<uint16_t>(image[i] | (hi << 8));
        }
    }

    bool board_memory(uint32_t baddr) const
    {
        const uint32_t sdram_end = opts.fb_icepi ? 0x12000000u : 0x14000000u;
        return baddr < 16384 || (baddr >= 0x10000000u && baddr < sdram_end);
    }

    bool mmio_word(uint32_t baddr) const
    {
        return (baddr >= RC32_UART_DATA && baddr <= RC32_LED) ||
               (opts.board_rc32 ? board_palette_word(baddr) : baddr >= RC32_TEST_IRQ);
    }

    bool board_palette_word(uint32_t baddr) const
    {
        return baddr >= BOARD_PALETTE_BASE && baddr < BOARD_PALETTE_END &&
               (baddr & 3u) == 0u;
    }

    uint32_t load_mmio_word(uint32_t baddr)
    {
        if (board_palette_word(baddr))
            return 0;

        switch (baddr)
        {
        case RC32_UART_DATA:
            {
                const uint32_t value = peripherals.uart_rx_data;
                peripherals.uart_rx_ready = false;
                peripherals.uart_rx_overflow = false;
                return value;
            }
        case RC32_UART_STATE:
            return static_cast<uint32_t>(
                (peripherals.uart_rx_overflow ? 4 : 0) |
                (peripherals.uart_rx_ready ? 2 : 0) |
                (peripherals.uart_tx_ready ? 1 : 0));
        case RC32_TIMER:
            return peripherals.ticks;
        case RC32_IRQ_STATE:
            return peripherals.peripheral_pending();
        case RC32_TEST_IRQ:
        {
            const uint32_t cause = irq_line ? 1 : 0;
            irq_line = false;
            return cause;
        }
        case RC32_TEST_RESULT:
            return result;
        case RC32_LED:
            return 0;
        default:
            return 0;
        }
    }

    void store_mmio_word(uint32_t baddr, uint32_t value)
    {
        if (baddr == 0xfffffff8u) timing_marker = true; // benchmark marker store
        if (board_palette_word(baddr))
        {
            const uint32_t index = (baddr - BOARD_PALETTE_BASE) >> 2;
            palette[index] = Rgb{
                static_cast<uint8_t>((value >> 16) & 0xffu),
                static_cast<uint8_t>((value >> 8) & 0xffu),
                static_cast<uint8_t>(value & 0xffu)};
            return;
        }

        switch (baddr)
        {
        case RC32_UART_DATA:
            if (opts.uart_enabled())
            {
                std::putchar(static_cast<unsigned char>(value));
                std::fflush(stdout);
                peripherals.uart_tx_ready = true;
            }
            return;
        case RC32_UART_STATE:
            if (opts.uart_enabled())
                peripherals.uart_irq_en = static_cast<uint8_t>(value & 3);
            return;
        case RC32_TIMER:
            peripherals.timer_count = static_cast<uint16_t>(value);
            peripherals.timer_pending = false;
            return;
        case RC32_IRQ_STATE:
            peripherals.irq_enable = static_cast<uint8_t>(value & 3);
            return;
        case RC32_TEST_IRQ:
            irq_line = true;
            break;
        case RC32_TEST_RESULT:
            result = static_cast<uint16_t>(value);
            done = true;
            break;
        case RC32_LED:
            return;
        default:
            return;
        }
        // Record test-port writes in the same halfword format as RAM dumps.
        mem[baddr >> 1] = static_cast<uint16_t>(value);
        mem_written[baddr >> 1] = true;
    }

    uint16_t load_half(uint32_t baddr)
    {
        if (baddr & 1)
            throw std::runtime_error("unaligned RC32 halfword load");
        const uint32_t word_addr = baddr & ~uint32_t(3);
        if (mmio_word(word_addr))
            return baddr == word_addr ? static_cast<uint16_t>(load_mmio_word(word_addr)) : 0;
        if (opts.board_rc32 && !board_memory(baddr))
            return 0;
        auto it = mem.find(baddr >> 1);
        return it == mem.end() ? 0 : it->second;
    }

    void store_half(uint32_t baddr, uint16_t value)
    {
        if (baddr & 1)
            throw std::runtime_error("unaligned RC32 halfword store");
        const uint32_t word_addr = baddr & ~uint32_t(3);
        if (mmio_word(word_addr))
        {
            if (baddr == word_addr && !board_palette_word(word_addr))
                store_mmio_word(word_addr, value);
            return;
        }
        if (opts.board_rc32 && !board_memory(baddr))
            return;
        mem[baddr >> 1] = value;
        mem_written[baddr >> 1] = true;
    }

    uint32_t load_word(uint32_t baddr)
    {
        if (baddr == 0xffffffd0u) timing_marker = true; // cycle snapshot read
        if (baddr & 3)
            throw std::runtime_error("unaligned RC32 word load");
        if (mmio_word(baddr))
            return load_mmio_word(baddr);
        return static_cast<uint32_t>(load_half(baddr)) |
               (static_cast<uint32_t>(load_half(baddr + 2)) << 16);
    }

    void store_word(uint32_t baddr, uint32_t value)
    {
        if (baddr & 3)
            throw std::runtime_error("unaligned RC32 word store");
        if (mmio_word(baddr))
        {
            store_mmio_word(baddr, value);
            return;
        }
        store_half(baddr, static_cast<uint16_t>(value));
        store_half(baddr + 2, static_cast<uint16_t>(value >> 16));
    }

    uint32_t load_byte(uint32_t baddr, bool is_signed)
    {
        uint32_t value;
        const uint32_t word_addr = baddr & ~uint32_t(3);
        if (mmio_word(word_addr))
        {
            // Only the low UART byte consumes RX; other registers have no
            // read side effects and may expose bits in the second byte.
            value = word_addr == RC32_UART_DATA && baddr != word_addr ? 0 :
                (load_mmio_word(word_addr) >> ((baddr & 3) * 8)) & 0xff;
        }
        else
        {
            const uint16_t half = load_half(baddr & ~uint32_t(1));
            value = (baddr & 1) ? (half >> 8) : (half & 0xff);
        }
        if (is_signed && (value & 0x80))
            value |= 0xffffff00u;
        return value;
    }

    void store_byte(uint32_t baddr, uint32_t value)
    {
        const uint32_t half_addr = baddr & ~uint32_t(1);
        const uint32_t word_addr = baddr & ~uint32_t(3);
        if (mmio_word(word_addr))
        {
            if (board_palette_word(word_addr))
                return;
            if (baddr == word_addr)
                store_mmio_word(word_addr, value & 0xff);
            return;
        }
        const uint16_t old = load_half(half_addr);
        const uint16_t merged = (baddr & 1) ?
            static_cast<uint16_t>((old & 0x00ff) | ((value & 0xff) << 8)) :
            static_cast<uint16_t>((old & 0xff00) | (value & 0xff));
        store_half(half_addr, merged);
    }

    void emit_trace(uint32_t pc_before, uint16_t ir)
    {
        if (!opts.trace)
            return;
        std::fprintf(stderr, "TRACE step=%llu pc=%08X ir=%04X ie=%u r=",
            static_cast<unsigned long long>(trace_steps), pc_before, ir,
            ie ? 1 : 0);
        for (int i = 0; i < 8; ++i)
        {
            if (i)
                std::fputc(',', stderr);
            std::fprintf(stderr, "%08X", r[i]);
        }
        std::fprintf(stderr, " s=");
        for (int i = 0; i < 8; ++i)
        {
            if (i)
                std::fputc(',', stderr);
            std::fprintf(stderr, "%08X", s[i]);
        }
        std::fputc('\n', stderr);
        ++trace_steps;
    }

    void step()
    {
        peripherals.advance_cycles(cycles - peripheral_cycles);
        peripheral_cycles = cycles;
        peripherals.service_uart();
        const uint32_t pc_before = pc;
        const uint16_t ir = load_half(pc);
        if (opts.rc32_sys && ie && (irq_line || peripherals.peripheral_irq()))
        {
            if (!models.empty())
                throw std::runtime_error("Cached timing does not model interrupts");
            if (profile)
                profile->enter_irq();
            s[0] = pc;
            ie = false;
            pc = 4;
            ++cycles;
            emit_trace(pc_before, ir);
            return;
        }
        const uint32_t pc_next_default = pc + 2;
        uint32_t pc_next = pc_next_default;
        const unsigned opcode = ir >> 14;
        const unsigned rd = (ir >> 11) & 7;
        const unsigned ra = (ir >> 8) & 7;
        const unsigned func = (ir >> 3) & 0x1f;
        const unsigned rb = ir & 7;
        const uint8_t imm8 = static_cast<uint8_t>(ir);

        const unsigned shift = r[ra] & 31u;
        ++insns;
        ++cycles;
        if (opcode == 0)
        {
            if (!opts.rc32_sys || (ir & 0x003f) != 0x0034)
                throw std::runtime_error("long instruction outside RC32 Sys profile");
            const uint16_t extension = load_half(pc_next_default);
            if (rd != 0)
                s[rd] = pc + 4;
            pc_next = (static_cast<uint32_t>((ir >> 6) & 0x1f) << 16) |
                      extension;
            ++cycles;
        }
        else if (opcode == 1)
        {
            const uint8_t words = static_cast<uint8_t>(((ir >> 2) & 0x3f) |
                                                        ((ir & 2) << 5));
            const uint32_t addr = r[ra] + static_cast<uint32_t>(sign_extend_7(words) * 4);
            if (ir & 1)
                store_word(addr, r[rd]);
            else
                r[rd] = load_word(addr);
        }
        else if (opcode == 2)
        {
            if (ra == 0)
                r[rd] = imm8;
            else if (ra == 1)
            {
                const uint8_t rotated = static_cast<uint8_t>((imm8 >> 1) |
                                                               ((imm8 & 1) << 7));
                const int32_t rel = sign_extend_8(rotated);
                r[rd] = load_word(pc_next_default + static_cast<uint32_t>(rel * 2));
            }
            else if (ra == 2)
                r[rd] += static_cast<uint32_t>(sign_extend_8(imm8));
            else if (ra == 3)
                r[0] = r[rd] - static_cast<uint32_t>(sign_extend_8(imm8));
            else if (ra == 4)
                r[rd] &= imm8;
            else if (ra == 5)
                r[rd] |= imm8;
            else if (ra == 6)
                r[rd] ^= imm8;
            else
            {
                const uint8_t rotated = static_cast<uint8_t>((imm8 >> 1) |
                                                               ((imm8 & 1) << 7));
                const int32_t rel = sign_extend_8(rotated);
                bool taken = false;
                if (rd == 0)
                    taken = r[0] == 0;
                else if (rd == 1)
                    taken = r[0] != 0;
                else if (rd == 2)
                    taken = static_cast<int32_t>(r[0]) < 0;
                else if (rd == 3)
                    taken = static_cast<int32_t>(r[0]) >= 0;
                else if (rd == 4)
                    taken = true;
                else if (rd == 7) // JALZ
                {
                    s[7] = pc_next_default;
                    pc_next = static_cast<uint32_t>(rotated) << 1;
                }
                else
                    throw std::runtime_error("RC32 branch condition reserved");
                if (taken)
                    pc_next = pc_next_default + static_cast<uint32_t>(rel * 2);
                if (rd == 4 && rel == -1)
                    halted = true;
            }
        }
        else
        {
            if (func < 0x08)
            {
                const uint32_t a = r[ra];
                const uint32_t b = r[rb];
                switch (func)
                {
                case 0: r[rd] = a + b; break;
                case 1: r[rd] = a - b; break;
                case 2: r[rd] = static_cast<int32_t>(a) < static_cast<int32_t>(b); break;
                case 3: r[rd] = a < b; break;
                case 4: r[rd] = a & b; break;
                case 5: r[rd] = a | b; break;
                case 6: r[rd] = a ^ b; break;
                case 7:
                    if (!opts.full)
                        throw std::runtime_error("MUL outside RC32 Full profile");
                    r[rd] = a * b;
                    break;
                default: throw std::runtime_error("RC32 ALU function reserved");
                }
            }
            else if (func == 0x08)
            {
                r[rd] = load_word(r[ra] + r[rb]);
            }
            else if (func == 0x0a)
            {
                if (rb < 2)
                    r[rd] = load_byte(r[ra], rb == 1);
                else if (rb < 4)
                {
                    const uint16_t value = load_half(r[ra]);
                    r[rd] = (rb == 3 && (value & 0x8000)) ?
                        (0xffff0000u | value) : value;
                }
                else
                    throw std::runtime_error("RC32 direct-load selector reserved");
            }
            else if (func == 0x0b)
            {
                if (rb == 0)
                    store_byte(r[ra], r[rd]);
                else if (rb == 2)
                    store_half(r[ra], static_cast<uint16_t>(r[rd]));
                else
                    throw std::runtime_error("RC32 direct-store selector reserved");
            }
            else if (func == 0x0c || func == 0x0d)
            {
                if (!opts.full && rb != 0)
                    throw std::runtime_error("wide shift outside RC32 Full profile");
                const unsigned amount = opts.full ? rb + 1 : 1;
                r[rd] = func == 0x0c ? r[ra] >> amount :
                    static_cast<uint32_t>(static_cast<int32_t>(r[ra]) >> amount);
            }
            else if (func == 0x0f)
            {
                if (!opts.full)
                    throw std::runtime_error("SLLI outside RC32 Full profile");
                r[rd] = r[ra] << (rb + 1);
            }
            else if (func == 0x10 || func == 0x14)
            {
                if (func == 0x14)
                {
                    if (!opts.has_mullhu())
                        throw std::runtime_error("MULLHU instruction without the mullhu extension");
                    if (rd == ra)
                        throw std::runtime_error("MULLHU requires distinct low/high registers");
                    uint64_t product = static_cast<uint64_t>(r[ra]) * r[rb];
                    r[rd] = static_cast<uint32_t>(product);
                    r[ra] = static_cast<uint32_t>(product >> 32);
                }
                else
                {
                    if (!opts.mdu)
                        throw std::runtime_error("DIVREMU instruction without the mdu extension");
                    if (rd == ra || rd == rb || ra == rb)
                        throw std::runtime_error("DIVREMU requires distinct registers");
                    uint32_t remainder = r[rd];
                    uint32_t quotient = r[ra];
                    uint32_t divisor = r[rb];
                    if (divisor == 0 || remainder >= divisor)
                        throw std::runtime_error("DIVREMU operand precondition failed");
                    uint64_t dividend =
                        (static_cast<uint64_t>(remainder) << 32) | quotient;
                    r[ra] = static_cast<uint32_t>(dividend / divisor);
                    r[rd] = static_cast<uint32_t>(dividend % divisor);
                }
            }
            else if (func == 0x18)
            {
                if (!opts.has_adds())
                    throw std::runtime_error("ADDS instruction without the adds extension");
                const uint32_t s_value = s[ra];
                r[rd] = r[rb] + s_value;
            }
            else if (func == 0x11 && (rb == 2 || rb == 3 || rb == 7))
            {
                if (!opts.has_vsh())
                    throw std::runtime_error("VSH instruction without the vsh extension");
                const unsigned amount = shift;
                const uint32_t value = r[rd];
                if (rb == 2)
                    r[rd] = value << amount;
                else if (rb == 3)
                    r[rd] = value >> amount;
                else
                    r[rd] = static_cast<uint32_t>(static_cast<int32_t>(value) >> amount);
            }
            else if (func == 0x11)
            {
                if (rb == 0)
                    r[rd] = (r[rd] << 1) | (r[ra] >> 31);
                else if (rb == 1)
                    r[rd] = (r[rd] >> 1) | ((r[ra] & 1) << 31);
                else
                    throw std::runtime_error("RC32 funnel selector reserved");
            }
            else if (func == 0x1f)
            {
                if (rb == 0)
                {
                    if (rd == 0)
                        pc_next = s[ra];
                    else if (rd == 5 && opts.rc32_sys)
                    {
                        if (profile)
                            profile->leave_irq();
                        ie = true;
                        pc_next = s[ra];
                    }
                    else if (rd == 3 && opts.has_iflush())
                    {// IFLUSH: cache maintenance is outside the ISS model.
                        if (ra != 0)
                            throw std::runtime_error("RC32 IFLUSH ra field reserved");
                    }
                    else if ((rd == 2 || rd == 7) && opts.rc32_sys)
                    {
                        if (ra != 0)
                            throw std::runtime_error("RC32 CLI/STI ra field reserved");
                        ie = rd == 7;
                    }
                    else
                        throw std::runtime_error("RC32 system control selector reserved");
                }
                else if (rb == 1)
                {
                    if (rd != 0)
                        s[rd] = pc_next_default;
                    pc_next = r[ra];
                }
                else if (rb == 2)
                    r[rd] = s[ra];
                else if (rb == 3)
                    s[rd] = r[ra];
                else
                    throw std::runtime_error("RC32 system sub-op reserved");
            }
            else
            {
                throw std::runtime_error("RC32 register-format reserved");
            }
        }
        if (!models.empty())
        {
            cached::Instruction ins(pc_before, ir, pc_next, r[0], shift);
            for (auto &model : models)
                model.retire(ins, timing_marker);
            timing_marker = false;
        }
        pc = pc_next;
        if (profile)
            profile->retire(pc_before, r[7]);
        emit_trace(pc_before, ir);
    }
};

std::string run_rc32_sim(RC32Sim &sim, uint64_t max_insns)
{
    while ((max_insns == 0 || sim.insns < max_insns) && !sim.done && !sim.halted)
        sim.step();
    return sim.done ? "DONE" : sim.halted ? "HALT" : "TIMEOUT";
}

#ifndef RISCC_HEADLESS
uint16_t framebuffer_word(const Sim &sim, uint32_t address)
{
    return sim.mem[address];
}

uint16_t framebuffer_word(const RC32Sim &sim, uint32_t address)
{
    const auto it = sim.mem.find(address);
    return it == sim.mem.end() ? 0 : it->second;
}

uint8_t framebuffer_byte(const Sim &sim, uint32_t address)
{
    const uint16_t word = framebuffer_word(sim, address >> 1);
    return static_cast<uint8_t>((word >> ((address & 1u) * 8u)) & 0xffu);
}

uint8_t framebuffer_byte(const RC32Sim &sim, uint32_t address)
{
    const auto it = sim.mem.find(address >> 1);
    if (it == sim.mem.end())
        return 0;
    return static_cast<uint8_t>((it->second >> ((address & 1u) * 8u)) & 0xffu);
}

Rgb framebuffer_palette(const Sim &, uint8_t index)
{
    return FB_PALETTE[index & 0x0fu];
}

Rgb framebuffer_palette(const RC32Sim &sim, uint8_t index)
{
    return sim.palette[index];
}

template<typename Model>
void render_framebuffer_rgb(const Model &sim, const FramebufferLayout &layout,
        std::vector<uint8_t> &pixels)
{
    const int pixels_count = layout.width * layout.height;

    pixels.resize(pixels_count * 3);
    for (int pix = 0; pix < pixels_count; pix++)
    {
        uint8_t index;
        if (layout.indexed8)
        {
            index = framebuffer_byte(sim, layout.base_word * 2u +
                                     static_cast<uint32_t>(pix));
        }
        else
        {
            const uint16_t word = framebuffer_word(
                sim, layout.base_word + (pix >> 2));
            index = static_cast<uint8_t>((word >> ((pix & 3) * 4)) & 0xf);
        }
        const Rgb rgb = framebuffer_palette(sim, index);
        pixels[pix * 3 + 0] = rgb.r;
        pixels[pix * 3 + 1] = rgb.g;
        pixels[pix * 3 + 2] = rgb.b;
    }
}

template<typename Model>
void write_framebuffer_png(const Model &sim, const FramebufferLayout &layout,
        const std::string &path)
{
    std::vector<uint8_t> pixels;
    render_framebuffer_rgb(sim, layout, pixels);

    if (!stbi_write_png(path.c_str(), layout.width, layout.height, 3,
            pixels.data(), layout.width * 3))
        throw std::runtime_error("failed writing PNG " + path);
}

struct FramebufferWindow
{
    SDL_Window *window = nullptr;
    SDL_Renderer *renderer = nullptr;
    SDL_Texture *texture = nullptr;
    std::vector<uint8_t> pixels;
    bool is_closed = false;
    FramebufferLayout layout;

    FramebufferWindow(int initial_scale, const FramebufferLayout &fb_layout)
        : layout(fb_layout)
    {
        int scale = std::max(1, initial_scale);
        if (SDL_Init(SDL_INIT_VIDEO) != 0)
            throw std::runtime_error(std::string("SDL_Init failed: ") + SDL_GetError());
        SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "nearest");
        window = SDL_CreateWindow("RISC-C framebuffer",
                SDL_WINDOWPOS_UNDEFINED, SDL_WINDOWPOS_UNDEFINED,
                layout.width * scale, layout.height * scale,
                SDL_WINDOW_RESIZABLE);
        if (!window)
            throw std::runtime_error(std::string("SDL_CreateWindow failed: ") + SDL_GetError());
        renderer = SDL_CreateRenderer(window, -1, SDL_RENDERER_ACCELERATED);
        if (!renderer)
            renderer = SDL_CreateRenderer(window, -1, SDL_RENDERER_SOFTWARE);
        if (!renderer)
            throw std::runtime_error(std::string("SDL_CreateRenderer failed: ") + SDL_GetError());
        texture = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_RGB24,
                SDL_TEXTUREACCESS_STREAMING, layout.width, layout.height);
        if (!texture)
            throw std::runtime_error(std::string("SDL_CreateTexture failed: ") + SDL_GetError());
    }

    ~FramebufferWindow()
    {
        if (texture)
            SDL_DestroyTexture(texture);
        if (renderer)
            SDL_DestroyRenderer(renderer);
        if (window)
            SDL_DestroyWindow(window);
        SDL_Quit();
    }

    void handle_events()
    {
        SDL_Event ev;
        while (SDL_PollEvent(&ev))
        {
            if (ev.type == SDL_QUIT)
            {
                is_closed = true;
            }
            else if (ev.type == SDL_KEYDOWN)
            {
                if (ev.key.keysym.sym == SDLK_q || ev.key.keysym.sym == SDLK_ESCAPE)
                    is_closed = true;
            }
        }
    }

    template<typename Model>
    bool update(const Model &sim)
    {
        if (is_closed)
            return false;
        handle_events();
        if (is_closed)
            return false;

        render_framebuffer_rgb(sim, layout, pixels);
        SDL_UpdateTexture(texture, nullptr, pixels.data(), layout.width * 3);
        int win_w = 0;
        int win_h = 0;
        SDL_GetRendererOutputSize(renderer, &win_w, &win_h);
        int draw_scale = std::max(1, std::min(win_w / layout.width,
                                               win_h / layout.height));
        SDL_Rect dst =
        {
            std::max(0, (win_w - layout.width * draw_scale) / 2),
            std::max(0, (win_h - layout.height * draw_scale) / 2),
            layout.width * draw_scale,
            layout.height * draw_scale,
        };
        std::string title = "RISC-C framebuffer  insns=" + std::to_string(sim.insns) +
                " cycles=" + std::to_string(sim.cycles);
        SDL_SetWindowTitle(window, title.c_str());
        SDL_SetRenderDrawColor(renderer, 32, 32, 32, 255);
        SDL_RenderClear(renderer);
        SDL_RenderCopy(renderer, texture, nullptr, &dst);
        SDL_RenderPresent(renderer);
        return true;
    }
};
#endif

template<typename Model>
std::string run_sim(Model &sim, const Opts &opts, bool &window_closed)
{
    using Clock = std::chrono::steady_clock;
    window_closed = false;
    const uint64_t max_insns = opts.max_insns;
    const double mhz = opts.mhz;
#ifndef RISCC_HEADLESS
    const FramebufferLayout fb_layout = framebuffer_layout(opts);
    std::unique_ptr<FramebufferWindow> fb_window;
    if (opts.fb_window)
        fb_window = std::make_unique<FramebufferWindow>(opts.fb_scale, fb_layout);
    auto frame_period = std::chrono::milliseconds(FB_UPDATE_MS);
    auto next_frame = Clock::now();
#endif
    uint64_t throttle_step = mhz > 0.0 ? 50000 : 0;
    uint64_t next_throttle = sim.cycles + throttle_step;
    auto throttle_deadline = Clock::now();
    auto throttle_period = Clock::duration::zero();
    if (throttle_step)
    {
        throttle_period = std::chrono::duration_cast<Clock::duration>(
            std::chrono::duration<double>(static_cast<double>(throttle_step) / (mhz * 1000000.0)));
    }

    while ((max_insns == 0 || sim.insns < max_insns) && !sim.done && !sim.halted)
    {
        sim.step();
        if (throttle_step && sim.cycles >= next_throttle)
        {
            throttle_deadline += throttle_period;
            std::this_thread::sleep_until(throttle_deadline);
            next_throttle += throttle_step;
        }
#ifndef RISCC_HEADLESS
        if (fb_window)
        {
            const auto now = Clock::now();
            if (now < next_frame)
                continue;
            next_frame = now + frame_period;
            if (!fb_window->update(sim))
            {
                window_closed = true;
                break;
            }
        }
#endif
    }
#ifndef RISCC_HEADLESS
    if (fb_window && !window_closed)
        window_closed = !fb_window->update(sim);
    if (!opts.fb_dump_png.empty())
        write_framebuffer_png(sim, fb_layout, opts.fb_dump_png);
    if (window_closed && !sim.done && !sim.halted)
        return "STOPPED";
#endif
    return sim.done ? "DONE" : sim.halted ? "HALT" : "TIMEOUT";
}

void print_usage(const char *prog)
{
    std::cerr
        << "RISC-C simulator " << RISCC_VERSION << "\n"
        << "usage: " << prog << " image.bin [options]\n"
        << "  --min --full [--mullhu] [--mdu] [--adds] [--vsh] [--iflush]\n"
        << "  --rc32                     RC32 Min architectural model\n"
        << "  --rc32-sys                 RC32 Sys architectural model\n"
        << "  --rc32-full                RC32 Full architectural model\n"
        << "  --board-rc32               RC32 board SRAM, SDRAM, and high MMIO map\n"
        << "  --nano\n"
        << "  --fast [--fast-soft]      approximate Fast timing; DSP by default (full ISA)\n"
        << "  --width W --max-insns N --mhz N --trace --state --require-result\n"
        << "  --profile-json FILE       write retirement and stack statistics\n"
        << "  --arch TARGET             RC32 Full SRAM timing (repeatable, enables MULLHU/ADDS/VSH):\n"
        << "                            prefold, cached, successor, split:PREDICTOR\n"
        << "  --cached-model NAME       timing observer with explicit ISA flags: prefold, base, biaspc,\n"
        << "                            bimodal:N, last:N, agree:N, gshare:N:H, gselect:N:H\n"
        << "                            suffixes: +guard, +taken (split), +direct (no replay),\n"
        << "                            +early (stable flags), +ideal (all flags; bound only)\n"
        << "                            successor: +weak/+strong/+backward, +linear/+xor:N/+swap-index,\n"
        << "                            +protect-jumps, +stop (end shortcuts at predicted jumps),\n"
        << "                            +noret/+ras:N/+retbits:N (tagged low halfword bits)\n"
        << "                            successor+direct: +repair, +cc/+cc-local (optional +keep),\n"
        << "                            +cc-static, +packed (requires +cc)\n"
        << "  --cached-btb N            power-of-two BTB rows (default 32)\n"
        << "  --cached-trace FILE       cycle-tagged Execute events for a single model\n"
        << "  --cached-trace-limit N    limit trace output to N events (0: all)\n"
        << "  --stack-top N             initial SP for profiling (RC16 0xfff0, RC32 0x10000)\n"
        << "    --dump WADDR LEN --dump-written\n"
        << "    --mhz also selects the 1 kHz timer clock; without it, ISS uses 50 MHz virtual time\n"
        << "  --uart                    UART console: RX from stdin, TX to stdout\n"
        << "  --fb-icepi                select Icepi layout and 32 MiB board SDRAM\n"
#ifdef RISCC_HEADLESS
        << "  Headless build: window and PNG output unavailable.\n";
#else
        << "  --fb-window --fb-scale N --fb-dump-png FILE\n";
#endif
}

std::string need_arg(int argc, char **argv, int &i, const std::string &opt)
{
    if (++i >= argc)
        throw std::runtime_error(opt + " needs an argument");
    return argv[i];
}

Opts parse_args(int argc, char **argv)
{
    Opts opts;
    for (int i = 1; i < argc; i++)
    {
        std::string opt = argv[i];
        if (opt == "--help" || opt == "-h")
        {
            print_usage(argv[0]);
            std::exit(0);
        }
        else if (opt == "--version")
        {
            std::cout << "riscc-sim " << RISCC_VERSION << "\n";
            std::exit(0);
        }
        else if (opt == "--min")
        {
            opts.min = true;
        }
        else if (opt == "--board-rc32")
        {
            opts.board_rc32 = true;
        }
        else if (opt == "--rc32")
        {
            opts.rc32 = true;
            opts.min = true;
        }
        else if (opt == "--rc32-sys")
        {
            opts.rc32 = true;
            opts.rc32_sys = true;
        }
        else if (opt == "--rc32-full")
        {
            opts.rc32 = true;
            opts.rc32_sys = true;
            opts.full = true;
        }
        else if (opt == "--full")
        {
            opts.full = true;
        }
        else if (opt == "--mdu")
        {
            opts.mdu = true;
        }
        else if (opt == "--mullhu")
        {
            opts.mullhu = true;
        }
        else if (opt == "--adds")
        {
            opts.adds = true;
        }
        else if (opt == "--vsh")
        {
            opts.vsh = true;
        }
        else if (opt == "--iflush")
        {
            opts.iflush = true;
        }
        else if (opt == "--nano")
        {
            opts.nano = true;
        }
        else if (opt == "--fast")
        {
            opts.fast = true;
        }
        else if (opt == "--fast-soft")
        {
            opts.fast = true;
            opts.fast_soft = true;
        }
        else if (opt == "--width")
        {
            opts.width = static_cast<int>(parse_u64(need_arg(argc, argv, i, opt)));
            (void)cycle_table_for_rc16_width(opts.width);
        }
        else if (opt == "--arch")
        {
            const std::string target = need_arg(argc, argv, i, opt);
            std::string model;
            if (target == "cached") model = "base";
            else if (target == "successor" || target.rfind("successor+", 0) == 0)
                model = "biaspc" + target.substr(9);
            else if (target == "prefold") model = target;
            else if (target.rfind("split:", 0) == 0 && cached::Direction(target.substr(6)).split())
                model = target.substr(6);
            else throw std::runtime_error("unknown timing architecture: " + target);
            opts.rc32 = opts.rc32_sys = opts.full = true;
            opts.mullhu = opts.adds = opts.vsh = true;
            opts.cached_models.push_back(model);
        }
        else if (opt == "--cached-model")
            opts.cached_models.emplace_back(need_arg(argc, argv, i, opt));
        else if (opt == "--cached-btb")
            opts.cached_btb = cached::number(need_arg(argc, argv, i, opt), 1024);
        else if (opt == "--cached-trace")
            opts.cached_trace = need_arg(argc, argv, i, opt);
        else if (opt == "--cached-trace-limit")
            opts.cached_trace_limit = parse_u64(need_arg(argc, argv, i, opt));
        else if (opt == "--profile-json")
        {
            opts.profile_json = need_arg(argc, argv, i, opt);
            if (opts.profile_json.empty())
                throw std::runtime_error("--profile-json needs a file name");
        }
        else if (opt == "--stack-top")
        {
            const uint64_t top = parse_u64(need_arg(argc, argv, i, opt));
            if (!top || top > UINT32_MAX)
                throw std::runtime_error("--stack-top must be a nonzero 32-bit address");
            opts.stack_top = static_cast<uint32_t>(top);
        }
        else if (opt == "--max-insns")
        {
            opts.max_insns = parse_u64(need_arg(argc, argv, i, opt));
        }
        else if (opt == "--mhz")
        {
            opts.mhz = parse_double(need_arg(argc, argv, i, opt));
            if (opts.mhz < 0.0)
                throw std::runtime_error("--mhz must be nonnegative");
        }
        else if (opt == "--trace")
        {
            opts.trace = true;
        }
        else if (opt == "--state")
        {
            opts.state = true;
        }
        else if (opt == "--require-result")
        {
            opts.require_result = true;
        }
        else if (opt == "--dump")
        {
            opts.have_dump = true;
            opts.dump_base = static_cast<uint32_t>(parse_u64(need_arg(argc, argv, i, opt)));
            opts.dump_len = static_cast<uint32_t>(parse_u64(need_arg(argc, argv, i, opt)));
        }
        else if (opt == "--dump-written")
        {
            opts.dump_written = true;
        }
        else if (opt == "--uart")
        {
            opts.uart = true;
        }
        else if (opt == "--fb-icepi")
        {
            opts.fb_icepi = true;
        }
#ifdef RISCC_HEADLESS
        else if (opt == "--fb-window" || opt == "--fb-scale" || opt == "--fb-dump-png")
        {
            throw std::runtime_error(opt + " is unavailable in the headless ISS");
        }
#else
        else if (opt == "--fb-window")
        {
            opts.fb_window = true;
        }
        else if (opt == "--fb-scale")
        {
            opts.fb_scale = static_cast<int>(parse_u64(need_arg(argc, argv, i, opt)));
        }
        else if (opt == "--fb-dump-png")
        {
            opts.fb_dump_png = need_arg(argc, argv, i, opt);
        }
#endif
        else if (!opt.empty() && opt[0] == '-')
        {
            throw std::runtime_error("unknown option: " + opt);
        }
        else if (opts.image.empty())
        {
            opts.image = opt;
        }
        else
        {
            throw std::runtime_error("extra positional argument: " + opt);
        }
    }
    if (opts.image.empty())
        throw std::runtime_error("missing image");
    if (opts.cached_trace_limit && opts.cached_trace.empty())
        throw std::runtime_error("--cached-trace-limit requires --cached-trace");
    if (!opts.cached_models.empty() && (!opts.rc32_sys || !opts.full || opts.board_rc32 ||
        opts.mdu || !opts.mullhu || !opts.adds || !opts.vsh))
        throw std::runtime_error("Cached models require --rc32-full --mullhu --adds --vsh (direct SRAM)");
    if (opts.cached_btb < 2 || (opts.cached_btb & (opts.cached_btb - 1)))
        throw std::runtime_error("--cached-btb must be a power of two >= 2");
    if (!opts.cached_trace.empty() && opts.cached_models.size() != 1)
        throw std::runtime_error("--cached-trace requires exactly one --arch or --cached-model");
    if (opts.min && opts.full)
        throw std::runtime_error("--min and --full are mutually exclusive");
    if (opts.board_rc32 && !opts.rc32_sys)
        throw std::runtime_error("--board-rc32 requires --rc32-sys or --rc32-full");
    if (opts.rc32 && (opts.nano || opts.fast))
        throw std::runtime_error("RC32 cannot be combined with RC16 profile options");
    if (opts.rc32_sys && opts.min)
        throw std::runtime_error("--rc32 and --rc32-sys are mutually exclusive");
    if (opts.nano && (opts.min || opts.full))
        throw std::runtime_error("--nano cannot be combined with an RC16 profile");
    if (opts.mdu && !opts.full)
        throw std::runtime_error("--mdu requires --full");
    if (opts.mullhu && !opts.full)
        throw std::runtime_error("--mullhu requires --full");
    if (opts.adds && opts.nano)
        throw std::runtime_error("--adds is unavailable in the nano profile");
    if (opts.vsh && !opts.has_full())
        throw std::runtime_error("--vsh requires a full profile");
    if (opts.iflush && !(opts.has_sys() || opts.rc32_sys))
        throw std::runtime_error("--iflush requires a sys/full profile");
    if (opts.fast && (opts.nano || opts.min))
        throw std::runtime_error("pipelined timing cannot be combined with --nano or --min");
    if (!opts.stack_top)
        opts.stack_top = opts.rc32 ? 0x10000 : 0xfff0;
    if (!opts.rc32 && opts.stack_top > UINT16_MAX)
        throw std::runtime_error("--stack-top exceeds RC16 address range");
    return opts;
}

} // namespace

int main(int argc, char **argv)
{
    try
    {
        Opts opts = parse_args(argc, argv);
        std::vector<uint8_t> image = read_file(opts.image);
        std::unique_ptr<Profile> profile;
        if (!opts.profile_json.empty())
            profile = std::make_unique<Profile>(opts.stack_top);

        if (opts.rc32)
        {
            if (!opts.board_rc32 && (opts.fb_window || !opts.fb_dump_png.empty()))
                throw std::runtime_error("RC32 framebuffer requires --board-rc32");

            RC32Sim sim(image, opts);
            sim.profile = profile.get();
            bool window_closed = false;
            const std::string outcome = opts.board_rc32 ?
                run_sim(sim, opts, window_closed) : run_rc32_sim(sim, opts.max_insns);
            if (profile)
                profile->write(opts.profile_json, sim.insns, sim.cycles);
            const uint16_t result = sim.result;
            const bool normal_halt = !opts.require_result &&
                outcome == "HALT" && result == 0;
            const bool pass = result == 0x600d || normal_halt || window_closed;
            if (pass)
                for (auto &model : sim.models)
                    model.report();
            const double ipc = sim.cycles ? static_cast<double>(sim.insns) /
                static_cast<double>(sim.cycles) : 0.0;
            std::fprintf(stderr, "%s after %llu insns, %llu cycles, IPC=%.3f, result=0x%04X: %s\n",
                outcome.c_str(), static_cast<unsigned long long>(sim.insns),
                static_cast<unsigned long long>(sim.cycles), ipc, result,
                pass ? "PASS" : "FAIL");

            if (opts.state)
            {
                std::fprintf(stderr, "STATE outcome=%s insns=%llu cycles=%llu ipc=%.6f timing=modeled result=0x%04X\n",
                    outcome.c_str(), static_cast<unsigned long long>(sim.insns),
                    static_cast<unsigned long long>(sim.cycles), ipc, result);
                std::fprintf(stderr, "R");
                for (uint32_t value : sim.r)
                    std::fprintf(stderr, " 0x%08X", value);
                std::fprintf(stderr, "\nS");
                for (uint32_t value : sim.s)
                    std::fprintf(stderr, " 0x%08X", value);
                std::fputc('\n', stderr);
            }
            if (opts.dump_written)
            {
                for (const auto &[address, written] : sim.mem_written)
                    if (written)
                        std::fprintf(stderr, "MEM 0x%04X 0x%04X\n",
                            address, sim.mem.at(address));
            }
            if (opts.have_dump)
            {
                for (uint32_t i = 0; i < opts.dump_len; ++i)
                {
                    const uint32_t address = opts.dump_base + i;
                    std::fprintf(stderr, "  [0x%04X] = 0x%04X\n", address,
                        sim.load_half(address << 1));
                }
            }
            return pass ? 0 : 1;
        }

        Sim sim(image, opts);
        sim.profile = profile.get();
        bool window_closed = false;
        const std::string outcome = run_sim(sim, opts, window_closed);
        if (profile)
            profile->write(opts.profile_json, sim.insns, sim.cycles);

        uint16_t result = sim.mem[RESULT_W];
        bool result_pass = result == 0x600d;
        bool normal_halt = !opts.require_result &&
            outcome == "HALT" && result == 0;
        bool pass = result_pass || normal_halt;
        bool window_ok = opts.fb_window && window_closed;
        double ipc = sim.cycles ? static_cast<double>(sim.insns) /
            static_cast<double>(sim.cycles) : 0.0;
        const char *timing_note = opts.fast ? " (estimated fast timing)" : "";
        const char *timing_name = opts.fast ? "estimated-fast" : "modeled";
        std::fprintf(stderr, "%s after %llu insns, %llu cycles, IPC=%.3f, result=0x%04X: %s%s\n",
            outcome.c_str(), static_cast<unsigned long long>(sim.insns),
            static_cast<unsigned long long>(sim.cycles),
            ipc, result, (pass || window_ok) ? "PASS" : "FAIL", timing_note);

        if (opts.state)
        {
            std::fprintf(stderr, "STATE outcome=%s insns=%llu cycles=%llu ipc=%.6f timing=%s result=0x%04X\n",
                outcome.c_str(), static_cast<unsigned long long>(sim.insns),
                static_cast<unsigned long long>(sim.cycles), ipc,
                timing_name, result);
            std::fprintf(stderr, "R");
            for (int i = 0; i < 8; i++)
                std::fprintf(stderr, " 0x%04X", sim.r[i]);
            std::fprintf(stderr, "\nS");
            for (int i = 0; i < 8; i++)
                std::fprintf(stderr, " 0x%04X", sim.s[i]);
            std::fputc('\n', stderr);
        }

        if (opts.dump_written)
        {
            for (size_t i = 0; i < sim.mem_written.size(); i++)
            {
                if (sim.mem_written[i])
                    std::fprintf(stderr, "MEM 0x%04X 0x%04X\n", static_cast<unsigned>(i), sim.mem[i]);
            }
        }
        if (opts.have_dump)
        {
            for (uint32_t i = 0; i < opts.dump_len; i++)
            {
                uint32_t addr = opts.dump_base + i;
                std::fprintf(stderr, "  [0x%04X] = 0x%04X\n", addr & 0xffff, sim.mem[addr & 0x7fff]);
            }
        }

        return (pass || window_ok) ? 0 : 1;
    }
    catch (const std::exception &e)
    {
        std::cerr << "error: " << e.what() << "\n";
        return 1;
    }
}
