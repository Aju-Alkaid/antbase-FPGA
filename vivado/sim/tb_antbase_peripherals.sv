`timescale 1ns / 1ps
module tb_antbase_peripherals;
    reg clk=0;
    always #5 clk=~clk;
    reg rst_n=0, limit_in=0, sw_trigger=0;
    reg [7:0] pwm_duty=0;
    reg pwm_enable=0,alarm_enable=0,motor_start=0,motor_dir=0;
    reg [31:0] motor_period=9;
    reg [15:0] motor_steps=3;
    wire limit_active,trigger_left,trigger_right,trigger_done;
    wire light_pwm,alarm_led,alarm_buzzer,step_pul,step_dir,motor_busy;
    antbase_peripherals #(.DEBOUNCE_CYCLES(4),.TRIGGER_DELAY(3),.TRIGGER_WIDTH(5),
        .PWM_SLOT(1),.MOTOR_HIGH(3),.MOTOR_LOW(3),.DIR_SETUP(4)) dut(.*);
    int cycle=0, step_edges=0, step_start, step_last;
    reg last_step=0, check_period=0;
    always @(negedge clk) begin
        cycle++;
        if (trigger_left!==trigger_right) $fatal(1,"Trigger skew");
        if (step_pul && !last_step) begin
            if (check_period && step_edges>0 && cycle-step_last!=9) $fatal(1,"Incorrect step period");
            step_edges++;
            step_last=cycle;
            step_start=cycle;
        end
        if (!step_pul && last_step && check_period && cycle-step_start!=3) $fatal(1,"Incorrect pulse width");
        last_step=step_pul;
    end
    task automatic ticks(input int number);
        repeat(number) begin @(posedge clk); #1; end
    endtask
    task automatic check_pwm(input int level,high_expected);
        int seen;
        pwm_enable=0;
        ticks(1);
        pwm_duty=8'(level);
        pwm_enable=1;
        seen=0;
        repeat(256) begin
            ticks(1);
            if (light_pwm) seen++;
        end
        if (seen!=high_expected) $fatal(1,"PWM %0d had %0d high periods",level,seen);
    endtask
    initial begin
        ticks(3);
        rst_n=1;
        sw_trigger=1;
        ticks(1);
        sw_trigger=0;
        ticks(2);
        if (trigger_left) $fatal(1,"Trigger started too early");
        repeat(5) begin
            ticks(1);
            if (!trigger_left || trigger_done) $fatal(1,"Incomplete trigger pulse");
        end
        ticks(1);
        if (trigger_left || !trigger_done) $fatal(1,"Trigger completion cycle");
        limit_in=1;
        ticks(2);
        limit_in=0;
        ticks(9);
        if (limit_active || trigger_left) $fatal(1,"Input bounce leaked");
        motor_dir=1;
        motor_start=1;
        check_period=1;
        ticks(1);
        motor_start=0;
        ticks(3);
        if (!step_dir || step_pul || !motor_busy) $fatal(1,"DIR setup violation");
        ticks(28);
        if (motor_busy || step_edges!=3) $fatal(1,"Step count %0d",step_edges);
        check_period=0;
        motor_steps=20;
        motor_start=1;
        ticks(1);
        motor_start=0;
        limit_in=1;
        ticks(6);
        if (!limit_active || !motor_busy) $fatal(1,"Limit qualification cycle");
        ticks(1);
        if (motor_busy || step_pul) $fatal(1,"Limit did not stop the motor");
        ticks(2);
        if (trigger_left) $fatal(1,"Qualified limit triggered too early");
        ticks(1);
        if (!trigger_left) $fatal(1,"Qualified limit did not trigger cameras");
        limit_in=0;
        ticks(3);
        if (!limit_active) $fatal(1,"Falling debounce failed");
        ticks(4);
        if (limit_active) $fatal(1,"Limit should clear");
        check_pwm(0,0);
        check_pwm(1,1);
        check_pwm(128,128);
        check_pwm(254,254);
        check_pwm(255,256);
        pwm_enable=0;
        alarm_enable=1;
        ticks(1);
        if (light_pwm || !alarm_led || !alarm_buzzer) $fatal(1,"Alarm or PWM disable failed");
        alarm_enable=0;
        ticks(1);
        if (alarm_led || alarm_buzzer) $fatal(1,"Alarm did not release");
        $display("TB_ANTBASE_PERIPHERALS_PASS");
        $finish;
    end
endmodule
