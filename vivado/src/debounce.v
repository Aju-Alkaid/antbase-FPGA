`timescale 1ns / 1ps
// Qualify both edges after N consecutive samples. sig_in is asynchronous.
module debounce #(
    parameter integer DEBOUNCE_CYCLES = 12
)(
    input wire clk,
    input wire rst_n,
    input wire sig_in,
    output reg sig_out
);
    localparam COUNTER_WIDTH = DEBOUNCE_CYCLES <= 1 ? 1 : $clog2(DEBOUNCE_CYCLES);
    (* ASYNC_REG = "TRUE" *) reg [1:0] sync;
    reg [COUNTER_WIDTH-1:0] counter;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync <= 0;
            counter <= 0;
            sig_out <= 0;
        end else begin
            sync <= {sync[0], sig_in};
            if (sync[1] == sig_out) begin
                counter <= 0;
            end else if (counter == DEBOUNCE_CYCLES - 1) begin
                sig_out <= sync[1];
                counter <= 0;
            end else begin
                counter <= counter + 1'b1;
            end
        end
    end
endmodule
