from __future__ import annotations

from PyQt6.QtCore import QRectF, Qt
from PyQt6.QtGui import QColor, QImage, QPainter, QPixmap
from PyQt6.QtWidgets import (
    QGridLayout,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QPushButton,
    QSizePolicy,
    QSpinBox,
    QVBoxLayout,
    QWidget,
)


_PANE_GAP = 12
_STATES = {
    "disconnected": ("未连接", "连接", True, True, False, "#acb8c8"),
    "connecting": ("正在连接", "连接中…", False, False, False, "#f4c66d"),
    "connected": ("已连接", "断开", False, True, True, "#76d6ac"),
    "capturing": ("正在采集", "断开", False, False, False, "#81c7fa"),
    "disconnecting": ("正在断开", "断开中…", False, False, False, "#f4c66d"),
    "error": ("发生错误", "重新连接", True, True, False, "#ffa497"),
    "offline": ("离线回放", "连接", False, False, False, "#81c7fa"),
}


class _StereoPreview(QWidget):
    def __init__(self, parent):
        super().__init__(parent)
        self._frames = (QPixmap(), QPixmap())
        self.setMinimumHeight(156)
        self.setAccessibleName("左右目图像预览")

    def set_frames(self, left: QPixmap, right: QPixmap) -> None:
        self._frames = (left, right)
        self.update()

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
        pane_width = (self.width() - _PANE_GAP) // 2
        pane_height = self.height()
        max_width = max(1, *(frame.width() for frame in self._frames))
        max_height = max(1, *(frame.height() for frame in self._frames))
        scale = min((pane_width - 2) / max_width, (pane_height - 2) / max_height)

        for index, frame in enumerate(self._frames):
            pane = QRectF(index * (pane_width + _PANE_GAP), 0, pane_width, pane_height)
            painter.fillRect(pane, QColor("#10151c"))
            painter.setPen(QColor("#364454"))
            painter.drawRect(pane.adjusted(0.5, 0.5, -0.5, -0.5))

            if frame.isNull():
                painter.setPen(QColor("#a0adbd"))
                painter.drawText(pane, Qt.AlignmentFlag.AlignCenter, "等待采集")
                continue

            width = frame.width() * scale
            height = frame.height() * scale
            target = QRectF(
                pane.center().x() - width / 2,
                pane.center().y() - height / 2,
                width,
                height,
            )
            painter.drawPixmap(target, frame, QRectF(frame.rect()))


