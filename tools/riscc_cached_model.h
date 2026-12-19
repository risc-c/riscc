// RC32 Cached, one-clock instruction/data SRAM. The ISS executes each
// architectural instruction once; these observers model independent front ends.
#pragma once

#include <cstdint>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace cached {

// Only the information needed for timing. Addresses are bytes throughout.
struct Instruction
{
    uint32_t pc, next, r0;
    unsigned rd, reads = 0, extra = 0;
    bool branch, conditional, jall, indirect, jump, skip, load, eligible, writes_flags;
    bool call, ret;
    uint32_t target;

    Instruction(uint32_t pc, uint16_t ir, uint32_t next, uint32_t r0, unsigned shift)
        : pc(pc), next(next), r0(r0), rd((ir >> 11) & 7), target(next)
    {
        const unsigned op = ir >> 14, a = (ir >> 8) & 7, b = ir & 7, f = (ir >> 3) & 31;
        const bool reg = op == 3, sys = reg && f == 31, control = sys && b == 0;
        branch = op == 2 && a == 7;
        conditional = branch && rd < 4;
        jall = op == 0;
        indirect = (sys && b == 1) || (control && (rd == 0 || rd == 5));
        jump = (jall && !rd) || (branch && rd == 4);
        call = (rd && (jall || (sys && b == 1))) || (branch && rd == 7);
        ret = control && rd == 0; // neither RETI nor an arbitrary link-free JALR
        skip = conditional && (ir & 255) == 4;
        load = (op == 1 && !(ir & 1)) || (op == 2 && a == 1) || (reg && (f == 8 || f == 10));
        eligible = !(branch || jall || indirect || control || (load && !rd));
        const bool store = (op == 1 && (ir & 1)) || (reg && f == 11);
        writes_flags = (op == 2 && a == 3) || (reg && f == 20 && !a) ||
            (!rd && !store && !load && !jall && !branch && (!sys || b == 2));
        if (conditional) {
            // Sign is rotated to bit zero. The displacement is in bytes.
            target = pc + 2 + (ir & 254) - ((ir & 1) << 8);
            reads |= 1;
        }
        // Match the hardware interlock, including conservative register reads.
        if (op == 1 || (reg && f != 24 && (!sys || (b & 1))))
            reads |= 1u << a;
        if ((op == 1 && (ir & 1)) || (op == 2 && a >= 2 && !branch) ||
            (reg && (f == 11 || f == 17)))
            reads |= 1u << rd;
        if (reg && (f <= 8 || f == 20 || f == 24))
            reads |= 1u << b;
        if (reg && (f == 7 || f == 20))
            extra = f == 7 ? 2 : 3;
        if (reg && f == 17 && (b & 2) && shift > 8)
            extra = (b & 1) ? 3 : 2;
        if (control && rd == 3)
            throw std::runtime_error("Cached timing does not model IFLUSH");
    }

    bool condition(unsigned kind) const
    {
        return ((kind & 2) ? (r0 >> 31) : (r0 == 0)) != (kind & 1);
    }
};

inline unsigned number(const std::string &text, unsigned limit)
{
    if (text.empty() || text.find_first_not_of("0123456789") != std::string::npos)
        throw std::runtime_error("invalid Cached model parameter: " + text);
    auto n = std::stoul(text);
    if (!n || n > limit)
        throw std::runtime_error("Cached model parameter out of range: " + text);
    return static_cast<unsigned>(n);
}

class Direction
{
    enum Type { PreFold, Base, BiasPC, Last, Bimodal, Gshare, Gselect, Agree } type;
    unsigned mask = 0, history = 0, history_bits = 0;
    bool prefer_taken = false;
    std::vector<uint8_t> table;

public:
    bool guard = false, early = false, direct = false, ideal = false;
    enum class Initial { Taken, Weak, Strong, Backward } initial = Initial::Taken;
    unsigned xor_shift = 0, ras_depth = 0, return_bits = 0;
    bool linear = false, bypass_ret = false;

