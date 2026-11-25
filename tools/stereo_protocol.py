"""Shared ANTB stereo protocol and blocking client session."""

from __future__ import annotations

import json
import math
import socket
import struct
import time
import zlib
from contextlib import contextmanager
from dataclasses import dataclass
from enum import IntEnum


MAGIC = b"ANTB"
VERSION = 1
HELLO_VERSION = "0.1"
REQUEST = 0
RESPONSE = 1
MODE_FLAGS = {"mock": RESPONSE, "replay": RESPONSE, "pl-test": 0}
HEADER = struct.Struct("!4sBBHIIQQI")
IMAGE_META = struct.Struct("!HHIBBHI")
MAX_DIMENSION = 2048
MAX_PAYLOAD = MAX_DIMENSION ** 2 + IMAGE_META.size
MAX_REQUEST_ID = 0xFFFFFFFF
UNKNOWN_COMMAND = 254
PIXEL_RAMP = bytes(range(256)) * (MAX_DIMENSION // 256 + 1)
CAPTURE_ERROR_CODES = (
    "CAPTURE_TIMEOUT",
    "CAPTURE_SHORT_FRAME",
    "CAPTURE_INCOMPLETE",
    "CAPTURE_FAILED",
)


class MessageType(IntEnum):
    HELLO = 1
    HELLO_REPLY = 2
    GET_STATUS = 3
    STATUS = 4
    CAPTURE = 5
    ACK = 6
    LEFT = 7
    RIGHT = 8
    DONE = 9
    PING = 10
    PONG = 11
    REAL_CAPTURE = 12
    ERROR = 255


class ProtocolError(ValueError):
    """A peer sent an invalid or unexpected protocol message."""


class CaptureError(ProtocolError):
    """The server rejected a capture before ACK and the session is still usable."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


@dataclass(frozen=True)
class Frame:
    message_type: int
    flags: int
    request_id: int
    capture_id: int
    timestamp_ns: int
    payload: bytes


@dataclass(frozen=True)
class Image:
    width: int
    height: int
    side: int
    pixels: memoryview


def encode_request(message_type: int, request_id: int) -> bytes:
    if not 0 <= message_type <= 255 or not 1 <= request_id <= MAX_REQUEST_ID:
        raise ValueError("invalid request type or ID")
    return HEADER.pack(MAGIC, VERSION, message_type, REQUEST, request_id, 0, 0, 0, 0)


def _parse_header(header: bytes, *, response: bool) -> tuple:
    if len(header) != HEADER.size:
        raise ProtocolError("invalid header length")
    magic, version, message_type, flags, request_id, length, capture_id, timestamp, crc = (
        HEADER.unpack(header)
    )
    if magic != MAGIC or version != VERSION:
        raise ProtocolError(f"invalid magic or version: {magic!r}, {version}")
    if flags not in (REQUEST, RESPONSE) or request_id == 0:
        raise ProtocolError(f"invalid flags or request ID: {flags}, {request_id}")
    if length > MAX_PAYLOAD:
        raise ProtocolError(f"payload exceeds limit: {length} bytes")
    if not response and flags == REQUEST and (length or capture_id or timestamp):
        raise ProtocolError("request contains a payload, capture ID or timestamp")
    return message_type, flags, request_id, length, capture_id, timestamp, crc


def _parse_payload(fields: tuple, payload: bytes) -> Frame:
    message_type, flags, request_id, length, capture_id, timestamp, crc = fields
    if len(payload) != length:
        raise ProtocolError(f"expected {length} payload bytes, got {len(payload)}")
    if zlib.crc32(payload) != crc:
        raise ProtocolError(f"payload CRC32 mismatch for request {request_id}, type {message_type}")
    return Frame(message_type, flags, request_id, capture_id, timestamp, payload)


def parse_frame(data: bytes, *, response: bool = False) -> Frame:
    """Parse one frame. Set response=True for replies that may use flags=0."""
    fields = _parse_header(data[:HEADER.size], response=response)
    if len(data) != HEADER.size + fields[3]:
        raise ProtocolError("frame length does not match header")
    return _parse_payload(fields, data[HEADER.size:])


def _remaining(deadline: float) -> float:
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError("request deadline exceeded")
    return remaining


def recv_exact(sock: socket.socket, size: int, deadline: float) -> bytes:
    """Receive exactly size bytes before an absolute monotonic deadline."""
    data = bytearray(size)
    pending = memoryview(data)
    while pending:
        sock.settimeout(_remaining(deadline))
        received = sock.recv_into(pending)
        if not received:
            raise ProtocolError(f"peer disconnected after {size - len(pending)}/{size} bytes")
        pending = pending[received:]
    _remaining(deadline)
    return bytes(data)


def recv_frame(sock: socket.socket, deadline: float, *, response: bool = False) -> Frame:
    """Receive one frame by deadline. Set response=True to allow flags=0 replies."""
    fields = _parse_header(recv_exact(sock, HEADER.size, deadline), response=response)
    return _parse_payload(fields, recv_exact(sock, fields[3], deadline))


def parse_image(frame: Frame, *, validate_pattern: bool = True) -> Image:
    """Validate GRAY8 metadata and, by default, the test pattern."""
    if frame.message_type not in (MessageType.LEFT, MessageType.RIGHT):
        raise ProtocolError(f"type {frame.message_type} is not an image")
    if frame.capture_id == 0 or len(frame.payload) < IMAGE_META.size:
        raise ProtocolError("missing image metadata or capture ID")
    width, height, stride, pixel_format, side, reserved, pixel_bytes = IMAGE_META.unpack_from(
        frame.payload
    )
    if not (1 <= width <= MAX_DIMENSION and 1 <= height <= MAX_DIMENSION):
        raise ProtocolError(f"invalid image dimensions: {width}x{height}")
    expected_side = int(frame.message_type == MessageType.RIGHT)
    if stride != width or pixel_format != 1 or side != expected_side or reserved != 0:
        raise ProtocolError(f"invalid image metadata (stride, format, side, reserved): "
                            f"{stride}, {pixel_format}, {side}, {reserved}")
    pixels = memoryview(frame.payload)[IMAGE_META.size:]
    if pixel_bytes != width * height or len(pixels) != pixel_bytes:
        raise ProtocolError(f"invalid image byte count: declared {pixel_bytes}, got {len(pixels)}, "
                            f"expected {width * height}")
    if not validate_pattern:
        return Image(width, height, side, pixels)
    for row in range(height):
        ramp_start = (3 * row + frame.capture_id + 37 * side) % 256
        expected = PIXEL_RAMP[ramp_start:ramp_start + width]
        actual = pixels[row * width:(row + 1) * width]
        if actual != expected:
            column = next(index for index, pair in enumerate(zip(actual, expected))
                          if pair[0] != pair[1])
            raise ProtocolError(f"capture {frame.capture_id}, side {side}, row {row}, "
                                f"column {column}: pixel {actual[column]} != {expected[column]}")
    return Image(width, height, side, pixels)


def _recv_response(sock, deadline, request_id, flags):
    frame = recv_frame(sock, deadline, response=True)
    if frame.request_id != request_id or (flags is not None and frame.flags != flags):
        raise ProtocolError(f"expected response to request {request_id}, got flags {frame.flags}, "
                            f"request {frame.request_id}, type {frame.message_type}")
    return frame


def _expect_type(frame, expected_type):
    if frame.message_type != expected_type:
        raise ProtocolError(f"request {frame.request_id}: expected {expected_type.name}, "
                            f"got type {frame.message_type}")


def _expect_control_header(frame):
    if frame.capture_id != 0 or frame.timestamp_ns == 0:
        name = MessageType(frame.message_type).name
        raise ProtocolError(f"request {frame.request_id}: {name} requires a zero capture ID "
                            "and a positive timestamp")


def _expect_empty(frame):
    if frame.payload:
        raise ProtocolError(f"type {frame.message_type} requires an empty payload")


def _decode_json(frame):
    try:
        value = json.loads(frame.payload.decode("utf-8"))
    except (ValueError, RecursionError) as exc:
        raise ProtocolError(f"invalid JSON for type {frame.message_type}: {exc}") from exc
    if not isinstance(value, dict):
        raise ProtocolError(f"type {frame.message_type} requires a JSON object")
    return value


def _expect_json(frame, expected):
    value = _decode_json(frame)
    if value != expected or any(type(value[key]) is not type(item) for key, item in expected.items()):
        raise ProtocolError(f"unexpected JSON for type {frame.message_type}: expected {expected!r}")


def _send_request(sock, request_id, message_type, deadline):
    sock.settimeout(_remaining(deadline))
    sock.sendall(encode_request(message_type, request_id))


def _exchange(sock, request_id, command, reply, deadline, *, flags=RESPONSE):
    _send_request(sock, request_id, command, deadline)
    frame = _recv_response(sock, deadline, request_id, flags)
    _expect_type(frame, reply)
    _expect_control_header(frame)
    return frame


def _capture(sock, request_id, deadline, *, mode="mock"):
    flags = MODE_FLAGS[mode]
    _send_request(sock, request_id, MessageType.CAPTURE, deadline)
    ack = _recv_response(sock, deadline, request_id, flags)
    if ack.message_type == MessageType.ERROR:
        _expect_control_header(ack)
        code = _decode_json(ack).get("code")
        if code not in CAPTURE_ERROR_CODES:
            raise ProtocolError(f"request {request_id}: unexpected capture error code {code!r}")
        raise CaptureError(code)
    _expect_type(ack, MessageType.ACK)
    _expect_empty(ack)
    if not ack.capture_id or not ack.timestamp_ns:
        raise ProtocolError("ACK requires a nonzero capture ID and timestamp")
    images = []
    for expected_type in (MessageType.LEFT, MessageType.RIGHT, MessageType.DONE):
        frame = _recv_response(sock, deadline, request_id, flags)
        _expect_type(frame, expected_type)
        if (frame.capture_id, frame.timestamp_ns) != (ack.capture_id, ack.timestamp_ns):
            raise ProtocolError(f"{expected_type.name} capture ID or timestamp differs from ACK")
        if expected_type == MessageType.DONE:
            _expect_empty(frame)
        else:
            images.append(frame)
    left, right = (parse_image(frame, validate_pattern=mode != "replay") for frame in images)
    if (left.width, left.height) != (right.width, right.height):
        raise ProtocolError(f"capture {ack.capture_id}: left and right dimensions differ")
    if mode == "pl-test" and (left.width, left.height) != (320, 240):
        raise ProtocolError(f"capture {ack.capture_id}: pl-test requires 320x240 images")
    return ack.capture_id, left, right


class StereoSession:
    """A blocking stereo connection. Call methods serially."""

    version: str
    mode: str
    hardware_ready: bool

    def __init__(self, sock: socket.socket, timeout: float):
        self._sock = sock
        self._timeout = timeout
        self._request_id = 0

    @classmethod
    def connect(cls, host: str, port: int, timeout: float) -> StereoSession:
        """Connect, negotiate HELLO and read the initial status."""
        if not math.isfinite(timeout) or timeout <= 0:
            raise ValueError("timeout must be finite and positive")
        session = cls(socket.create_connection((host, port), timeout=timeout), timeout)
        with session._request() as (request_id, deadline):
            frame = _exchange(session._sock, request_id, MessageType.HELLO,
                              MessageType.HELLO_REPLY, deadline, flags=None)
            hello = _decode_json(frame)
            mode = hello.get("mode")
            if (not isinstance(mode, str) or mode not in MODE_FLAGS
                    or hello.get("version") != HELLO_VERSION):
                raise ProtocolError("invalid HELLO_REPLY mode or version")
            if frame.flags != MODE_FLAGS[mode]:
                raise ProtocolError(f"invalid HELLO_REPLY flags {frame.flags} for mode {mode}")
            session.version = HELLO_VERSION
            session.mode = mode
        with session._request() as (request_id, deadline):
            status = _decode_json(_exchange(session._sock, request_id, MessageType.GET_STATUS,
                                            MessageType.STATUS, deadline, flags=MODE_FLAGS[mode]))
            hardware_ready = status.get("hardware_ready")
            expected_ready = mode == "pl-test"
            if (status.get("mode") != mode or not isinstance(status.get("state"), str)
                    or hardware_ready is not expected_ready):
                raise ProtocolError("invalid STATUS mode, state or hardware_ready")
            session.hardware_ready = hardware_ready
        return session

    @contextmanager
    def _request(self):
        self._request_id = self._request_id % MAX_REQUEST_ID + 1
        try:
            yield self._request_id, time.monotonic() + self._timeout
        except CaptureError:
            raise
        except (OSError, OverflowError, ProtocolError):
            self.close()
            raise

    def ping(self) -> None:
        with self._request() as (request_id, deadline):
            frame = _exchange(self._sock, request_id, MessageType.PING, MessageType.PONG, deadline,
                              flags=MODE_FLAGS[self.mode])
            _expect_empty(frame)

    def capture(self) -> tuple[int, Image, Image]:
        with self._request() as (request_id, deadline):
            return _capture(self._sock, request_id, deadline, mode=self.mode)

    def close(self) -> None:
        self._sock.close()


MockSession = StereoSession
