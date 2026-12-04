`timescale 1ns / 1ps
// AXI-stream camera adaptation boundary: a pixel carries RGB, SOF and EOL.
// ready must be propagated to the producer or a frame store in the camera adapter.
module camera_fifo #(
    parameter integer DEPTH = 512
)(
    input wire source_clk, clk, rst_n,
    input wire [25:0] source_data,
    input wire source_valid,
    output wire source_ready,
    output wire [25:0] data,
    output wire valid,
    input wire ready
);
    reg [2:0] source_reset = 3'b111;
    (* ASYNC_REG = "TRUE" *) reg [1:0] reset_sync = 2'b11;
    always @(posedge source_clk) begin
        reset_sync <= {reset_sync[0], !rst_n};
        source_reset <= {source_reset[1:0], reset_sync[1]} | {3{reset_sync[1]}};
    end
    wire full, empty, wr_busy, rd_busy, fifo_valid;
    assign source_ready = !full && !wr_busy && !source_reset[2];
    assign valid = !empty && fifo_valid && !rd_busy && rst_n;
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_WRITE_DEPTH(DEPTH),
        .WRITE_DATA_WIDTH(26), .READ_DATA_WIDTH(26),
        .WR_DATA_COUNT_WIDTH($clog2(DEPTH)+1), .RD_DATA_COUNT_WIDTH($clog2(DEPTH)+1),
        .CDC_SYNC_STAGES(2), .READ_MODE("fwft"), .FIFO_READ_LATENCY(0),
        .PROG_FULL_THRESH(DEPTH-16), .PROG_EMPTY_THRESH(16),
        .USE_ADV_FEATURES("1000")
    ) fifo (
        .rst(source_reset[2]), .wr_clk(source_clk), .rd_clk(clk),
        .din(source_data), .wr_en(source_valid && source_ready),
        .rd_en(valid && ready), .full(full), .empty(empty), .data_valid(fifo_valid),
        .dout(data), .wr_rst_busy(wr_busy), .rd_rst_busy(rd_busy),
        .sleep(1'b0), .injectsbiterr(1'b0), .injectdbiterr(1'b0)
    );
endmodule
