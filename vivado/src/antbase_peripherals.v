`timescale 1ns / 1ps
// Portable controls. Electrical polarities and driver interface belong in board constraints/adapters.
module antbase_peripherals #(
    parameter integer DEBOUNCE_CYCLES=35714,
    parameter integer TRIGGER_DELAY=16,
    parameter integer TRIGGER_WIDTH=128,
    parameter integer PWM_SLOT=128,
    parameter integer MOTOR_HIGH=128, MOTOR_LOW=128, DIR_SETUP=192
)(
    input wire clk,rst_n,limit_in,sw_trigger,
    input wire [7:0] pwm_duty,
    input wire pwm_enable,alarm_enable,
    input wire motor_start,motor_dir,
    input wire [31:0] motor_period,
    input wire [15:0] motor_steps,
    output wire limit_active,trigger_left,trigger_right,trigger_done,
    output wire light_pwm,alarm_led,alarm_buzzer,
    output wire step_pul,step_dir,motor_busy
);
    debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) limit_filter (clk,rst_n,limit_in,limit_active);
    stereo_trigger #(.PULSE_W_CYCLES(TRIGGER_WIDTH),.DELAY_CYCLES(TRIGGER_DELAY)) exposure (
        clk,rst_n,limit_active,sw_trigger,trigger_left,trigger_right,trigger_done
    );
    pwm_light #(.TICKS_PER_SLOT(PWM_SLOT)) light (clk,rst_n,pwm_duty,pwm_enable,light_pwm);
    step_motor #(.PULSE_CYCLES(MOTOR_HIGH),.DIR_SETUP(DIR_SETUP),.MIN_LOW_CYCLES(MOTOR_LOW)) motor (
        clk,rst_n,motor_start,limit_active,motor_steps,motor_period,motor_dir,step_dir,step_pul,motor_busy
    );
    reg alarm;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) alarm<=0;
        else alarm<=alarm_enable;
    end
    assign alarm_led=alarm;
    assign alarm_buzzer=alarm;
endmodule
