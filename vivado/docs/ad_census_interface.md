# AD-Census §2.4 接口

RTL 模块 `ad_census` 默认处理 320×240 双目图像。`IMG_WIDTH` 和 `IMG_HEIGHT` 设定图像尺寸，`X_BITS` 和 `Y_BITS` 默认取对应坐标所需位宽，最小为 1。所有端口使用同一 `clk`。同步低有效复位 `rst_n` 清空待处理输入与待发输出，释放复位后输入从 SOF 开始。

## 输入像素

| 信号 | 方向 / 位宽 | 定义 |
|---|---|---|
| `s_valid`, `s_ready` | 入 / 出，各 1 | 同一上升沿两者均为 1 时接收一个像素对 |
| `s_left_gray`, `s_right_gray` | 入，各 8 | 图像校正后的左、右 GRAY8，来自同一 `(x,y)`，按行优先 |
| `s_sof`, `s_eol` | 入，各 1 | `s_sof` 标记 `(0,0)`，`s_eol` 标记每行最后一个像素 |
| `cfg_alpha` | 入，9 | `0..256` 表示权重 `0..1`，在输入 SOF 握手锁存，较大值按 256 处理 |

输入阻塞期间，上游应保持像素和边带稳定。`s_eol` 与参数行宽不符时，后续输入等到下一次 SOF 才重新计入图像。新 SOF 可重新建立坐标。已发出的部分帧由下游按新的 `m_sof` 重同步。

## 输出代价

| 信号 | 方向 / 位宽 | 定义 |
|---|---|---|
| `m_valid`, `m_ready` | 出 / 入，各 1 | 同一上升沿两者均为 1 时接收一组，背压时整组保持稳定 |
| `m_x`, `m_y` | 出，`X_BITS` / `Y_BITS` | 左图 0 基中心坐标，x 向右、y 向下，先 x 后 y |
| `m_disp_base` | 出，8 | 当前坐标的 17 组依次为 `0,8,…,128` |
| `m_cost` | 出，64 | lane `i` 对应视差 `d = m_disp_base + i`，代价字节放在 `[8*i +: 8]` |
| `m_invalid` | 出，8 | bit `i = 1` 表示该 lane 无有效窗口或 `d > 128`，代价字节为 0 |
| `m_last_group` | 出，1 | 当前坐标的第 17 组，即 `m_disp_base == 128` |
| `m_sof`, `m_eol` | 出，各 1 | `m_sof` 只标记全帧第一组，`m_eol` 只标记每行最后一组 |

全帧输出 `IMG_WIDTH * IMG_HEIGHT * 17` 组，包含四周边界坐标。任一中心的 3×3 窗口越界就将相应 lane 标无效。右中心是 `(x-d,y)`。最后一组中仅 lane 0 可有效。AXIS 整帧末组可用 `m_eol && (m_y == IMG_HEIGHT-1)` 判定，mask 按打包合同传到接收端，数值 0 也可能是有效代价。

Census 按从左上到右下的行序写 bit 0…7，跳过中心，邻居严格大于中心时取 1。像素灰度绝对差与 Census 汉明距离按 §2.4 直接加权。输出 8 位整数，计算式是 `(AD * (256 - alpha) + Hamming * alpha) >> 8`，即向下取整。

## Vivado xsim 自验证

在仓库根目录执行 `powershell -ExecutionPolicy Bypass -File .\vivado\sim\run_ad_census_xsim.ps1`。可用 `-VivadoBin` 覆盖安装路径。脚本会打印独立的 TEMP 目录，日志成功标记为 `TB_AD_CENSUS_PASS`。黄金模型逐组逐 lane 检查边带、代价和 mask，覆盖 d=0..128、多个历史环绕、五组 alpha、随机背压和背压中复位恢复。
