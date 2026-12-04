`timescale 1ns / 1ps
module ad_census #(
    parameter integer IMG_WIDTH = 320,
    parameter integer IMG_HEIGHT = 240,
    parameter integer X_BITS = (IMG_WIDTH <= 1) ? 1 : $clog2(IMG_WIDTH),
    parameter integer Y_BITS = (IMG_HEIGHT <= 1) ? 1 : $clog2(IMG_HEIGHT)
) (
    input wire clk, rst_n,
    input wire [8:0] cfg_alpha,
    input wire [7:0] s_left_gray, s_right_gray,
    input wire s_valid,
    output wire s_ready,
    input wire s_sof, s_eol,
    output reg m_valid,
    input wire m_ready,
    output reg [X_BITS-1:0] m_x,
    output reg [Y_BITS-1:0] m_y,
    output reg [7:0] m_disp_base,
    output wire [63:0] m_cost,
    output reg [7:0] m_invalid,
    output reg m_sof, m_eol, m_last_group
);
    localparam [X_BITS-1:0] LAST_X = IMG_WIDTH - 1;
    localparam [Y_BITS-1:0] LAST_Y = IMG_HEIGHT - 1;
    localparam [4:0] LAST_GROUP = 5'd16;
    localparam [1:0] RECEIVE = 2'd0, RIGHT_EDGE = 2'd1, BOTTOM_EDGE = 2'd2;

    reg [1:0] state;
    reg in_frame;
    reg [X_BITS-1:0] recv_x, bottom_x;
    reg [Y_BITS-1:0] recv_y;
    reg [8:0] frame_alpha;
    reg rd_pending;
    reg [X_BITS-1:0] rd_x;
    reg [Y_BITS-1:0] rd_y;
    reg [15:0] rd_gray;
    reg [15:0] rd_even, rd_odd;
    (* ram_style = "block" *) reg [15:0] line_even [0:IMG_WIDTH-1];
    (* ram_style = "block" *) reg [15:0] line_odd [0:IMG_WIDTH-1];

    reg [15:0] top_old, top_prev, mid_old, mid_prev, bot_old, bot_prev;
    reg groups_active;
    reg [4:0] group_index;
    reg [X_BITS-1:0] pixel_x;
    reg [Y_BITS-1:0] pixel_y;
    reg [15:0] pixel_gray, pixel_census;
    reg pixel_interior;

    assign s_ready = rst_n && (state == RECEIVE) && !rd_pending && !groups_active;
    wire input_fire = s_valid && s_ready;
    wire [X_BITS-1:0] input_x = s_sof ? {X_BITS{1'b0}} : recv_x;
    wire [Y_BITS-1:0] input_y = s_sof ? {Y_BITS{1'b0}} : recv_y;
    wire take_input = input_fire && (s_sof || in_frame) && (s_eol == (input_x == LAST_X));

    // Read both row banks before overwriting the row of the same parity.
    always @(posedge clk) begin
        if (take_input) begin
            rd_even <= line_even[input_x];
            rd_odd <= line_odd[input_x];
        end
        if (rst_n && rd_pending && !rd_y[0])
            line_even[rd_x] <= rd_gray;
        if (rst_n && rd_pending && rd_y[0])
            line_odd[rd_x] <= rd_gray;
    end

    wire [15:0] top_new = rd_y[0] ? rd_odd : rd_even;
    wire [15:0] mid_new = rd_y[0] ? rd_even : rd_odd;
    wire [15:0] bot_new = rd_gray;
    wire window_pixel = rd_pending && (rd_x != 0) && (rd_y != 0);
    wire padding_pixel = !groups_active && (state != RECEIVE);
    wire [X_BITS-1:0] window_x = rd_x - 1'b1;
    wire [Y_BITS-1:0] window_y = rd_y - 1'b1;

    always @(posedge clk) begin
        if (!rst_n) begin
            state <= RECEIVE;
            in_frame <= 1'b0;
            recv_x <= 0;
            recv_y <= 0;
            bottom_x <= 0;
            frame_alpha <= 9'd128;
            rd_pending <= 1'b0;
        end else begin
            rd_pending <= take_input;
            if (input_fire) begin
                if (take_input) begin
                    rd_x <= input_x;
                    rd_y <= input_y;
                    rd_gray <= {s_right_gray, s_left_gray};
                    if (s_sof)
                        frame_alpha <= (cfg_alpha > 9'd256) ? 9'd256 : cfg_alpha;
                    in_frame <= (input_x != LAST_X) || (input_y != LAST_Y);
                    recv_x <= (input_x == LAST_X) ? {X_BITS{1'b0}} : input_x + 1'b1;
                    if (input_x == LAST_X)
                        recv_y <= (input_y == LAST_Y) ? {Y_BITS{1'b0}} : input_y + 1'b1;
                    else
                        recv_y <= input_y;
                end else begin
                    in_frame <= 1'b0;
                    recv_x <= 0;
                    recv_y <= 0;
                end
            end
            if (rd_pending && (rd_x == LAST_X)) begin
                if (rd_y != 0)
                    state <= RIGHT_EDGE;
                else if (rd_y == LAST_Y)
                    state <= BOTTOM_EDGE;
            end
            if (padding_pixel) begin
                if (state == RIGHT_EDGE)
                    state <= (rd_y == LAST_Y) ? BOTTOM_EDGE : RECEIVE;
                else if (bottom_x == LAST_X) begin
                    state <= RECEIVE;
                    bottom_x <= 0;
                end else
                    bottom_x <= bottom_x + 1'b1;
            end
        end
    end

    // Bit 0 to bit 7 follow row order, skipping the center.
    function [7:0] census_code;
        input [7:0] tl, tc, tr, ml, mc, mr, bl, bc, br;
        begin
            census_code = {br > mc, bc > mc, bl > mc, mr > mc,
                           ml > mc, tr > mc, tc > mc, tl > mc};
        end
    endfunction

    wire advance = !m_valid || m_ready;
    wire finish_pixel = advance && groups_active && (group_index == LAST_GROUP);
    always @(posedge clk) begin
        if (!rst_n) begin
            groups_active <= 1'b0;
            group_index <= 0;
        end else begin
            if (rd_pending) begin
                top_old <= top_prev;
                top_prev <= top_new;
                mid_old <= mid_prev;
                mid_prev <= mid_new;
                bot_old <= bot_prev;
                bot_prev <= bot_new;
            end
            if (window_pixel || padding_pixel) begin
                groups_active <= 1'b1;
                group_index <= 0;
                pixel_x <= (state == RIGHT_EDGE) ? LAST_X :
                           (state == BOTTOM_EDGE) ? bottom_x : window_x;
                pixel_y <= (state == BOTTOM_EDGE) ? LAST_Y : window_y;
                pixel_interior <= window_pixel && (window_x != 0) && (window_y != 0);
                pixel_gray <= mid_prev;
                pixel_census[7:0] <= census_code(
                    top_old[7:0], top_prev[7:0], top_new[7:0],
                    mid_old[7:0], mid_prev[7:0], mid_new[7:0],
                    bot_old[7:0], bot_prev[7:0], bot_new[7:0]);
                pixel_census[15:8] <= census_code(
                    top_old[15:8], top_prev[15:8], top_new[15:8],
                    mid_old[15:8], mid_prev[15:8], mid_new[15:8],
                    bot_old[15:8], bot_prev[15:8], bot_new[15:8]);
            end else if (finish_pixel) begin
                groups_active <= 1'b0;
            end else if (advance && groups_active) begin
                group_index <= group_index + 1'b1;
            end
        end
    end

    // Read d=128 before writing the current sample to the same slot.
    wire [6:0] history_column = pixel_x;
    wire [2:0] phase = history_column[2:0];
    wire [3:0] write_slot = history_column[6:3];
    wire [127:0] bank_words;
    genvar bank;
    generate for (bank = 0; bank < 8; bank = bank + 1) begin : history_banks
        localparam [2:0] BANK_PHASE = bank;
        (* ram_style = "distributed" *) reg [15:0] history [0:15];
        wire borrow = BANK_PHASE > phase;
        wire [3:0] read_slot = write_slot - group_index[3:0] - {3'b0, borrow};
        assign bank_words[((8-bank)%8)*16 +: 16] = history[read_slot];
        always @(posedge clk) begin
            if (rst_n && finish_pixel && pixel_interior && (phase == BANK_PHASE))
                history[write_slot] <= {pixel_census[15:8], pixel_gray[15:8]};
        end
    end endgenerate
    wire [2:0] rotation = 3'd0 - phase;
    wire [255:0] rotated_banks = {bank_words, bank_words} >> {rotation, 4'b0};

    function [3:0] popcount8;
        input [7:0] bits;
        reg [1:0] pair0, pair1, pair2, pair3;
        reg [2:0] low, high;
        begin
            pair0 = {1'b0, bits[0]} + {1'b0, bits[1]};
            pair1 = {1'b0, bits[2]} + {1'b0, bits[3]};
            pair2 = {1'b0, bits[4]} + {1'b0, bits[5]};
            pair3 = {1'b0, bits[6]} + {1'b0, bits[7]};
            low = {1'b0, pair0} + {1'b0, pair1};
            high = {1'b0, pair2} + {1'b0, pair3};
            popcount8 = {1'b0, low} + {1'b0, high};
        end
    endfunction

    reg cost_valid;
    reg [X_BITS-1:0] cost_x;
    reg [Y_BITS-1:0] cost_y;
    reg [7:0] cost_base;
    reg [8:0] cost_alpha, cost_ad_weight;
    wire [7:0] cost_invalid;
    genvar lane;
    generate for (lane = 0; lane < 8; lane = lane + 1) begin : cost_lanes
        localparam [2:0] LANE = lane;
        wire [7:0] disparity = {group_index, LANE};
        wire [15:0] right_sample = (disparity == 0) ?
              {pixel_census[15:8], pixel_gray[15:8]} : rotated_banks[lane*16 +: 16];
        wire [7:0] left_gray = pixel_gray[7:0];
        wire [7:0] right_gray = right_sample[7:0];
        reg invalid_lane;
        reg [7:0] ad;
        reg [3:0] hamming;
        wire [15:0] weighted = ad * cost_ad_weight + hamming * cost_alpha;
        reg [7:0] result;
        assign cost_invalid[lane] = invalid_lane;
        assign m_cost[lane*8 +: 8] = result;

        always @(posedge clk) begin
            if (!rst_n) begin
                result <= 0;
            end else if (advance) begin
                if (groups_active) begin
                    invalid_lane <= !pixel_interior || (disparity > 8'd128) || (disparity >= pixel_x);
                    ad <= (left_gray >= right_gray) ? left_gray - right_gray : right_gray - left_gray;
                    hamming <= popcount8(pixel_census[7:0] ^ right_sample[15:8]);
                end
                if (cost_valid)
                    result <= invalid_lane ? 8'd0 : weighted[15:8];
            end
        end
    end endgenerate

    // A stalled output freezes all stages and sidebands.
    always @(posedge clk) begin
        if (!rst_n) begin
            cost_valid <= 1'b0;
            m_valid <= 1'b0;
            m_x <= 0;
            m_y <= 0;
            m_disp_base <= 0;
            m_invalid <= 0;
            m_sof <= 0;
            m_eol <= 0;
            m_last_group <= 0;
        end else if (advance) begin
            cost_valid <= groups_active;
            if (groups_active) begin
                cost_x <= pixel_x;
                cost_y <= pixel_y;
                cost_base <= {group_index, 3'b0};
                cost_alpha <= frame_alpha;
                cost_ad_weight <= 9'd256 - frame_alpha;
            end
            m_valid <= cost_valid;
            if (cost_valid) begin
                m_x <= cost_x;
                m_y <= cost_y;
                m_disp_base <= cost_base;
                m_invalid <= cost_invalid;
                m_sof <= (cost_x == 0) && (cost_y == 0) && (cost_base == 0);
                m_eol <= (cost_x == LAST_X) && (cost_base == 8'd128);
                m_last_group <= (cost_base == 8'd128);
            end
        end
    end
endmodule
