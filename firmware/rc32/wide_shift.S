#include "../builtins/pair_shift.inc"

        PAIR_SHIFT __ashldi3, 1, 0, SRL, SRLI
        PAIR_SHIFT __lshrdi3, 0, 0, SRL, SRLI
        PAIR_SHIFT __ashrdi3, 0, 1, SRA, SRAI
