`timescale 1ns / 1ps

// Single-clock RGB888 raster to a gray8 raster.
module antbase_preprocess #(
    parameter integer WIDTH = 320,
    parameter integer HEIGHT = 240,
    parameter integer ROW_RADIUS = 2,
    parameter MAP_FILE = ""
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [23:0] s_rgb,
    input  wire        s_valid,
    output wire        s_ready,
    input  wire        s_sof,
    input  wire        s_eol,
    output reg  [7:0]  m_gray,
    output reg         m_valid,
    input  wire        m_ready,
    output reg         m_sof,
    output reg         m_eol,
    output reg         frame_error
);
    localparam integer X_BITS = WIDTH > 1 ? $clog2(WIDTH) : 1;
    localparam integer Y_COUNT_BITS = $clog2(HEIGHT + 1);
    localparam integer PIXELS = WIDTH * HEIGHT;
    localparam integer ADDR_BITS = PIXELS > 1 ? $clog2(PIXELS) : 1;
    localparam integer MAP_ROW_BITS = ROW_RADIUS > 0 ? $clog2(2 * ROW_RADIUS + 1) : 1;
    localparam integer MAP_BITS = MAP_ROW_BITS + X_BITS + 8;
    localparam integer RADIUS = MAP_FILE == "" ? 0 : ROW_RADIUS;
    localparam integer FILTER_ROWS = 2 * RADIUS + 1;
    localparam integer BANK_BITS = FILTER_ROWS > 1 ? $clog2(FILTER_ROWS) : 1;
    localparam [X_BITS-1:0] LAST_X = WIDTH - 1;
    localparam [X_BITS-1:0] SECOND_X = WIDTH > 1 ? 1 : 0;
    localparam [Y_COUNT_BITS-1:0] LAST_Y = HEIGHT - 1;
    localparam [BANK_BITS-1:0] FIRST_BANK = RADIUS == 0 ? 0 : FILTER_ROWS - RADIUS;

    localparam [2:0] S_SCHEDULE = 0, S_CAPTURE = 1, S_G_PRIME = 2,
                     S_G_LOAD = 3, S_G_RUN = 4, S_REMAP = 5;
    reg [2:0] state;
    reg [Y_COUNT_BITS-1:0] captured_rows, filtered_rows, output_y;
    reg [X_BITS-1:0] input_x, gauss_x, issue_x;
    reg [1:0] input_bank, gauss_bank;
    reg [BANK_BITS-1:0] filter_bank, output_first_bank;
    reg [ADDR_BITS-1:0] map_addr;
    reg all_issued;

    function [1:0] next_gray_bank(input [1:0] bank);
        next_gray_bank = bank == 2 ? 0 : bank + 1'b1;
    endfunction

    function [BANK_BITS-1:0] next_filter_bank(input [BANK_BITS-1:0] bank);
        next_filter_bank = bank == FILTER_ROWS - 1 ? 0 : bank + 1'b1;
    endfunction

    assign s_ready = rst_n && state == S_CAPTURE;
    wire capture = s_ready && s_valid;
    wire first_input = captured_rows == 0 && input_x == 0;
    wire input_bad = (s_sof != first_input) || (s_eol != (input_x == LAST_X));
    // Full-range BT.601 rounded once from Q14. The coefficients sum to 16384.
    wire [21:0] gray_sum = 14'd4899 * s_rgb[23:16] + 14'd9617 * s_rgb[15:8]
                         + 14'd1868 * s_rgb[7:0] + 22'd8192;
    wire [7:0] input_gray = gray_sum[21:14];

    wire gauss_write = rst_n && state == S_G_RUN;
    wire gray_read = rst_n && (state == S_G_PRIME || state == S_G_LOAD || gauss_write);
    localparam [X_BITS-1:0] LAST_X_MINUS_ONE = WIDTH > 1 ? WIDTH - 2 : 0;
    wire [X_BITS-1:0] gray_read_x = state == S_G_PRIME ? 0 :
                                   state == S_G_LOAD ? SECOND_X :
                                   gauss_x >= LAST_X_MINUS_ONE ? LAST_X : gauss_x + 2'd2;
    wire [1:0] top_bank = filtered_rows == 0 ? gauss_bank :
                          gauss_bank == 0 ? 2 : gauss_bank - 1'b1;
    wire [1:0] bottom_bank = filtered_rows == LAST_Y ? gauss_bank : next_gray_bank(gauss_bank);
    wire [7:0] gray_q [0:2];
    genvar line;
    generate for (line = 0; line < 3; line = line + 1) begin : g_gray
        reg [7:0] pixels [0:WIDTH-1];
        reg [7:0] q;
        always @(posedge clk) begin
            if (capture && input_bank == line)
                pixels[input_x] <= input_gray;
            if (gray_read)
                q <= pixels[gray_read_x];
        end
        assign gray_q[line] = q;
    end endgenerate

    wire [7:0] top_right = gray_q[top_bank];
    wire [7:0] mid_right = gray_q[gauss_bank];
    wire [7:0] bot_right = gray_q[bottom_bank];
    reg [7:0] top_left, top_mid, mid_left, mid_mid, bot_left, bot_mid;
    always @(posedge clk) begin
        if (state == S_G_LOAD || gauss_write) begin
            top_left <= state == S_G_LOAD ? top_right : top_mid;
            mid_left <= state == S_G_LOAD ? mid_right : mid_mid;
            bot_left <= state == S_G_LOAD ? bot_right : bot_mid;
            top_mid <= top_right;
            mid_mid <= mid_right;
            bot_mid <= bot_right;
        end
    end

    // Normalized discrete Gaussian for sigma=0.8, quantized to Q12.
    wire [9:0] corners = {2'b0, top_left} + top_right + bot_left + bot_right;
    wire [9:0] edges = {2'b0, top_mid} + mid_left + mid_right + bot_mid;
    wire [19:0] gauss_sum = 8'd234 * corners + 9'd511 * edges
                          + 11'd1116 * mid_mid + 20'd2048;
    wire [7:0] filtered_gray = gauss_sum[19:12];

    wire advance = rst_n && state == S_REMAP && (!m_valid || m_ready);
    wire launch = advance && !all_issued;
    wire [MAP_BITS-1:0] map_word;
    reg map_valid;
    reg [X_BITS-1:0] lookup_x;
    generate if (MAP_FILE != "") begin : g_map
        (* rom_style = "block" *) reg [MAP_BITS-1:0] rom [0:PIXELS-1];
        reg [MAP_BITS-1:0] q;
        initial $readmemh(MAP_FILE, rom);
        always @(posedge clk)
            if (launch) q <= rom[map_addr];
        assign map_word = q;
    end else begin : g_identity
        assign map_word = {MAP_BITS{1'b0}};
    end endgenerate

    // The ROM stores an absolute column and a row offset biased by RADIUS.
    localparam integer ROW_SUM_BITS = $clog2(HEIGHT + 2 * ROW_RADIUS + 2);
    localparam [BANK_BITS-1:0] CENTER_OFFSET = RADIUS;
    wire [MAP_ROW_BITS-1:0] rom_row = map_word[MAP_BITS-1:8+X_BITS];
    wire [X_BITS-1:0] rom_x = map_word[8+:X_BITS];
    wire [3:0] rom_fy = map_word[7:4];
    wire [3:0] rom_fx = map_word[3:0];
    wire [ROW_SUM_BITS-1:0] biased_y = output_y + rom_row;
    wire bad_map = MAP_FILE != "" &&
                   (rom_row > 2 * RADIUS || biased_y < RADIUS || biased_y > LAST_Y + RADIUS ||
                    rom_x > LAST_X || (rom_x == LAST_X && rom_fx != 0) ||
                    (rom_fy != 0 && (rom_row == 2 * RADIUS || biased_y == LAST_Y + RADIUS)));
    wire identity_tap = MAP_FILE == "" || bad_map;
    wire [BANK_BITS-1:0] row_offset = identity_tap ? CENTER_OFFSET : rom_row;
    wire [BANK_BITS:0] bank_sum = {1'b0, output_first_bank} + row_offset;
    wire [BANK_BITS-1:0] bank0 = bank_sum >= FILTER_ROWS ? bank_sum - FILTER_ROWS : bank_sum;
    wire [X_BITS-1:0] x0 = identity_tap ? lookup_x : rom_x;
    wire [3:0] fx = identity_tap ? 4'd0 : rom_fx;
    wire [3:0] fy = identity_tap ? 4'd0 : rom_fy;
    wire [X_BITS-1:0] x1 = fx == 0 ? x0 : x0 + 1'b1;
    wire [BANK_BITS-1:0] bank1 = fy == 0 ? bank0 : next_filter_bank(bank0);
    wire fetch_taps = advance && map_valid;

    wire [X_BITS-1:0] cache_a_x = gauss_write ? gauss_x : x0;
    wire [7:0] cache_a [0:FILTER_ROWS-1];
    wire [7:0] cache_b [0:FILTER_ROWS-1];
    generate for (line = 0; line < FILTER_ROWS; line = line + 1) begin : g_filtered
        reg [7:0] pixels [0:WIDTH-1];
        reg [7:0] a, b;
        always @(posedge clk) begin
            if (gauss_write && filter_bank == line)
                pixels[cache_a_x] <= filtered_gray;
            else if (fetch_taps)
                a <= pixels[cache_a_x];
            if (fetch_taps)
                b <= pixels[x1];
        end
        assign cache_a[line] = a;
        assign cache_b[line] = b;
    end endgenerate

    // One clock enable holds the ROM, taps, interpolation and output under stall.
    reg taps_valid, h_valid;
    reg taps_sof, taps_eol, h_sof, h_eol;
    reg [BANK_BITS-1:0] taps_bank0, taps_bank1;
    reg [3:0] taps_fx, taps_fy, h_fy;
    reg [11:0] h_top, h_bottom;
    wire [4:0] inv_fx = 5'd16 - {1'b0, taps_fx};
    wire [4:0] inv_fy = 5'd16 - {1'b0, h_fy};
    wire [15:0] interp = inv_fy * h_top + h_fy * h_bottom + 16'd128;
    always @(posedge clk) begin
        if (!rst_n) begin
            map_valid <= 0;
            taps_valid <= 0;
            h_valid <= 0;
            m_valid <= 0;
            m_gray <= 0;
            m_sof <= 0;
            m_eol <= 0;
        end else if (advance) begin
            map_valid <= launch;
            if (launch)
                lookup_x <= issue_x;
            taps_valid <= map_valid;
            if (map_valid) begin
                taps_bank0 <= bank0;
                taps_bank1 <= bank1;
                taps_fx <= fx;
                taps_fy <= fy;
                taps_sof <= output_y == 0 && lookup_x == 0;
                taps_eol <= lookup_x == LAST_X;
            end
            h_valid <= taps_valid;
            if (taps_valid) begin
                h_top <= inv_fx * cache_a[taps_bank0] + taps_fx * cache_b[taps_bank0];
                h_bottom <= inv_fx * cache_a[taps_bank1] + taps_fx * cache_b[taps_bank1];
                h_fy <= taps_fy;
                h_sof <= taps_sof;
                h_eol <= taps_eol;
            end
            m_valid <= h_valid;
            if (h_valid) begin
                m_gray <= interp[15:8];
                m_sof <= h_sof;
                m_eol <= h_eol;
            end
        end
    end

    // Prioritize output before advancing the rolling filtered rows. At output
    // row y, the cache still holds all in-frame rows from y-RADIUS to y+RADIUS.
    always @(posedge clk) begin
        if (!rst_n) begin
            state <= S_SCHEDULE;
            captured_rows <= 0;
            filtered_rows <= 0;
            output_y <= 0;
            input_x <= 0;
            gauss_x <= 0;
            issue_x <= 0;
            input_bank <= 0;
            gauss_bank <= 0;
            filter_bank <= 0;
            output_first_bank <= FIRST_BANK;
            map_addr <= 0;
            all_issued <= 0;
            frame_error <= 0;
        end else begin
            if (capture && (first_input || input_bad))
                frame_error <= input_bad;
            if (fetch_taps && bad_map)
                frame_error <= 1;

            case (state)
                S_SCHEDULE: begin
                    if (filtered_rows == HEIGHT || filtered_rows > output_y + RADIUS)
                        state <= S_REMAP;
                    else if (captured_rows == HEIGHT || captured_rows > filtered_rows + 1)
                        state <= S_G_PRIME;
                    else
                        state <= S_CAPTURE;
                end
                S_CAPTURE: if (capture) begin
                    if (input_x == LAST_X) begin
                        input_x <= 0;
                        input_bank <= next_gray_bank(input_bank);
                        captured_rows <= captured_rows + 1'b1;
                        state <= S_SCHEDULE;
                    end else begin
                        input_x <= input_x + 1'b1;
                    end
                end
                S_G_PRIME: state <= S_G_LOAD;
                S_G_LOAD: state <= S_G_RUN;
                S_G_RUN: begin
                    if (gauss_x == LAST_X) begin
                        gauss_x <= 0;
                        gauss_bank <= next_gray_bank(gauss_bank);
                        filter_bank <= next_filter_bank(filter_bank);
                        filtered_rows <= filtered_rows + 1'b1;
                        state <= S_SCHEDULE;
                    end else begin
                        gauss_x <= gauss_x + 1'b1;
                    end
                end
                S_REMAP: begin
                    if (launch) begin
                        if (issue_x == LAST_X)
                            all_issued <= 1;
                        else
                            issue_x <= issue_x + 1'b1;
                        if (issue_x != LAST_X || output_y != LAST_Y)
                            map_addr <= map_addr + 1'b1;
                    end
                    if (m_valid && m_ready && m_eol) begin
                        state <= S_SCHEDULE;
                        issue_x <= 0;
                        all_issued <= 0;
                        if (output_y == LAST_Y) begin
                            captured_rows <= 0;
                            filtered_rows <= 0;
                            output_y <= 0;
                            input_bank <= 0;
                            gauss_bank <= 0;
                            filter_bank <= 0;
                            output_first_bank <= FIRST_BANK;
                            map_addr <= 0;
                        end else begin
                            output_y <= output_y + 1'b1;
                            output_first_bank <= next_filter_bank(output_first_bank);
                        end
                    end
                end
                default: state <= S_SCHEDULE;
            endcase
        end
    end
endmodule
