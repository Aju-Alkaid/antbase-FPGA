# Restore PS7 from the archived hardware handoff. Derived C_* entries are not configurable.
proc ps7_apply_repo_params {ps7 hwh_path} {
    set handle [open $hwh_path r]
    set hwh [read $handle]
    close $handle
    if {![regexp {<MODULE [^>]*MODTYPE="processing_system7"[^>]*>(.*?)</MODULE>} $hwh -> module]} {
        error "PS7 module not found in $hwh_path"
    }
    set config [dict create]
    set supported [list_property $ps7]
    foreach {match key value} [regexp -all -inline {<PARAMETER NAME="(PCW_[^\"]+)" VALUE="([^\"]*)"/>} $module] {
        if {[lsearch -exact $supported CONFIG.$key] != -1} {
            set value [string map {&lt; < &gt; > &quot; \" &apos; ' &amp; &} $value]
            if {![regexp {^PCW_(M_AXI_GP[01]|S_AXI_(HP[0-3]|GP[01]|ACP))_FREQMHZ$} $key] && $key ne "PCW_NUM_F2P_INTR_INPUTS"} {
                dict set config CONFIG.$key $value
            }
        }
    }
    if {[dict size $config] < 100} {error "Too few PS7 parameters restored"}
    foreach {key value} {PCW_USE_M_AXI_GP0 1 PCW_USE_S_AXI_HP0 1 PCW_IRQ_F2P_INTR 1 PCW_USE_FABRIC_INTERRUPT 1 PCW_EN_RST0_PORT 1} {
        if {[lsearch -exact $supported CONFIG.$key] == -1} {error "Missing PS7 option $key"}
        dict set config CONFIG.$key $value
    }
    set_property -dict $config $ps7
    foreach key {PCW_USE_M_AXI_GP0 PCW_USE_S_AXI_HP0 PCW_IRQ_F2P_INTR PCW_IRQ_F2P_MODE PCW_EN_RST0_PORT PCW_FPGA_FCLK0_ENABLE PCW_FPGA0_PERIPHERAL_FREQMHZ PCW_CRYSTAL_PERIPHERAL_FREQMHZ PCW_DDR_RAM_HIGHADDR} {
        set expected [dict get $config CONFIG.$key]
        set actual [get_property CONFIG.$key $ps7]
        if {$actual ne $expected} {error "PS7 $key mismatch ($actual vs $expected)"}
    }
}
