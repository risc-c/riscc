# Keep row lookup, command control, and payload registers close together.
ctx.createRectangularRegion('command_queue', 12, 1, 23, 12)
# Leave placement room for bridge mux/FF clusters beside command control,
# while keeping payload logic above the line-buffer and CPU-load regions.
ctx.createRectangularRegion('command_payload', 10, 1, 27, 19)
# EBRs occupy rows 25 and 37; keep the line buffer on the controller side.
ctx.createRectangularRegion('line_buffer', 12, 20, 25, 26)
# Keep load-result state alongside the boot RAM bank.
ctx.createRectangularRegion('cpu_load', 12, 20, 33, 30)
# Keep the CPU datapath beside its RF and SRAM, clear of SDRAM command control.
ctx.createRectangularRegion('cpu_execute', 12, 15, 38, 35)
boot_bels = [f'X{x}/Y25/EBR{z}' for x, z in
             ((15, 1), (17, 2), (19, 3), (22, 0), (24, 1), (26, 2), (28, 3), (33, 0))]
cells = {name: cell for name, cell in ctx.cells}
for index, bel in enumerate(boot_bels):
    name = f'soc.cpu.g_sram.ram.0.{index}'
    if name in cells:
        ctx.bindBel(bel, cells[name], STRENGTH_USER)
count = 0
for name, cell in ctx.cells:
    # Keep SDRAM arbitration/control cones with their state. Leaving these
    # LUTs unconstrained can spread a request path outside the memory region.
    if (cell.type == 'TRELLIS_COMB' and
            not name.startswith(('fabric.', 'memory.', 'video.scanout.', 'soc.cpu.cpu.')) and
            not any(key == 'MODE' and str(value) == 'DPRAM'
                    for key, value in cell.params)):
        continue
    if name.startswith(('soc.cpu.cpu.regs.', 'soc.cpu.cpu.r0_zero_q')):
        ctx.constrainCellToRegion(name, 'cpu_load')
    elif name.startswith('soc.cpu.cpu.') and cell.type in ('TRELLIS_COMB', 'TRELLIS_FF'):
        ctx.constrainCellToRegion(name, 'cpu_execute')
    elif name.startswith('memory.controller.') and any(part in name for part in (
        'head_hit', 'load_head', 'head_valid', 'head_data', 'head_mask',
        'head_addr', 'lookup_valid', 'bank_safe',
        'lookup_addr', 'rows_q', 'open_q', 'run_ready', 'recovered', 'state_q',
        'delay_q', 'delay_done', 'head_same_direction', 'count_q', 'full_q',
        'empty_q', 'blocked_q', 'accept', 'mem_stb', 'mem_stall', 'we_fifo')):
        ctx.constrainCellToRegion(name, 'command_queue')
        count += 1
    elif name == 'video.scanout.lines.0.0':
        ctx.bindBel('X13/Y25/EBR0', cell, STRENGTH_USER)
    elif name.startswith('video.scanout.lines'):
        ctx.constrainCellToRegion(name, 'line_buffer')
    elif name.startswith('video.scanout.') and any(part in name for part in (
        'address_q', 'word_q', 'fetch_row', 'fetch_bank', 'setup_q', 'busy_q',
        'block_q', 'issuing_q')):
        ctx.constrainCellToRegion(name, 'command_payload')
    elif name.startswith('fabric.crossing.memory_rst') or name.startswith('memory_reset_sync'):
        ctx.constrainCellToRegion(name, 'command_queue')
    elif name.startswith('fabric.crossing.') and any(part in name for part in (
        'issued_q', 'returned_q', 'issuing_q', 'active_q', 'line_data',
        'producer_', 'consumer_', 'get_q', 'issued_last_q',
        'request_valid_q', 'head_write', 'reply_last_q', 'empty_q')):
        ctx.constrainCellToRegion(name, 'command_payload')
    elif ((name.startswith('fabric.') and not name.startswith('fabric.crossing.')) or
          name.startswith('memory.mem_stb')):
        ctx.constrainCellToRegion(name, 'command_payload')
    elif name.startswith('memory.controller.') and any(part in name for part in (
        'lookup_data', 'lookup_mask')):
        ctx.constrainCellToRegion(name, 'command_payload')
print('Constrained command control cells:', count)