    explicit Direction(const std::string &spec)
    {
        auto pos = spec.find('+');
        const auto name = spec.substr(0, pos);
        while (pos != std::string::npos) {
            auto end = spec.find('+', pos + 1);
            auto option = spec.substr(pos + 1, end - pos - 1);
            if (option == "guard" && !guard) guard = true;
            else if (option == "taken" && !prefer_taken) prefer_taken = true;
            else if (option == "direct" && !direct) direct = true;
            else if (option == "early" && !early && !ideal) early = true;
            else if (option == "ideal" && !ideal && !early) ideal = true;
            else if (option == "linear" && !linear && !xor_shift) linear = true;
            else if (option.rfind("xor:", 0) == 0 && !xor_shift && !linear)
                xor_shift = number(option.substr(4), 21);
            else if (option == "noret" && !bypass_ret && !ras_depth) bypass_ret = true;
            else if (option.rfind("retbits:", 0) == 0 && !bypass_ret && !ras_depth) {
                return_bits = number(option.substr(8), 31);
                ras_depth = 1;
            } else if (option.rfind("ras:", 0) == 0 && !bypass_ret && !ras_depth) {
                ras_depth = number(option.substr(4), 16);
                bypass_ret = true;
            } else if (option == "weak" && initial == Initial::Taken) initial = Initial::Weak;
            else if (option == "strong" && initial == Initial::Taken) initial = Initial::Strong;
            else if (option == "backward" && initial == Initial::Taken) initial = Initial::Backward;
            else throw std::runtime_error("invalid Cached option: " + option);
            pos = end;
        }
        if (name != "biaspc" && (linear || xor_shift || bypass_ret || ras_depth || initial != Initial::Taken))
            throw std::runtime_error("index, return and initial strength options require successor");
        if (spec == "prefold") {
            type = PreFold;
            return;
        }
        if (name == "base" || name == "biaspc") {
            if (guard || prefer_taken)
                throw std::runtime_error("+guard and +taken require a split predictor");
            if (direct && name == "base")
                throw std::runtime_error("+direct requires fall-through folding");
            type = name == "base" ? Base : BiasPC;
            return;
        }
        auto colon = name.find(':');
        auto algo = name.substr(0, colon);
        if (algo == "last") type = Last;
        else if (algo == "bimodal") type = Bimodal;
        else if (algo == "gshare") type = Gshare;
        else if (algo == "gselect") type = Gselect;
        else if (algo == "agree") type = Agree;
        else throw std::runtime_error("unknown Cached model: " + name);
        if (colon == std::string::npos)
            throw std::runtime_error("missing direction table size: " + name);
        auto args = name.substr(colon + 1);
        if (type == Gshare || type == Gselect) {
            auto sep = args.find(':');
            if (sep == std::string::npos)
                throw std::runtime_error("missing history length: " + name);
            history_bits = number(args.substr(sep + 1), 16);
            args.resize(sep);
        }
        unsigned size = number(args, 65536);
        if ((size & (size - 1)) || (1u << history_bits) > size)
            throw std::runtime_error("expected power-of-two PHT fitting history: " + name);
        if (prefer_taken && type == Last)
            throw std::runtime_error("+taken requires two-bit counters");
        mask = size - 1;
        table.assign(size, type == Last ? 1 : 2); // weak taken (or agree)
    }

    bool initial_strength(bool taken, bool backward) const
    {
        switch (initial) {
        case Initial::Weak: return false;
        case Initial::Strong: return true;
        case Initial::Backward: return taken == backward;
        default: return taken;
        }
    }

    bool prefold() const { return type == PreFold; }
    bool bias() const { return type == BiasPC; }
    bool split() const { return !table.empty(); }
    unsigned index(uint32_t pc) const
    {
        unsigned key = pc >> 1;
        if (type == Gselect)
            return ((key << history_bits) | history) & mask;
        return (key ^ history) & mask;
    }
    uint8_t read(unsigned i) const { return table[i]; }
    bool predict(uint8_t value, bool backward) const
    {
        unsigned confidence = type == Agree && !backward ? 3 - value : value;
        return confidence >= (type == Last || prefer_taken ? 1u : 2u);
    }
    void train(unsigned i, uint8_t v, bool taken, bool backward)
    {
        if (type == Last)
            v = taken;
        else if (taken != (type == Agree && !backward))
            v += v < 3;
        else
            v -= v > 0;
        table[i] = v;
        history = ((history << 1) | taken) & ((1u << history_bits) - 1);
    }
};

