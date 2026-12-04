# Development profile: plug in a second, independent cost S2MM and two AXI GPIO banks.
dma cost_dma 24
ip axi_gpio:2.0 dev_gpio {CONFIG.C_IS_DUAL 1 CONFIG.C_GPIO_WIDTH 32 CONFIG.C_ALL_OUTPUTS 1 CONFIG.C_GPIO2_WIDTH 32 CONFIG.C_ALL_INPUTS_2 1 CONFIG.C_DOUT_DEFAULT 0x00008000}
ip axi_gpio:2.0 motor_gpio {CONFIG.C_IS_DUAL 1 CONFIG.C_GPIO_WIDTH 32 CONFIG.C_ALL_OUTPUTS 1 CONFIG.C_GPIO2_WIDTH 16 CONFIG.C_ALL_OUTPUTS_2 1}
ip xlconcat:2.1 fabric_irq {CONFIG.NUM_PORTS 2}
create_bd_cell -type module -reference antbase_dev dev
wires ps/FCLK_CLK0 dev/clk dev_gpio/s_axi_aclk motor_gpio/s_axi_aclk cost_dma/s_axi_lite_aclk cost_dma/m_axi_s2mm_aclk
wires rst/peripheral_aresetn dev/rst_n dev_gpio/s_axi_aresetn motor_gpio/s_axi_aresetn cost_dma/axi_resetn
wires dev_gpio/gpio_io_o dev/control
wires dev/status dev_gpio/gpio2_io_i
wires motor_gpio/gpio_io_o dev/motor_period
wires motor_gpio/gpio2_io_o dev/motor_steps
intf gp/M02_AXI cost_dma/S_AXI_LITE
intf gp/M03_AXI dev_gpio/S_AXI
intf gp/M04_AXI motor_gpio/S_AXI
intf dev/M_AXIS cost_dma/S_AXIS_S2MM
intf cost_dma/M_AXI_S2MM hp/S01_AXI
wires img_dma/s2mm_introut fabric_irq/In0
wires cost_dma/s2mm_introut fabric_irq/In1
wires fabric_irq/dout ps/IRQ_F2P
map_gp cost_dma/S_AXI_LITE 0x40410000
map_gp dev_gpio/S_AXI 0x41200000
map_gp motor_gpio/S_AXI 0x41210000
