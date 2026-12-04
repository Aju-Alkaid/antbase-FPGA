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
                               'C_SG_LENGTH_WIDTH':str(width),'C_S_AXIS_S2MM_TDATA_WIDTH':'32'}.items():
                checked(params.get(key) == value, f'{instance} {key} expected {value}, got {params.get(key)}')
            checked(dma.find('MEMORYMAP/MEMRANGE[@ADDRESSBLOCK="HP0_DDR_LOWOCM"]') is not None,
                    f'{instance} lacks HP0 DDR segment')
        irq = ps.find('PORTS/PORT[@NAME="IRQ_F2P"]')
        checked(irq is not None and irq.attrib.get('LEFT') == ('1' if paths.profile == 'dev' else '0') and
                irq.attrib.get('RIGHT') == '0', 'Unexpected fabric IRQ width')
        irq_source = 'fabric_irq' if paths.profile == 'dev' else 'img_dma'
        checked(irq.find(f'CONNECTIONS/CONNECTION[@INSTANCE="{irq_source}"]') is not None, 'Incorrect PS fabric IRQ source')
        if paths.profile == 'dev':
            for index, instance in enumerate(('img_dma','cost_dma')):
                port = modules['fabric_irq'].find(f'PORTS/PORT[@NAME="In{index}"]')
                checked(port is not None and port.find(f'CONNECTIONS/CONNECTION[@INSTANCE="{instance}"][@PORT="s2mm_introut"]') is not None,
                        f'Incorrect IRQ input {index}')
        reset = modules['rst'].find('PORTS/PORT[@NAME="ext_reset_in"]')
        checked(reset is not None and reset.find('CONNECTIONS/CONNECTION[@INSTANCE="ps"][@PORT="FCLK_RESET0_N"]') is not None,
                'Missing PS reset route')
    print(f'XSA_CHECK_PASS profile={paths.profile} sha256={hashlib.sha256(paths.xsa.read_bytes()).hexdigest()}')
    for instance, (start, end) in sorted(ranges.items()):
        print(f'{instance}: 0x{start:08X}..0x{end:08X}')
    print('FCLK0: 35714283 Hz; PS fabric reset and DDR patch targets verified')


if __name__ == '__main__':
    main()
