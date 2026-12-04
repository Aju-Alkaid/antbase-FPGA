# antbase-pl 时序约束
#
# 本设计为单时钟域：全部 PL 逻辑运行在 PS7 FCLK_CLK0（35.714 MHz）上。
# PS7 IP 的 XDC 自动对 FCLK_CLK0 创建 create_clock 并传播到所有内部路径，
# 此处无需手工约束。
#
# 本期无外部 IO（测试图源 + DMA 全部走 PS 互联），故无引脚约束。
# 后续接入真实相机/LED 等外部 IO 时，引脚与 IOSTANDARD 依据：
#   开发板资料/蚂蚁s9引脚分配总表.md（BANK34/35 = LVCMOS33，K17=100M 时钟入）
#
# 时序目标：FCLK_CLK0 35.714 MHz（周期 28 ns）余量极大；
# DMA HP0 写通道由 PS 侧时钟控制，AXI 路径均在同一时钟域内。
