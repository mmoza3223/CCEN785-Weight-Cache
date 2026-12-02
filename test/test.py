
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer

NOP = 0
CONFIG = 1
LOAD = 2
EXEC = 3
READ = 4
CLEAR = 5

INT2 = 0
INT4 = 1
INT8 = 2


async def send(dut, op, data=0, mode=0, start=0, last=0):
    await FallingEdge(dut.clk)

    dut.ui_in.value = (
        (op << 5)
        | (mode << 3)
        | (1 << 2)
        | (last << 1)
        | start
    )
    dut.uio_in.value = data

    await ClockCycles(dut.clk, 1)
    await FallingEdge(dut.clk)

    dut.ui_in.value = 0
    dut.uio_in.value = 0


async def address(dut, addr, index=0):
    await send(dut, CONFIG, addr & 255, start=1)
    await send(dut, CONFIG, (addr >> 8) & 1, last=1)
    await send(dut, CONFIG, index)


async def refill(dut, mode, values):
    assert len(values) == 4

    # Send four consecutive LOAD bytes.
    # The cache must not receive idle cycles during refill.
    for i, value in enumerate(values):
        await FallingEdge(dut.clk)

        dut.ui_in.value = (
            (LOAD << 5)
            | (mode << 3)
            | (1 << 2)
            | (int(i == 3) << 1)
            | int(i == 0)
        )
        dut.uio_in.value = value

        await ClockCycles(dut.clk, 1)

    await FallingEdge(dut.clk)
    dut.ui_in.value = 0
    dut.uio_in.value = 0


async def execute(dut):
    await send(dut, EXEC)
    await ClockCycles(dut.clk, 1)
    await Timer(1, unit="ns")
    return int(dut.uo_out.value)


async def read_result(dut):
    await send(dut, READ)

    # Allow the turnaround state to finish.
    await ClockCycles(dut.clk, 1)
    await Timer(1, unit="ns")

    assert int(dut.uio_oe.value) == 255, (
        "Output enable failed"
    )

    value = int(dut.uio_out.value)

    await ClockCycles(dut.clk, 1)
    await Timer(1, unit="ns")

    return value


@cocotb.test()
async def test_weight_cache(dut):
    cocotb.start_soon(
        Clock(dut.clk, 10, unit="us").start()
    )

    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0

    await ClockCycles(dut.clk, 5)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)

    # TEST 1: Reset invalidates cache.
    await address(dut, 3, 0)
    status = await execute(dut)

    assert status & 0x20, (
        "Reset miss test failed"
    )
    dut._log.info("PASS: Reset and cache miss")

    # TEST 2: INT8 refill and signed weight.
    await refill(
        dut, INT8,
        [255, 2, 3, 4]
    )

    await address(dut, 3, 0)
    status = await execute(dut)

    assert status & 0x10, (
        "INT8 hit failed"
    )

    assert await read_result(dut) == 255, (
        "INT8 signed weight failed"
    )
    dut._log.info("PASS: INT8 refill and hit")

    # TEST 3: INT8 last weight.
    await address(dut, 3, 3)
    await execute(dut)

    assert await read_result(dut) == 4, (
        "INT8 index test failed"
    )
    dut._log.info("PASS: INT8 indexing")

    # TEST 4: INT4 signed unpacking.
    await address(dut, 4, 0)

    await refill(
        dut, INT4,
        [0x1F, 0, 0, 0]
    )

    await execute(dut)

    assert await read_result(dut) == 255, (
        "INT4 sign extension failed"
    )

    await address(dut, 4, 1)
    await execute(dut)

    assert await read_result(dut) == 1, (
        "INT4 unpacking failed"
    )

    # Verify all four upper INT4 weight positions (indices 4–7).
    await address(dut, 4, 4)
    await execute(dut)
    assert await read_result(dut) == 0, "INT4 index 4 failed"

    for idx in (5, 6, 7):
        await address(dut, 4, idx)
        await execute(dut)
        assert await read_result(dut) == 0, f"INT4 index {idx} failed"

    dut._log.info("PASS: INT4 indices 4-7")

    dut._log.info("PASS: INT4 unpacking")

    # TEST 5: INT2 signed unpacking.
    await address(dut, 5, 0)

    await refill(
        dut, INT2,
        [0x0B, 0, 0, 0]
    )

    await execute(dut)

    assert await read_result(dut) == 255, (
        "INT2 sign extension failed"
    )

    await address(dut, 5, 1)
    await execute(dut)

    assert await read_result(dut) == 254, (
        "INT2 unpacking failed"
    )
    dut._log.info("PASS: INT2 unpacking")

    # TEST 6: Tag conflict.
    await address(dut, 7, 0)
    status = await execute(dut)

    assert status & 0x20, (
        "Tag conflict test failed"
    )
    dut._log.info("PASS: Tag conflict")

    # TEST 7: Invalid INT8 weight index.
    await address(dut, 3, 4)
    status = await execute(dut)

    assert status & 0x08, (
        "Invalid index test failed"
    )
    dut._log.info("PASS: Invalid weight index")

    # TEST 8: Clear invalidates cache.
    await send(dut, CLEAR, start=1)

    await address(dut, 4, 0)
    status = await execute(dut)

    assert status & 0x20, (
        "Cache clear test failed"
    )
    dut._log.info("PASS: Cache clear")

    dut._log.info(
        "ALL WEIGHT CACHE FUNCTIONAL TESTS PASSED"
    )