class Model
{
    static constexpr unsigned Jump = 4, Normal = 5, Return = 6, Empty = 7;
    struct Row {
        uint32_t pc = 0, target = 0;
        unsigned kind = Empty;
        bool strong = false;
        uint8_t count = 0;
    };
    struct Prediction {
        uint32_t target = 0;
        unsigned kind = Empty, index = 0;
        uint8_t counter = 0;
        bool strong = false, collision = false;
        uint32_t return_pc = 0;
    } x, prev;
    struct Stats {
        uint64_t folds = 0, wrong = 0, replays = 0, redirects = 0, load_stalls = 0, mul_stalls = 0;
        uint64_t returns = 0, return_misses = 0, indirect_misses = 0;
    } stats, measured;
    std::string name;
    Direction dir;
    std::vector<Row> rows;
    std::vector<uint32_t> returns;
    unsigned depth = 0;
    unsigned bits = 0, mask, written, last_row = 0;
    uint64_t cycle, start = 0, ticks = 0;
    uint32_t expected = 0, prev_pc = 0;
    unsigned load_mask = 0, chain_kind = 0;
    bool pair = false, extend = false, verify = false, skip_one = false;
    std::ofstream trace;
    uint64_t trace_remaining;

    unsigned hash(uint32_t pc) const
    {
        unsigned p = pc >> 1;
        return (dir.linear ? p : p ^ (p >> bits)) & mask;
    }

    Prediction lookup(uint32_t pc) const
    {
        unsigned i = hash(pc);
        const auto &r = rows[i];
        bool collision = i == written;
        const bool match = !collision && r.pc == pc;
        // Pre-fold traces use the matched counter as kind. The unqualified
        // victim counter is still needed on a tag miss for replacement.
        if (dir.prefold())
            return {r.target, match ? unsigned(r.count) : 0u, i, r.count, false, collision};
        unsigned kind = match ? r.kind : Empty;
        unsigned index = dir.index(pc);
        uint8_t counter = dir.split() ? dir.read(index) : 0;
        if (dir.split() && kind < Jump && !dir.predict(counter, r.target < pc + 4))
            kind ^= 13; // fall-through kind, inverted low condition bit
        // Kind 6 identifies a return without waiting for instruction decode.
        // On underflow the BTB still predicts its last resolved destination.
        uint32_t target = r.target;
        if (kind == Return) {
            kind = Normal;
            if (depth) {
                const uint32_t low = UINT32_MAX >> (31 - dir.return_bits);
                target = (target & ~low) | (returns[depth - 1] & low);
            }
        }
        // Decode sees the stack before the current Execute edge pushes/pops.
        return {target, kind, index, counter, r.strong, collision,
                depth ? returns[depth - 1] : pc + 2};
    }

    void event(uint64_t at, uint32_t pc, unsigned kind, bool redirect, bool check, bool miss, bool update)
    {
        if (trace_remaining) {
            --trace_remaining;
            trace << at << ' ' << pc << ' ' << kind << ' ' << redirect << ' '
                  << check << ' ' << miss << ' ' << update << '\n';
        }
    }

    // A folded outcome is available one edge after the producer. Keep
    // its original PHT index even if another branch has changed history.
    void feedback(const Prediction &p, uint32_t pc, bool wrong, bool allocating = false)
    {
        if (!allocating && (dir.bias() || dir.guard)) rows[hash(pc)].strong = !wrong;
        if (dir.split() && (p.kind < Jump || p.kind >= 12))
            dir.train(p.index, p.counter, (p.kind >= 12) == wrong, p.target < pc + 4);
    }

    // Original branch-PC BTB: no predecessor lookup, verification or replay.
    // Counter-only writes do not invalidate concurrent target reads.
    void retire_prefold(const Instruction &ins, bool branch_taken)
    {
        const bool hit = x.kind != 0, predicted = x.kind >= 2;
        const bool taken = branch_taken || ins.indirect || ins.jall;
        const bool indirect_wrong = ins.indirect && (predicted ? x.target : ins.pc + 2) != ins.next;
        const bool redirect = indirect_wrong || (ins.jall && !predicted) ||
                              (ins.branch && branch_taken != predicted);
        const bool update = !x.collision && (taken || (hit && ins.branch));
        event(cycle, ins.pc, x.kind, redirect, false, false, update);
        Prediction next;
        if (!redirect) next = lookup(ins.next);
        written = rows.size();
        if (update) {
            auto &row = rows[x.index];
            if (taken && (hit || x.counter < 2) && (!hit || indirect_wrong)) {
                row.pc = ins.pc;
                row.target = ins.next;
                written = x.index;
            }
            if (!hit) row.count = x.counter >= 2 ? x.counter - 1 : 2;
            else if (!ins.conditional) row.count = 3;
            else row.count = taken ? x.counter + (x.counter < 3) : x.counter - 1;
        }
        if (redirect) {
            next = lookup(ins.next);
            written = rows.size();
        }
        stats.redirects += redirect;
        stats.returns += ins.ret;
        stats.return_misses += ins.ret && indirect_wrong;
        stats.indirect_misses += indirect_wrong;
        cycle += 1 + redirect;
        expected = ins.next;
        x = next;
    }

