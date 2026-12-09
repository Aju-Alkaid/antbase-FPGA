`timescale 1ns/1ps
// Run with the delivered proc_sys_reset functional netlist from a completed build.
module tb_reset_release;
    reg clk = 0;
    always #14 clk = ~clk;
    reg external_reset_n = 0;
    wire interconnect_reset_n, peripheral_reset_n;
    design_1_rst_0 dut (
        .slowest_sync_clk(clk), .ext_reset_in(external_reset_n),
        .aux_reset_in(1'b1), .mb_debug_sys_rst(1'b0), .dcm_locked(1'b1),
        .mb_reset(), .bus_struct_reset(), .peripheral_reset(),
        .interconnect_aresetn(interconnect_reset_n),
        .peripheral_aresetn(peripheral_reset_n)
    );
    task automatic check_reset(input logic released);
        if ({interconnect_reset_n, peripheral_reset_n} !== {2{released}})
            $fatal(1, "Reset state unexpected: interconnect=%b peripheral=%b expected=%b",
                   interconnect_reset_n, peripheral_reset_n, released);
    endtask
    initial begin
        repeat (100) @(negedge clk);
        check_reset(0);
        external_reset_n = 1;
        repeat (400) @(negedge clk);
        check_reset(1);
        external_reset_n = 0;
        repeat (100) @(negedge clk);
        check_reset(0);
        external_reset_n = 1;
        repeat (400) @(negedge clk);
        check_reset(1);
        $display("TB_RESET_RELEASE_PASS asserted_released_asserted_released");
        $finish;
    end
endmodule