class StereoView(QWidget):
    def __init__(self, parent=None, *, offline: bool = False):
        super().__init__(parent)
        self.setObjectName("stereoWorkbench")
        self.setWindowTitle("双目采集工作台")
        self.setMinimumSize(620, 340)
        self.resize(880, 520)
        self.setStyleSheet("""
            QWidget#stereoWorkbench { background: #202832; color: #e9eef5; }
            QWidget#stereoWorkbench QLabel { color: #e9eef5; }
            QWidget#stereoWorkbench QLabel[muted="true"] { color: #acb8c8; }
            QWidget#stereoWorkbench QLabel[heading="true"] { font-weight: bold; }
            QWidget#stereoWorkbench QLineEdit, QWidget#stereoWorkbench QSpinBox,
            QWidget#stereoWorkbench QPushButton {
                color: #e9eef5; background: #2a3542; border: 1px solid #48596d;
                border-radius: 4px; padding: 5px 8px;
            }
            QWidget#stereoWorkbench QPushButton#captureButton:enabled {
                color: #ffffff; background: #286695; border-color: #477eab;
            }
            QWidget#stereoWorkbench QPushButton:hover:enabled { border-color: #81c7fa; }
            QWidget#stereoWorkbench QLineEdit:focus, QWidget#stereoWorkbench QSpinBox:focus,
            QWidget#stereoWorkbench QPushButton:focus { border-color: #81c7fa; }
            QWidget#stereoWorkbench QLineEdit:disabled, QWidget#stereoWorkbench QSpinBox:disabled,
            QWidget#stereoWorkbench QPushButton:disabled {
                color: #9aa9ba; background: #242e39; border-color: #384757;
            }
        """)

        self.host_input = QLineEdit("127.0.0.1", self)
        self.port_input = QSpinBox(self)
        self.port_input.setRange(1, 65535)
        self.port_input.setValue(9000)
        self.connect_button = QPushButton(self)
        self.capture_button = QPushButton("单次采集", self)
        self.capture_button.setObjectName("captureButton")

        host_label = QLabel("主机", self)
        host_label.setBuddy(self.host_input)
        port_label = QLabel("端口", self)
        port_label.setBuddy(self.port_input)
        controls = QHBoxLayout()
        controls.setSpacing(8)
        controls.addWidget(host_label)
        controls.addWidget(self.host_input, 1)
        controls.addWidget(port_label)
        controls.addWidget(self.port_input)
        controls.addWidget(self.connect_button)
        controls.addWidget(self.capture_button)

        self._state_label = QLabel(self)
        self._state_label.setProperty("heading", True)
        self._detail_label = QLabel(self)
        self._detail_label.setTextFormat(Qt.TextFormat.PlainText)
        self._detail_label.setProperty("muted", True)
        self._detail_label.setWordWrap(True)
        self._detail_label.setSizePolicy(
            QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred
        )
        status = QHBoxLayout()
        status.setSpacing(12)
        status.addWidget(self._state_label, alignment=Qt.AlignmentFlag.AlignTop)
        status.addWidget(self._detail_label, 1)

        self._preview = _StereoPreview(self)
        previews = QGridLayout()
        previews.setHorizontalSpacing(_PANE_GAP)
        previews.setVerticalSpacing(6)
        for column, title in enumerate(("左目", "右目")):
            heading = QLabel(title, self)
            heading.setProperty("heading", True)
            previews.addWidget(heading, 0, column)
            previews.setColumnStretch(column, 1)
        previews.addWidget(self._preview, 1, 0, 1, 2)
        previews.setRowStretch(1, 1)

        self._capture_label = QLabel(self)
        self._capture_label.setProperty("muted", True)
        self._capture_label.setWordWrap(True)

        layout = QVBoxLayout(self)
        layout.setContentsMargins(16, 16, 16, 16)
        layout.setSpacing(12)
        layout.addLayout(controls)
        layout.addLayout(status)
        layout.addLayout(previews, 1)
        layout.addWidget(self._capture_label)

        if offline:
            self.setWindowTitle("双目离线回放")
            for index in range(controls.count()):
                controls.itemAt(index).widget().hide()
            self.set_state("offline", "本地 GRAY8 PGM")
        else:
            self.set_state("disconnected", "")
        self.clear_capture()

    def set_state(self, state: str, detail: str) -> None:
        label, button, editable, can_connect, can_capture, color = _STATES[state]
        self._state_label.setText(label)
        self._state_label.setStyleSheet(f"color: {color};")
        self._detail_label.setText(detail)
        self.host_input.setEnabled(editable)
        self.port_input.setEnabled(editable)
        self.connect_button.setText(button)
        self.connect_button.setEnabled(can_connect)
        self.capture_button.setText("采集中…" if state == "capturing" else "单次采集")
        self.capture_button.setEnabled(can_capture)

    @staticmethod
    def _to_pixmap(image) -> QPixmap:
        pixels = image.pixels.tobytes()
        frame = QImage(
            pixels, image.width, image.height, image.width, QImage.Format.Format_Grayscale8
        ).copy()
        return QPixmap.fromImage(frame)

    def show_capture(self, capture_id: int, left, right, elapsed_ms: float | None = None) -> None:
        self._preview.set_frames(self._to_pixmap(left), self._to_pixmap(right))
        left_size = f"{left.width} × {left.height}"
        right_size = f"{right.width} × {right.height}"
        dimensions = left_size if left_size == right_size else f"左 {left_size}  /  右 {right_size}"
        detail = f"采集编号 {capture_id}  ·  {dimensions}"
        if elapsed_ms is not None:
            detail += f"  ·  {elapsed_ms:.1f} ms"
        self._capture_label.setText(detail)

    def clear_capture(self) -> None:
        self._preview.set_frames(QPixmap(), QPixmap())
        self._capture_label.setText("暂无采集记录")
