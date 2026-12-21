# The DSPs capture on the first multiply edge, hold on the second, and
# write W on the third. Only the product path has two clocks to settle.
# Adjust the cpu instance path when integrating in a different hierarchy.
set mac_pins [get_pins {cpu|low_mac|resulta* cpu|high_mac|resulta*}]
set mac_dest [get_registers {cpu|file*wb_q*}]
set_multicycle_path -setup 2 -through $mac_pins -to $mac_dest
set_multicycle_path -hold 1 -through $mac_pins -to $mac_dest
