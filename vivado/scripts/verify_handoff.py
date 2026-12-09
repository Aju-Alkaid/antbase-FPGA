"""Check the Antbase hardware handoff against the PL contract and archived PS7 init."""
import argparse
import hashlib
import re
import xml.etree.ElementTree as ET
from pathlib import Path
from zipfile import ZipFile


REGISTERS = {0xF8006014, 0xF8006018, 0xF8006020}
MASKWRITE = re.compile(r'EMIT_MASKWRITE\(\s*(0x[\da-f]+)u?\s*,\s*(0x[\da-f]+)u?\s*,\s*(0x[\da-f]+)u?\s*\)', re.I)


def checked(condition, message):
    if not condition:
        raise SystemExit(message)


def ddr_words(archive, filename):
    words = [tuple(int(value, 16) for value in match) for match in MASKWRITE.findall(archive.read(filename).decode())]
    return [word for word in words if word[0] in REGISTERS]


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('xsa', type=Path)
    args.add_argument('bit', type=Path)
    args.add_argument('baseline', type=Path, help='Repository PS-only XSA')
    args.add_argument('--profile', choices=['base', 'dev'], required=True)
    paths = args.parse_args()
    expected_map = {'tsrc':0x43C00000,'img_dma':0x40400000}
    if paths.profile == 'dev':
        expected_map.update(cost_dma=0x40410000, dev_gpio=0x41200000, motor_gpio=0x41210000)

    with ZipFile(paths.xsa) as xsa, ZipFile(paths.baseline) as baseline:
        checked(xsa.testzip() is None, 'Corrupted XSA ZIP member')
        bits = [name for name in xsa.namelist() if name.endswith('.bit')]
        checked(len(bits) == 1 and xsa.read(bits[0]) == paths.bit.read_bytes(), 'Standalone and XSA bitstreams differ')
        for filename in ('ps7_init.c','ps7_init_gpl.c'):
            expected = ddr_words(baseline, filename)
            checked({word[0] for word in expected} == REGISTERS, f'Missing reference DDR entries in {filename}')
            checked(ddr_words(xsa, filename) == expected, f'DDR patch targets differ in {filename}')
        root = ET.fromstring(xsa.read('design_1.hwh'))
        modules = {m.attrib['INSTANCE']:m for m in root.findall('.//MODULE')}
        ps = modules['ps']
        clks = ps.find('PORTS/PORT[@NAME="FCLK_CLK0"]')
        checked(clks is not None and clks.attrib.get('CLKFREQUENCY') == '35714283', 'Unexpected FCLK0')
        ranges = {r.attrib['INSTANCE']:(int(r.attrib['BASEVALUE'],16), int(r.attrib['HIGHVALUE'],16))
                  for r in ps.findall('MEMORYMAP/MEMRANGE') if r.attrib.get('MASTERBUSINTERFACE') == 'M_AXI_GP0'}
        for instance, address in expected_map.items():
            checked(ranges.get(instance) == (address,address+65535), f'Unexpected GP0 range for {instance}: {ranges}')
        for instance, width in (('img_dma',20),('cost_dma',24)):
            if instance not in expected_map:
                continue
            dma = modules[instance]
            params = {p.attrib['NAME']:p.attrib.get('VALUE') for p in dma.findall('PARAMETERS/PARAMETER')}
            for key, value in {'C_INCLUDE_SG':'0','C_INCLUDE_MM2S':'0','C_INCLUDE_S2MM':'1','C_MICRO_DMA':'0',
                               'C_SG_LENGTH_WIDTH':str(width),'C_S_AXIS_S2MM_TDATA_WIDTH':'32',
                               'C_M_AXI_S2MM_DATA_WIDTH':'64','C_INCLUDE_S2MM_DRE':'0'}.items():
                checked(params.get(key) == value, f'{instance} {key} expected {value}, got {params.get(key)}')
            for clock_name in ('s_axi_lite_aclk', 'm_axi_s2mm_aclk'):
                clock = dma.find(f'PORTS/PORT[@NAME="{clock_name}"]')
                checked(clock is not None and clock.attrib.get('CLKFREQUENCY') == '35714283' and
                        clock.find('CONNECTIONS/CONNECTION[@INSTANCE="ps"][@PORT="FCLK_CLK0"]') is not None,
                        f'{instance} {clock_name} is not connected to FCLK0')
            dma_reset = dma.find('PORTS/PORT[@NAME="axi_resetn"]')
            checked(dma_reset is not None and dma_reset.find('CONNECTIONS/CONNECTION[@INSTANCE="rst"][@PORT="peripheral_aresetn"]') is not None,
                    f'{instance} reset is not connected to the peripheral reset')
            intr = dma.find('PORTS/PORT[@NAME="s2mm_introut"]')
            checked(intr is not None and intr.get('SENSITIVITY') == 'LEVEL_HIGH',
                    f'{instance} S2MM interrupt must be active high level')
            checked(dma.find('MEMORYMAP/MEMRANGE[@ADDRESSBLOCK="HP0_DDR_LOWOCM"][@INSTANCE="ps"][@SLAVEBUSINTERFACE="S_AXI_HP0"]') is not None,
                    f'{instance} lacks HP0 DDR segment')
        for instance in ('gp', 'hp'):
            interconnect = modules[instance]
            checked(interconnect.find('PORTS/PORT[@NAME="ACLK"]/CONNECTIONS/CONNECTION[@INSTANCE="ps"][@PORT="FCLK_CLK0"]') is not None,
                    f'{instance} interconnect clock is not FCLK0')
            checked(interconnect.find('PORTS/PORT[@NAME="ARESETN"]/CONNECTIONS/CONNECTION[@INSTANCE="rst"][@PORT="interconnect_aresetn"]') is not None,
                    f'{instance} interconnect reset is not connected')
        irq = ps.find('PORTS/PORT[@NAME="IRQ_F2P"]')
        checked(irq is not None and irq.attrib.get('LEFT') == ('1' if paths.profile == 'dev' else '0') and
                irq.attrib.get('RIGHT') == '0', 'Unexpected fabric IRQ width')
        irq_source, irq_port = ('fabric_irq', 'dout') if paths.profile == 'dev' else ('img_dma', 's2mm_introut')
        checked(irq.find(f'CONNECTIONS/CONNECTION[@INSTANCE="{irq_source}"][@PORT="{irq_port}"]') is not None,
                'Incorrect PS fabric IRQ source')
        if paths.profile == 'dev':
            for index, instance in enumerate(('img_dma','cost_dma')):
                port = modules['fabric_irq'].find(f'PORTS/PORT[@NAME="In{index}"]')
                checked(port is not None and port.find(f'CONNECTIONS/CONNECTION[@INSTANCE="{instance}"][@PORT="s2mm_introut"]') is not None,
                        f'Incorrect IRQ input {index}')
        reset_module = modules['rst']
        reset = reset_module.find('PORTS/PORT[@NAME="ext_reset_in"]')
        checked(reset is not None and reset.find('CONNECTIONS/CONNECTION[@INSTANCE="ps"][@PORT="FCLK_RESET0_N"]') is not None,
                'Missing PS reset route')
        reset_params = {p.attrib['NAME']:p.attrib.get('VALUE') for p in reset_module.findall('PARAMETERS/PARAMETER')}
        aux = reset_module.find('PORTS/PORT[@NAME="aux_reset_in"]')
        checked(reset_params.get('C_EXT_RESET_HIGH') == '0' and reset_params.get('C_AUX_RESET_HIGH') == '0',
                'Unexpected reset input polarity')
        checked(aux is not None and aux.attrib.get('POLARITY') == 'ACTIVE_LOW' and
                aux.find('CONNECTIONS/CONNECTION[@INSTANCE="one"][@PORT="dout"]') is not None,
                'Auxiliary reset must be connected to inactive constant one')
        constant_params = {p.attrib['NAME']:p.attrib.get('VALUE') for p in modules['one'].findall('PARAMETERS/PARAMETER')}
        checked(int(constant_params.get('CONST_VAL', '-1'), 0) == 1, 'Auxiliary reset constant is not one')
        checked(reset_module.find('PORTS/PORT[@NAME="dcm_locked"]/CONNECTIONS/CONNECTION[@INSTANCE="one"][@PORT="dout"]') is not None,
                'Reset controller lock must be connected to constant one')
        checked(reset_module.find('PORTS/PORT[@NAME="slowest_sync_clk"]/CONNECTIONS/CONNECTION[@INSTANCE="ps"][@PORT="FCLK_CLK0"]') is not None,
                'Reset controller clock is not FCLK0')
        debug = reset_module.find('PORTS/PORT[@NAME="mb_debug_sys_rst"]')
        zero_params = {p.attrib['NAME']:p.attrib.get('VALUE') for p in modules['zero'].findall('PARAMETERS/PARAMETER')}
        checked(debug is not None and debug.attrib.get('POLARITY') == 'ACTIVE_HIGH' and
                debug.find('CONNECTIONS/CONNECTION[@INSTANCE="zero"][@PORT="dout"]') is not None and
                int(zero_params.get('CONST_VAL', '-1'), 0) == 0, 'Debug reset must be inactive')
    print(f'XSA_CHECK_PASS profile={paths.profile} sha256={hashlib.sha256(paths.xsa.read_bytes()).hexdigest()}')
    for instance, (start, end) in sorted(ranges.items()):
        print(f'{instance}: 0x{start:08X}..0x{end:08X}')
    print('FCLK0: 35714283 Hz; PS fabric reset and DDR patch targets verified')


if __name__ == '__main__':
    main()
