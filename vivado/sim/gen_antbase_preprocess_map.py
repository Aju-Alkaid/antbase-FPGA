#!/usr/bin/env python3
"""Build an antbase_preprocess destination-to-source Q4 ROM.

Coefficients use the radial model x_d = x_u * (1 + k1*r^2 + k2*r^4)
in normalized camera coordinates. No external Python packages are needed.
"""

import argparse
import math
from pathlib import Path


def positive(value):
    parsed = int(value)
    if parsed < 1:
        raise argparse.ArgumentTypeError("must be positive")
    return parsed


def finite(value):
    parsed = float(value)
    if not math.isfinite(parsed):
        raise argparse.ArgumentTypeError("must be finite")
    return parsed


def quantize(coord, last):
    return divmod(math.floor(16 * min(last, max(0.0, coord)) + 0.5), 16)


def rom_words(args):
    x_bits = max(1, (args.width - 1).bit_length())
    row_bits = max(1, (2 * args.radius).bit_length())
    digits = (x_bits + row_bits + 8 + 3) // 4
    cx = (args.width - 1) / 2 if args.cx is None else args.cx
    cy = (args.height - 1) / 2 if args.cy is None else args.cy
    fx = float(args.width) if args.fx is None else args.fx
    fy = float(args.height) if args.fy is None else args.fy

    for y in range(args.height):
        for x in range(args.width):
            nx, ny = (x - cx) / fx, (y - cy) / fy
            r2 = nx * nx + ny * ny
            scale = 1 + r2 * (args.k1 + args.k2 * r2)
            sx = cx + nx * scale * fx + args.shift_x
            sy = cy + ny * scale * fy + args.shift_y
            if not (math.isfinite(sx) and math.isfinite(sy)):
                raise ValueError(f"non-finite source coordinate for output ({x}, {y})")
            x0, frac_x = quantize(sx, args.width - 1)
            y0, frac_y = quantize(sy, args.height - 1)
            y1 = y0 + bool(frac_y)
            if y0 < y - args.radius or y1 > y + args.radius:
                raise ValueError(
                    f"output ({x}, {y}) needs source rows {y0}..{y1}, "
                    f"outside ROW_RADIUS={args.radius}"
                )
            row_code = y0 - y + args.radius
            word = (row_code << (x_bits + 8)) | (x0 << 8) | (frac_y << 4) | frac_x
            yield f"{word:0{digits}x}\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", help="hex ROM file, or - for standard output")
    parser.add_argument("--width", type=positive, default=320)
    parser.add_argument("--height", type=positive, default=240)
    parser.add_argument("--radius", type=int, choices=range(16), default=2)
    for name in ("cx", "cy", "fx", "fy"):
        parser.add_argument(f"--{name}", type=finite)
    for name in ("k1", "k2", "shift-x", "shift-y"):
        parser.add_argument(f"--{name}", type=finite, default=0.0)
    args = parser.parse_args()
    if any(f is not None and f <= 0 for f in (args.fx, args.fy)):
        parser.error("--fx and --fy must be positive")
    if args.width * args.height > 2**31 - 1:
        parser.error("WIDTH * HEIGHT exceeds the RTL parameter range")
    try:
        data = "".join(rom_words(args))
        if args.output == "-":
            print(data, end="")
        else:
            Path(args.output).write_text(data, encoding="ascii")
    except (OSError, ValueError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
