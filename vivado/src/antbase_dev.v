`timescale 1ns / 1ps
// Board development harness. Synthetic RGB allows exercising the complete cost DMA path
// on a board with no assigned camera pins. Replace this source with sensor adapters as needed.
module antbase_dev #(
    parameter integer WIDTH=320, HEIGHT=240,
    parameter integer X_BITS=(WIDTH<=1)?1:$clog2(WIDTH),
    parameter integer Y_BITS=(HEIGHT<=1)?1:$clog2(HEIGHT)
)(
    input wire clk,
    input wire rst_n,
    input wire [31:0] control,
    input wire [31:0] motor_period,
    input wire [15:0] motor_steps,
    output wire [31:0] status,
    output wire [31:0] m_axis_tdata,
    output wire [3:0] m_axis_tkeep,
    output wire m_axis_tlast,m_axis_tvalid,
    input wire m_axis_tready
);
    reg [7:0] ctrl_prev;
    wire cap_start=control[0] && !ctrl_prev[0];
    wire cap_reset=control[1];
    wire sw_trigger=control[2] && !ctrl_prev[2];
    wire motor_start=control[6] && !ctrl_prev[6];
    wire pipe_rst_n=rst_n && !cap_reset;
    always @(posedge clk) begin
        if (!rst_n) ctrl_prev<=0;
        else ctrl_prev<=control[7:0];
    end
    wire limit_active, trig_l, trig_r, trig_done, pwm, led, buzzer, pul, dir, motor_busy;
    antbase_peripherals io (
        .clk(clk),.rst_n(rst_n),.limit_in(control[3]),.sw_trigger(sw_trigger),
        .pwm_duty(control[24:17]),.pwm_enable(control[4]),.alarm_enable(control[5]),
        .motor_start(motor_start),.motor_dir(control[7]),.motor_period(motor_period),.motor_steps(motor_steps),
        .limit_active(limit_active),.trigger_left(trig_l),.trigger_right(trig_r),.trigger_done(trig_done),
        .light_pwm(pwm),.alarm_led(led),.alarm_buzzer(buzzer),.step_pul(pul),.step_dir(dir),.motor_busy(motor_busy)
    );
    reg busy, done, src_active, left_sent, right_sent, trigger_seen;
    reg [8:0] alpha;
    reg [X_BITS-1:0] x;
    reg [Y_BITS-1:0] y;
    wire [7:0] pixel_left=x+3*y;
    wire [7:0] pixel_right=pixel_left+8'd37;
    wire sof=(x==0 && y==0), eol=(x==WIDTH-1);
    wire lv=src_active && !left_sent, rv=src_active && !right_sent;
    wire lr, rr, frame_error;
    antbase_stereo_pipe #(.WIDTH(WIDTH),.HEIGHT(HEIGHT),.ASYNC_INPUTS(0)) pipe (
        .clk(clk),.rst_n(pipe_rst_n),.left_clk(clk),.right_clk(clk),
        .left_rgb({3{pixel_left}}),.right_rgb({3{pixel_right}}),
        .left_valid(lv),.left_sof(sof),.left_eol(eol),.left_ready(lr),
        .right_valid(rv),.right_sof(sof),.right_eol(eol),.right_ready(rr),
        .alpha(alpha),.frame_error(frame_error),.m_axis_tdata(m_axis_tdata),.m_axis_tkeep(m_axis_tkeep),
        .m_axis_tlast(m_axis_tlast),.m_axis_tvalid(m_axis_tvalid),.m_axis_tready(m_axis_tready)
    );
    always @(posedge clk) begin
        if (!pipe_rst_n) begin
            busy<=0;
            done<=0;
            src_active<=0;
            left_sent<=0;
            right_sent<=0;
            x<=0;
            y<=0;
            alpha<=9'd128;
        end else if (cap_start && !busy && !frame_error) begin
            busy<=1;
            done<=0;
            src_active<=1;
            left_sent<=0;
            right_sent<=0;
            x<=0;
            y<=0;
            alpha<=control[16:8];
        end else begin
            if (src_active) begin
                if (lv && lr) left_sent<=1;
                if (rv && rr) right_sent<=1;
                if ((left_sent || lr) && (right_sent || rr)) begin
                    left_sent<=0;
                    right_sent<=0;
                    if (eol) begin
                        x<=0;
                        if (y==HEIGHT-1) src_active<=0;
                        else y<=y+1'b1;
                    end else x<=x+1'b1;
                end
            end
            if (m_axis_tvalid && m_axis_tready && m_axis_tlast) begin
                busy<=0;
                done<=1;
            end
        end
    end
    always @(posedge clk) begin
        if (!rst_n || cap_reset || sw_trigger) trigger_seen<=0;
        else if (trig_done) trigger_seen<=1;
    end
    assign status={19'd0,frame_error,trigger_seen,buzzer,led,dir,pul,motor_busy,pwm,trig_r,trig_l,limit_active,done,busy};
    // Bit 12 is sticky framing/calibration error. Capture reset clears it and flushes the pipe.
endmodule
