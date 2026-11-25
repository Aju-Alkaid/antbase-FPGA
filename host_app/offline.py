import argparse
import re
import sys
from pathlib import Path

from PyQt6.QtCore import QIODevice, QSaveFile
from PyQt6.QtWidgets import QApplication

from tools.stereo_protocol import MAX_DIMENSION, Image

from .view import StereoView


_CAPTURE_NAME = re.compile(r"capture_([1-9][0-9]*)_(left|right)\.pgm")
_PGM_GAP = rb"(?:\s|#[^\r\n]*[\r\n])+"
_PGM_HEADER = re.compile(
    rb"P5%s([0-9]+)%s([0-9]+)%s([0-9]+)(?:\s|#[^\r\n]*[\r\n])"
    % (_PGM_GAP, _PGM_GAP, _PGM_GAP)
)
_PGM_HEADER_LIMIT = 4096


def _read_gray8(path: Path, side: int) -> Image:
    if not path.is_file():
        raise ValueError(f"PGM 文件不存在或不是普通文件：{path}")
    with path.open("rb") as source:
        header = _PGM_HEADER.match(source.read(_PGM_HEADER_LIMIT))
        if header is None:
            raise ValueError(f"{path}：无效的 P5 PGM 文件头")
        width, height, maxval = map(int, header.groups())
        if maxval != 255:
            raise ValueError(f"{path}：GRAY8 要求 Maxval=255，实际为 {maxval}")
        if not (1 <= width <= MAX_DIMENSION and 1 <= height <= MAX_DIMENSION):
            raise ValueError(f"{path}：尺寸 {width}×{height} 超出 1–{MAX_DIMENSION} 范围")
        source.seek(header.end())
        expected = width * height
        pixels = source.read(expected + 1)
        if len(pixels) != expected:
            raise ValueError(f"{path}：像素数据应恰好为 {expected} 字节，文件截断或有多余数据")
    return Image(width, height, side, memoryview(pixels))


def _load_pair(left_path: Path, right_path: Path) -> tuple[int, Image, Image]:
    left_name = _CAPTURE_NAME.fullmatch(left_path.name)
    right_name = _CAPTURE_NAME.fullmatch(right_path.name)
    if left_name is None or left_name[2] != "left":
        raise ValueError("--left 文件名须为 capture_<编号>_left.pgm")
    if right_name is None or right_name[2] != "right":
        raise ValueError("--right 文件名须为 capture_<编号>_right.pgm")
    if left_name[1] != right_name[1]:
        raise ValueError(f"左右采集编号不一致：{left_name[1]} 和 {right_name[1]}")
    if left_path.parent.resolve() != right_path.parent.resolve():
        raise ValueError("左右 PGM 须位于同一采集目录")
    left = _read_gray8(left_path, side=0)
    right = _read_gray8(right_path, side=1)
    if (left.width, left.height) != (right.width, right.height):
        raise ValueError(f"左右尺寸不一致：{left.width}×{left.height} 和 {right.width}×{right.height}")
    return int(left_name[1]), left, right


def _save_snapshot(window: StereoView, path: Path) -> None:
    output = QSaveFile(str(path))
    if not output.open(QIODevice.OpenModeFlag.WriteOnly):
        raise OSError(f"无法写入 {path}：{output.errorString()}")
    if not window.grab().save(output, "PNG"):
        output.cancelWriting()
        raise OSError(f"无法编码 PNG：{path}")
    if not output.commit():
        raise OSError(f"无法保存 {path}：{output.errorString()}")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m host_app offline",
        description="回放同一目录、同一采集编号的左右 GRAY8 PGM。",
    )
    parser.add_argument("--left", type=Path, required=True, help="capture_<编号>_left.pgm")
    parser.add_argument("--right", type=Path, required=True, help="capture_<编号>_right.pgm")
    parser.add_argument("--snapshot", type=Path, help="保存双目窗口 PNG 后退出，同名 PNG 会被替换")
    args = parser.parse_args(argv)
    try:
        capture_id, left, right = _load_pair(args.left, args.right)
        if args.snapshot is not None:
            if args.snapshot.suffix.lower() != ".png":
                raise ValueError("--snapshot 路径须以 .png 结尾")
            if args.snapshot.resolve() in (args.left.resolve(), args.right.resolve()):
                raise ValueError("--snapshot 不能指向输入 PGM")
    except (OSError, ValueError) as error:
        parser.error(str(error))

    app = QApplication([sys.argv[0]])
    window = StereoView(offline=True)
    window.show_capture(capture_id, left, right)
    window.show()
    if args.snapshot is None:
        return app.exec()

    app.processEvents()
    try:
        _save_snapshot(window, args.snapshot)
    except OSError as error:
        parser.exit(1, f"{error}\n")
    print(f"已保存采集 {capture_id} 的双目预览：{args.snapshot}")
    return 0
