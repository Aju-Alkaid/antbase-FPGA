`timescale 1ns / 1ps
// Portable stereo accelerator. Sensor transports and pin assignments sit outside this boundary.
module antbase_stereo_pipe #(
    parameter integer WIDTH=320, HEIGHT=240,
    parameter integer ASYNC_INPUTS=1,
    parameter LEFT_MAP="", RIGHT_MAP="",
    parameter integer ROW_RADIUS=2,
    parameter integer X_BITS=(WIDTH<=1)?1:$clog2(WIDTH),
    parameter integer Y_BITS=(HEIGHT<=1)?1:$clog2(HEIGHT)
)(
    input wire clk, rst_n, left_clk, right_clk,
    input wire [23:0] left_rgb, right_rgb,
    input wire left_valid, left_sof, left_eol, right_valid, right_sof, right_eol,
    output wire left_ready, right_ready,
    input wire [8:0] alpha,
    output reg frame_error,
    output reg [31:0] m_axis_tdata,
    output wire [3:0] m_axis_tkeep,
    output wire m_axis_tvalid, m_axis_tlast,
    input wire m_axis_tready
);
    wire [25:0] left_word, right_word;
    wire lv, lr, rv, rr;
    generate if (ASYNC_INPUTS != 0) begin : cameras
        camera_fifo left_fifo (left_clk,clk,rst_n,{left_sof,left_eol,left_rgb},left_valid,left_ready,left_word,lv,lr);
        camera_fifo right_fifo (right_clk,clk,rst_n,{right_sof,right_eol,right_rgb},right_valid,right_ready,right_word,rv,rr);
    end else begin : synchronous_cameras
        assign left_word={left_sof,left_eol,left_rgb};
        assign right_word={right_sof,right_eol,right_rgb};
        assign lv=left_valid;
        assign rv=right_valid;
        assign left_ready=lr;
        assign right_ready=rr;
    end endgenerate

    wire [7:0] left_gray, right_gray;
    wire lg_valid, rg_valid, lg_sof, rg_sof, lg_eol, rg_eol, left_error, right_error;
    wire pair_ready;
    wire markers_match=(lg_sof == rg_sof) && (lg_eol == rg_eol);
    wire pair_valid=lg_valid && rg_valid && markers_match && !frame_error;
    wire left_pop=pair_ready && rg_valid && markers_match && !frame_error;
    wire right_pop=pair_ready && lg_valid && markers_match && !frame_error;
    always @(posedge clk) begin
        if (!rst_n)
            frame_error <= 0;
        else if (left_error || right_error || (lg_valid && rg_valid && !markers_match))
            frame_error <= 1;
    end
    antbase_preprocess #(.WIDTH(WIDTH),.HEIGHT(HEIGHT),.ROW_RADIUS(ROW_RADIUS),.MAP_FILE(LEFT_MAP)) left_pre (
        .clk(clk),.rst_n(rst_n),.s_rgb(left_word[23:0]),.s_valid(lv),.s_sof(left_word[25]),.s_eol(left_word[24]),.s_ready(lr),
        .m_gray(left_gray),.m_valid(lg_valid),.m_sof(lg_sof),.m_eol(lg_eol),.m_ready(left_pop),.frame_error(left_error)
    );
    antbase_preprocess #(.WIDTH(WIDTH),.HEIGHT(HEIGHT),.ROW_RADIUS(ROW_RADIUS),.MAP_FILE(RIGHT_MAP)) right_pre (
        .clk(clk),.rst_n(rst_n),.s_rgb(right_word[23:0]),.s_valid(rv),.s_sof(right_word[25]),.s_eol(right_word[24]),.s_ready(rr),
        .m_gray(right_gray),.m_valid(rg_valid),.m_sof(rg_sof),.m_eol(rg_eol),.m_ready(right_pop),.frame_error(right_error)
    );
    wire [63:0] costs;
    wire [7:0] invalid_lanes;
    wire [X_BITS-1:0] x;
    wire [Y_BITS-1:0] y;
    wire cost_valid, cost_ready, cost_eol;
    ad_census #(.IMG_WIDTH(WIDTH),.IMG_HEIGHT(HEIGHT)) census (
        .clk(clk),.rst_n(rst_n),.cfg_alpha(alpha),.s_left_gray(left_gray),.s_right_gray(right_gray),
        .s_valid(pair_valid),.s_ready(pair_ready),.s_sof(lg_sof),.s_eol(lg_eol),
        .m_valid(cost_valid),.m_ready(cost_ready),.m_cost(costs),.m_invalid(invalid_lanes),
        .m_x(x),.m_y(y),.m_eol(cost_eol),.m_disp_base(),.m_sof(),.m_last_group()
    );
    // Per group: invalid mask word, disparity lanes 0..3, disparity lanes 4..7.
    reg [1:0] word_index;
    always @(posedge clk) begin
        if (!rst_n) word_index<=0;
        else if (m_axis_tvalid && m_axis_tready) begin
            if (word_index==2) word_index<=0;
            else word_index<=word_index+1'b1;
        end
    end
    always @* begin
        case (word_index)
            0: m_axis_tdata={24'd0,invalid_lanes};
            1: m_axis_tdata=costs[31:0];
            default: m_axis_tdata=costs[63:32];
        endcase
    end
    assign m_axis_tvalid=cost_valid && rst_n;
    assign m_axis_tkeep=4'hf;
    assign m_axis_tlast=m_axis_tvalid && (word_index==2) && cost_eol && (y==HEIGHT-1);
    assign cost_ready=(word_index==2) && m_axis_tready;
endmodule
