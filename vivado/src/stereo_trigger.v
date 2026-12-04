`timescale 1ns / 1ps
// Both requests are synchronous. The external request comes from debounce.
module stereo_trigger #(
    parameter integer PULSE_W_CYCLES = 128,
    parameter integer DELAY_CYCLES = 16
)(
    input wire clk, rst_n,
    input wire trig_ext_in, trig_sw_in,
    output wire trig_l_out, trig_r_out,
    output reg trig_done_pulse
);
    reg previous_external;
    reg pulse;
    localparam CW = $clog2(1 + (PULSE_W_CYCLES > DELAY_CYCLES ? PULSE_W_CYCLES : DELAY_CYCLES));
    reg [CW-1:0] remaining;
    assign trig_l_out = pulse;
    assign trig_r_out = pulse;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            previous_external <= 0;
            pulse <= 0;
            remaining <= 0;
            trig_done_pulse <= 0;
        end else begin
            previous_external <= trig_ext_in;
            trig_done_pulse <= 0;
            if (remaining > 1) begin
                remaining <= remaining - 1'b1;
            end else if (remaining == 1) begin
                if (pulse) begin
                    pulse <= 0;
                    remaining <= 0;
                    trig_done_pulse <= 1;
                end else begin
                    pulse <= 1;
                    remaining <= PULSE_W_CYCLES;
                end
            end else if (trig_sw_in || (trig_ext_in && !previous_external)) begin
                if (DELAY_CYCLES == 0) begin
                    pulse <= 1;
                    remaining <= PULSE_W_CYCLES;
                end else begin
                    remaining <= DELAY_CYCLES;
                end
            end
        end
    end
endmodule
