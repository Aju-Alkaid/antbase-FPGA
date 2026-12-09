# Rebuild the Zynq-7010 DMA test-pattern reference design in an empty run directory.
# ANTBASE_FULL=1 adds the PL development image with a second S2MM for cost data.
set script_dir [file normalize [file dirname [info script]]]
set pl_dir [file dirname $script_dir]
set src_dir [file join $pl_dir src]
set run_dir [pwd]
set full [expr {[info exists ::env(ANTBASE_FULL)] && $::env(ANTBASE_FULL) eq "1"}]
set project_name [expr {$full ? "antbase-pl-dev" : "antbase-pl"}]
create_project $project_name [file join $run_dir project] -part xc7z010clg400-1
set files [list [file join $src_dir antbase_testsrc.v]]
if {$full} {
    set files [concat $files [glob -directory $src_dir *.v]]
    set files [lsort -unique $files]
}
add_files -norecurse $files
set_property source_mgmt_mode All [current_project]
source [file join $script_dir ps7_params.tcl]
create_bd_design design_1

proc ip {type instance config} {
    set cell [create_bd_cell -type ip -vlnv xilinx.com:ip:$type $instance]
    if {[llength $config]} {set_property -dict $config $cell}
    return $cell
}
proc intf {a b} {connect_bd_intf_net [get_bd_intf_pins $a] [get_bd_intf_pins $b]}
proc wires {args} {connect_bd_net [get_bd_pins $args]}
proc dma {name length} {
    ip axi_dma:7.1 $name [list CONFIG.c_include_sg 0 CONFIG.c_micro_dma 0 \
        CONFIG.c_sg_length_width $length CONFIG.c_include_mm2s 0 CONFIG.c_include_s2mm 1 \
        CONFIG.c_s_axis_s2mm_tdata_width 32 CONFIG.c_m_axi_s2mm_data_width 64 CONFIG.c_s2mm_burst_size 16]
}
proc interconnect {name slaves masters} {
    ip axi_interconnect:2.1 $name [list CONFIG.NUM_SI $slaves CONFIG.NUM_MI $masters]
}
proc wire_ic {name slaves masters} {
    wires ps/FCLK_CLK0 $name/ACLK
    wires rst/interconnect_aresetn $name/ARESETN
    foreach {prefix count} [list S $slaves M $masters] {
        for {set i 0} {$i < $count} {incr i} {
            set p [format {%s/%s%02d} $name $prefix $i]
            wires ps/FCLK_CLK0 ${p}_ACLK
            wires rst/peripheral_aresetn ${p}_ARESETN
        }
    }
}
proc map_gp {target offset} {
    set ranges [get_bd_addr_segs -of_objects [get_bd_intf_pins $target]]
    if {[llength $ranges] != 1} {error "Expected one slave register segment on $target: $ranges"}
    assign_bd_address -offset $offset -range 64K -target_address_space [get_bd_addr_spaces ps/Data] $ranges
}

set ps [ip processing_system7:5.5 ps {}]
ps7_apply_repo_params $ps [file join $pl_dir board ps7-baseline.hwh]
set tsrc [create_bd_cell -type module -reference antbase_testsrc tsrc]
dma img_dma 20
set gp_ports [expr {$full ? 5 : 2}]
set hp_ports [expr {$full ? 2 : 1}]
interconnect gp 1 $gp_ports
interconnect hp $hp_ports 1
ip proc_sys_reset:5.0 rst {CONFIG.C_EXT_RESET_HIGH 0}
ip xlconstant:1.1 one {CONFIG.CONST_VAL 1}
ip xlconstant:1.1 zero {CONFIG.CONST_VAL 0}
wires ps/FCLK_RESET0_N rst/ext_reset_in
wires one/dout rst/dcm_locked rst/aux_reset_in
wires zero/dout rst/mb_debug_sys_rst
wires ps/FCLK_CLK0 rst/slowest_sync_clk ps/M_AXI_GP0_ACLK ps/S_AXI_HP0_ACLK \
    tsrc/s_axi_aclk tsrc/m_axis_aclk img_dma/s_axi_lite_aclk img_dma/m_axi_s2mm_aclk
wires rst/peripheral_aresetn tsrc/s_axi_aresetn tsrc/m_axis_aresetn img_dma/axi_resetn
wire_ic gp 1 $gp_ports
wire_ic hp $hp_ports 1

intf ps/M_AXI_GP0 gp/S00_AXI
intf gp/M00_AXI tsrc/S_AXI
intf gp/M01_AXI img_dma/S_AXI_LITE
intf tsrc/M_AXIS img_dma/S_AXIS_S2MM
intf img_dma/M_AXI_S2MM hp/S00_AXI
intf hp/M00_AXI ps/S_AXI_HP0
map_gp tsrc/S_AXI 0x43C00000
map_gp img_dma/S_AXI_LITE 0x40400000
if {$full} {
    source [file join $script_dir add_dev_bd.tcl]
} else {
    wires img_dma/s2mm_introut ps/IRQ_F2P
}
assign_bd_address
make_bd_intf_pins_external [get_bd_intf_pins {ps/DDR ps/FIXED_IO}]
set_property name DDR [get_bd_intf_ports DDR_0]
set_property name FIXED_IO [get_bd_intf_ports FIXED_IO_0]
validate_bd_design
save_bd_design
set bd [get_files design_1.bd]
set wrappers [make_wrapper -files $bd -top]
add_files -norecurse $wrappers
set_property top design_1_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1
# Keep OOC concurrency low on Windows hosts with limited available commit memory.
launch_runs impl_1 -to_step write_bitstream -jobs 1
wait_on_run impl_1
if {![string match {*write_bitstream Complete!*} [get_property STATUS [get_runs impl_1]]]} {
    error "Implementation failed: [get_property STATUS [get_runs impl_1]]"
}
open_run impl_1
set paths [get_timing_paths -max_paths 1 -nworst 1]
if {![llength $paths] || [get_property SLACK $paths] < 0} {error "Setup timing failed"}
set paths [get_timing_paths -delay_type min -max_paths 1 -nworst 1]
if {![llength $paths] || [get_property SLACK $paths] < 0} {error "Hold timing failed"}
report_timing_summary -file [file join $run_dir timing.rpt]
report_utilization -hierarchical -file [file join $run_dir utilization.rpt]
report_drc -file [file join $run_dir drc.rpt]
write_debug_probes -force [file join $run_dir $project_name.ltx]
file copy -force [file join [get_property DIRECTORY [get_runs impl_1]] design_1_wrapper.bit] [file join $run_dir $project_name.bit]
write_hw_platform -fixed -force -include_bit -file [file join $run_dir $project_name.xsa]
puts "ANTBASE BUILD PASSED"
