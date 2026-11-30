import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge
from cocotb.utils import get_sim_time
from test import address, refill, execute, read_result, INT8

@cocotb.test()
async def measure_performance(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="us").start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)

    hits = 0
    misses = 0

    await address(dut, 3, 0)
    miss_start = get_sim_time(unit='ns')
    status = await execute(dut)
    miss_cycles = (get_sim_time(unit='ns') - miss_start) / 10000
    assert status & 0x20, "Expected cold-cache miss"
    misses += 1
    dut._log.info(f"LATENCY: miss_EXEC={miss_cycles:.1f} clock cycles")

    refill_start = get_sim_time(unit='ns')
    await refill(dut, INT8, [1, 2, 3, 4])
    await ClockCycles(dut.clk, 2)
    refill_cycles = (get_sim_time(unit='ns') - refill_start) / 10000
    dut._log.info(f"LATENCY: refill_sequence={refill_cycles:.1f} clock cycles")

    full_read_cycles = []
    for index in range(4):
        start_time = get_sim_time(unit='ns')
        await address(dut, 3, index)
        hit_start = get_sim_time(unit='ns')
        status = await execute(dut)
        hit_cycles = (get_sim_time(unit='ns') - hit_start) / 10000
        assert status & 0x10, f"Expected hit at index {index}"
        value = await read_result(dut)
        assert value == index + 1, f"Wrong weight at index {index}"
        full_read_cycles.append(
            (get_sim_time(unit='ns') - start_time) / 10000
        )
        hits += 1

    dut._log.info(f"LATENCY: full_read_average={sum(full_read_cycles)/len(full_read_cycles):.1f} clock cycles")
    dut._log.info(f"LATENCY: hit_EXEC={hit_cycles:.1f} clock cycles")
    total = hits + misses
    dut._log.info(f"PERFORMANCE: hits={hits}, misses={misses}")
    dut._log.info(f"PERFORMANCE: hit_rate={hits/total*100:.2f}%")
    dut._log.info("PERFORMANCE TEST PASSED")