    void mark()
    {
        if (!start) {
            start = cycle;
            stats = {};
        } else if (!ticks) {
            ticks = cycle - start;
            measured = stats;
        }
    }

public:
    Model(const std::string &spec, unsigned entries, const std::string &path, uint64_t limit)
        : name(spec), dir(spec), rows(entries), returns(dir.ras_depth), mask(entries - 1), written(entries),
          cycle(6 + entries), // four reset clocks, BTB clear, fetch and decode
          trace_remaining(path.empty() ? 0 : limit ? limit : UINT64_MAX)
    {
        while ((1u << bits) < entries) ++bits;
        if (dir.xor_shift) bits = dir.xor_shift;
        x = lookup(0);
        if (!path.empty()) {
            trace.open(path);
            if (!trace) throw std::runtime_error("cannot open timing trace: " + path);
        }
    }

    void retire(const Instruction &ins, bool marker)
    {
        // Consume an eliminated transfer and any shortcut hops from the ISS
        // stream. Never silently skip an instruction with side effects.
        if (skip_one || ins.pc != expected) {
            if (!ins.jump && !(skip_one && ins.conditional))
                throw std::runtime_error(name + ": invalid fold at byte PC " + std::to_string(ins.pc));
            skip_one = false;
            return;
        }
        const bool hazard = (load_mask & ins.reads) != 0;
        const unsigned stalls = hazard + ins.extra;
        if (stalls) {
            if (verify) feedback(prev, prev_pc, false);
            verify = false;
            written = rows.size();
            cycle += stalls;
            stats.load_stalls += hazard;
            stats.mul_stalls += ins.extra;
        }
        if (marker) mark();
        const bool taken = ins.branch && (!ins.conditional || ins.condition(ins.rd));
        if (dir.prefold()) {
            load_mask = ins.load ? 1u << ins.rd : 0;
            retire_prefold(ins, taken);
            return;
        }
        const bool hit = x.kind == Normal;
        const bool return_path = dir.bypass_ret && ins.ret;
        const uint32_t predicted = return_path ? x.return_pc : hit ? x.target : ins.pc + 2;
        const bool indirect_wrong = ins.indirect && predicted != ins.next;
        const bool redirect = (!hit && (taken || ins.jall)) || indirect_wrong;
        const bool chain = chain_kind && ins.jall && ins.jump;
        const bool shortcut = extend && (((ins.pc ^ prev_pc) >> 1) & mask) && ins.jump;
        const bool fold = chain || (pair && (ins.conditional || ins.jump));
        const bool skip = pair && ins.skip;
        const bool allocation = !return_path && !x.collision && !(fold && prev.collision) &&
            (!ins.conditional || taken || dir.bias() || dir.split()) &&
            (shortcut || (!hit && (fold || ins.jump || ins.jall || ins.indirect ||
                                   (ins.branch && !ins.conditional))) || indirect_wrong);
        const bool blocked = (dir.bias() || dir.guard) && !shortcut && !hit &&
                             (fold ? prev.strong : x.strong);
        const bool update = allocation && !blocked;
        const bool nt = x.kind >= 12;
        const bool checking = x.kind < Jump || x.kind >= 8;
        const bool wrong = checking && !ins.condition(x.kind);
        // Only registered flags can trigger early correction. A previous
        // load into r0 returns on this edge unless Execute already stalled.
        const bool stable = !ins.writes_flags && (stalls || load_mask != 1);
        const bool early = wrong && (dir.ideal || (dir.early && stable));
        const bool folded = checking || x.kind == Jump;
        // Direct recovery keeps the taken destination even when predicting
        // fall-through. The sequential path supplies P+4 instead of the BTB.
        const bool replay = nt && wrong && !dir.direct;
        const uint32_t successor = nt && (dir.split() || dir.direct) ? ins.pc + 4 : x.target;
        expected = folded || (hit && !ins.indirect) ? successor : ins.next;
        skip_one = folded && !replay;
        load_mask = ins.load ? 1u << ins.rd : 0;
        stats.redirects += redirect;
        stats.returns += ins.ret;
        stats.return_misses += ins.ret && indirect_wrong;
        stats.indirect_misses += indirect_wrong;
        event(cycle, ins.pc, x.kind, redirect || early, verify, false, update);

        // Decode samples the next row *before* this edge's training. A
        // redirect instead reads after the write, with collision suppression.
        Prediction next;
        if (!redirect && !wrong) next = lookup(expected);
        if (ins.call && !returns.empty()) {
            // Overflow discards only the oldest prediction. The architectural
            // link and the target checked at return are never taken from here.
            if (depth == returns.size()) {
                for (unsigned i = 1; i < depth; ++i) returns[i - 1] = returns[i];
                --depth;
            }
            returns[depth++] = ins.pc + (ins.jall ? 4 : 2);
        } else if (ins.ret && depth) {
            --depth;
        }
        const uint32_t key = fold ? prev_pc : ins.pc;
        const unsigned wi = shortcut ? last_row : hash(key);
        written = rows.size();
        // Allocation wins the single replacement-bit write port, even if
        // the successful verification belongs to a different BTB row.
        if (verify) feedback(prev, prev_pc, false, allocation && !shortcut);
        if ((dir.bias() || dir.guard) && allocation && !shortcut)
            rows[wi].strong = ins.conditional && !blocked &&
                              dir.initial_strength(taken, ins.target < ins.pc + 2);
        if (update) {
            if (!shortcut) {
                rows[wi].pc = key;
                rows[wi].kind = chain ? chain_kind : ins.conditional ? ins.rd : fold ? Jump : Normal;
                if (dir.return_bits && ins.ret) rows[wi].kind = Return;
                if (dir.bias() && ins.conditional && !taken) rows[wi].kind ^= 13;
            }
            rows[wi].target = hit && !ins.indirect ? x.target :
                dir.bias() && !dir.direct && ins.conditional && !taken ? ins.next : ins.target;
            last_row = written = wi;
        }
        // A cold pair has the lookup sample from its predecessor. Unpaired
        // or replayed branches have no such sample and never train twice.
        if (dir.split() && pair && ins.conditional)
            dir.train(prev.index, prev.counter, taken, ins.target < ins.pc + 2);
        extend = update && !ins.indirect && !hit && (!ins.conditional || taken);
        chain_kind = !redirect && skip ? 8 + (ins.rd ^ 1) : 0;
        pair = x.kind == Empty && ins.eligible;
        if (!skip) {
            prev = x;
            prev_pc = ins.pc;
        }
        verify = checking && !wrong;

        cycle += 1 + redirect;
        stats.folds += checking;
        if (wrong) {
            ++stats.wrong;
            ++stats.redirects;
            stats.replays += replay;
            if (!early) event(cycle, 0, Empty, true, true, true, false);
            feedback(x, ins.pc, true);
            expected = nt ? (replay ? ins.pc + 2 : x.target) : ins.pc + (x.kind >= 8 ? 8 : 4);
            if (dir.bias() && !x.strong) {
                written = hash(ins.pc);
                rows[written].kind = Empty;
            }
            cycle += early ? 1 : 2;
        }
        if (redirect || wrong) {
            next = lookup(expected);
            written = rows.size();
        }
        x = next;
    }

    void report()
    {
        if (trace.is_open()) {
            trace.flush();
            if (!trace) throw std::runtime_error("failed to write timing trace");
        }
        const Stats &s = ticks ? measured : stats;
        const char *arch = dir.prefold() ? "prefold" : dir.bias() ? "successor" :
                           dir.split() ? "split" : "cached";
        std::cout << "CACHED_MODEL {\"model\":\"" << name << "\",\"arch\":\"" << arch
                  << "\",\"btb\":" << rows.size()
                  << ",\"cycles\":" << cycle - 1 << ",\"ticks\":" << ticks
                  << ",\"folds\":" << s.folds << ",\"wrong\":" << s.wrong
                  << ",\"replays\":" << s.replays << ",\"redirects\":" << s.redirects
                  << ",\"returns\":" << s.returns << ",\"return_misses\":" << s.return_misses
                  << ",\"indirect_misses\":" << s.indirect_misses
                  << ",\"load_stalls\":" << s.load_stalls << ",\"mul_stalls\":" << s.mul_stalls << "}\n";
    }
};

} // namespace cached
