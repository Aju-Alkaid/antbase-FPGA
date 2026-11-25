#!/usr/bin/env python3
"""Exercise the ANTB stereo service using only the Python standard library."""

import argparse
import math
import socket
import sys
import time
from pathlib import Path

if __package__:
    from . import stereo_protocol as protocol
else:
    import stereo_protocol as protocol

MAGIC = protocol.MAGIC
VERSION = protocol.VERSION
REQUEST = protocol.REQUEST
RESPONSE = protocol.RESPONSE
HEADER = protocol.HEADER
IMAGE_META = protocol.IMAGE_META
MAX_DIMENSION = protocol.MAX_DIMENSION
MAX_PAYLOAD = protocol.MAX_PAYLOAD
MAX_REQUEST_ID = protocol.MAX_REQUEST_ID
UNKNOWN_COMMAND = protocol.UNKNOWN_COMMAND
PIXEL_RAMP = protocol.PIXEL_RAMP
MessageType = protocol.MessageType
ProtocolError = protocol.ProtocolError
Frame = protocol.Frame
Image = protocol.Image
encode_request = protocol.encode_request
parse_frame = protocol.parse_frame
recv_exact = protocol.recv_exact
recv_frame = protocol.recv_frame
parse_image = protocol.parse_image


def _save_pgm(directory, capture_id, image):
    side = ("left", "right")[image.side]
    with (directory / f"capture_{capture_id}_{side}.pgm").open("wb") as output:
        output.write(f"P5\n{image.width} {image.height}\n255\n".encode("ascii"))
        output.write(image.pixels)


def _run(args):
    run_started = time.monotonic()
    if args.output_dir is not None:
        args.output_dir.mkdir(parents=True, exist_ok=True)
    mode = args.mode
    flags = protocol.MODE_FLAGS[mode]
    checks = [
        (MessageType.HELLO, MessageType.HELLO_REPLY,
         {"version": protocol.HELLO_VERSION, "mode": mode}),
        (MessageType.GET_STATUS, MessageType.STATUS,
         {"state": "idle", "mode": mode, "hardware_ready": mode == "pl-test"}),
        (MessageType.PING, MessageType.PONG, None),
    ]
    if mode != "pl-test":
        checks.append((MessageType.REAL_CAPTURE, MessageType.ERROR, {"code": "HARDWARE_NOT_READY"}))
    checks.append((UNKNOWN_COMMAND, MessageType.ERROR, {"code": "UNSUPPORTED_COMMAND"}))
    with socket.create_connection((args.host, args.port), timeout=args.timeout) as sock:
        for request_id, (command, reply, expected) in enumerate(checks, start=1):
            deadline = time.monotonic() + args.timeout
            frame = protocol._exchange(sock, request_id, command, reply, deadline, flags=flags)
            if expected is None:
                protocol._expect_empty(frame)
            else:
                protocol._expect_json(frame, expected)

        for index in range(1, args.count + 1):
            request_id = (len(checks) + index - 1) % MAX_REQUEST_ID + 1
            started = time.monotonic()
            capture_id, left, right = protocol._capture(sock, request_id, started + args.timeout,
                                                        mode=mode)
            elapsed_ms = (time.monotonic() - started) * 1000
            if args.output_dir is not None:
                _save_pgm(args.output_dir, capture_id, left)
                _save_pgm(args.output_dir, capture_id, right)
            print(f"capture {index}/{args.count} request_id={request_id} capture_id={capture_id} "
                  f"size={left.width}x{left.height} left_bytes={len(left.pixels)} "
                  f"right_bytes={len(right.pixels)} elapsed_ms={elapsed_ms:.2f}", flush=True)
    total_elapsed_ms = (time.monotonic() - run_started) * 1000
    print(f"PASS: {args.count}/{args.count} captures passed, total_elapsed_ms={total_elapsed_ms:.2f}",
          flush=True)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=9000)
    parser.add_argument("--mode", choices=protocol.MODE_FLAGS, default="mock",
                        help="expected capture source (default: %(default)s)")
    parser.add_argument("--count", type=int, default=1)
    parser.add_argument("--timeout", type=float, default=10, help="seconds per request")
    parser.add_argument("--output-dir", type=Path, help="save validated stereo pairs as PGM")
    args = parser.parse_args(argv)
    if not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535")
    if args.count < 1:
        parser.error("--count must be positive")
    if not math.isfinite(args.timeout) or args.timeout <= 0:
        parser.error("--timeout must be finite and positive")
    try:
        _run(args)
    except (OSError, OverflowError, ProtocolError) as exc:
        print(f"test client failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
